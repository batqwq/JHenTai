import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/model/detail_page_info.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/content_filter/content_filter_models.dart';
import 'package:jhentai/src/service/content_filter/full_color_analyzer.dart';
import 'package:jhentai/src/service/jh_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';

typedef DetailPageInfoFetcher = Future<DetailPageInfo> Function(
  String galleryUrl,
  int thumbnailsPageIndex,
);

typedef ThumbnailImageBytesFetcher = Future<Uint8List> Function(String url);

typedef SpriteBatchAnalyzer = Future<Map<int, PageColorAnalysisResult>> Function(
  SpriteBatchAnalyzeRequest request,
);

typedef VerdictCacheReader = Future<String?> Function();
typedef VerdictCacheWriter = Future<void> Function(String encodedJson);
typedef NowProvider = DateTime Function();

SmartFullColorService smartFullColorService = SmartFullColorService();

class _AsyncSemaphore {
  final int maxPermits;
  int _active = 0;
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();

  _AsyncSemaphore(this.maxPermits) : assert(maxPermits > 0);

  Future<T> run<T>(Future<T> Function() action) async {
    await _acquire();
    try {
      return await action();
    } finally {
      _release();
    }
  }

  Future<void> _acquire() {
    if (_active < maxPermits) {
      _active++;
      return Future<void>.value();
    }
    final Completer<void> completer = Completer<void>();
    _waiters.addLast(completer);
    return completer.future;
  }

  void _release() {
    if (_waiters.isNotEmpty) {
      final Completer<void> next = _waiters.removeFirst();
      if (!next.isCompleted) {
        next.complete();
      }
      return;
    }
    if (_active > 0) {
      _active--;
    }
  }
}

class SmartFullColorService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  static const int defaultMaxConcurrentProbes = 2;
  static const int defaultMaxCacheEntries = 2000;
  static const Duration defaultCacheTtl = Duration(days: 7);
  static const Duration defaultCooldownDuration = Duration(seconds: 60);

  final DetailPageInfoFetcher _detailPageFetcher;
  final ThumbnailImageBytesFetcher _imageBytesFetcher;
  final SpriteBatchAnalyzer _spriteBatchAnalyzer;
  final VerdictCacheReader _cacheReader;
  final VerdictCacheWriter _cacheWriter;
  final NowProvider _now;
  final Duration cacheTtl;
  final Duration cooldownDuration;
  final int maxCacheEntries;

  final _AsyncSemaphore _probeSemaphore;
  final _AsyncSemaphore _decodeSemaphore = _AsyncSemaphore(1);

  final Map<String, FullColorVerdict> _cache = <String, FullColorVerdict>{};
  final Map<String, Future<FullColorVerdict>> _inFlight = <String, Future<FullColorVerdict>>{};

  DateTime? _cooldownUntil;
  Timer? _persistTimer;
  bool _cacheLoaded = false;

  SmartFullColorService({
    DetailPageInfoFetcher? detailPageFetcher,
    ThumbnailImageBytesFetcher? imageBytesFetcher,
    SpriteBatchAnalyzer? spriteBatchAnalyzer,
    VerdictCacheReader? cacheReader,
    VerdictCacheWriter? cacheWriter,
    NowProvider? nowProvider,
    int maxConcurrentProbes = defaultMaxConcurrentProbes,
    this.cacheTtl = defaultCacheTtl,
    this.cooldownDuration = defaultCooldownDuration,
    this.maxCacheEntries = defaultMaxCacheEntries,
  })  : _detailPageFetcher = detailPageFetcher ?? _defaultDetailPageFetcher,
        _imageBytesFetcher = imageBytesFetcher ?? _defaultImageBytesFetcher,
        _spriteBatchAnalyzer = spriteBatchAnalyzer ?? _defaultSpriteBatchAnalyzer,
        _cacheReader = cacheReader ?? _defaultCacheReader,
        _cacheWriter = cacheWriter ?? _defaultCacheWriter,
        _now = nowProvider ?? DateTime.now,
        _probeSemaphore = _AsyncSemaphore(maxConcurrentProbes);

  @override
  List<JHLifeCircleBean> get initDependencies => super.initDependencies..addAll([localConfigService, ehRequest]);

  @override
  Future<void> doInitBean() async {
    await loadCache();
  }

  @override
  Future<void> doAfterBeanReady() async {}

  static Future<DetailPageInfo> _defaultDetailPageFetcher(String galleryUrl, int thumbnailsPageIndex) {
    return ehRequest.requestDetailPage<DetailPageInfo>(
      galleryUrl: galleryUrl,
      thumbnailsPageIndex: thumbnailsPageIndex,
      useCacheIfAvailable: true,
      parser: EHSpiderParser.detailPage2RangeAndThumbnails,
    );
  }

  static Future<Uint8List> _defaultImageBytesFetcher(String url) {
    return ehRequest.requestImageBytes(url: url);
  }

  static Future<Map<int, PageColorAnalysisResult>> _defaultSpriteBatchAnalyzer(SpriteBatchAnalyzeRequest request) {
    return compute(analyzeSpriteBatchTopLevel, request);
  }

  static Future<String?> _defaultCacheReader() {
    return localConfigService.read(configKey: ConfigEnum.smartFullColorCache);
  }

  static Future<void> _defaultCacheWriter(String encodedJson) async {
    await localConfigService.write(configKey: ConfigEnum.smartFullColorCache, value: encodedJson);
  }

  static String cacheKeyFor(
    Gallery gallery, {
    int algoVersion = FullColorVerdict.currentAlgoVersion,
  }) {
    final String site = gallery.galleryUrl.isEH ? 'eh' : 'ex';
    return '${site}_${gallery.gid}_${gallery.token}_v$algoVersion';
  }

  bool get isInCooldown {
    final DateTime? until = _cooldownUntil;
    if (until == null) {
      return false;
    }
    if (_now().isBefore(until)) {
      return true;
    }
    _cooldownUntil = null;
    return false;
  }

  /// Synchronously looks up a valid, non-expired verdict from memory cache (or tag fast-path).
  /// Returns a pending verdict if an analysis is currently in flight, or `null` if not yet analyzed.
  FullColorVerdict? getCachedVerdict(Gallery gallery) {
    if (hasFullColorTag(gallery)) {
      return FullColorVerdict(
        status: FullColorVerdictStatus.pass,
        reason: 'tag_full_color',
        algoVersion: FullColorVerdict.currentAlgoVersion,
        updatedAtEpochMs: _now().millisecondsSinceEpoch,
      );
    }

    final String key = cacheKeyFor(gallery);
    final FullColorVerdict? cached = _cache[key];
    if (cached != null) {
      if (_isExpired(cached)) {
        _cache.remove(key);
      } else {
        return cached;
      }
    }

    if (_inFlight.containsKey(key)) {
      return FullColorVerdict(
        status: FullColorVerdictStatus.pending,
        reason: 'pending',
        algoVersion: FullColorVerdict.currentAlgoVersion,
        updatedAtEpochMs: _now().millisecondsSinceEpoch,
      );
    }

    return null;
  }

  /// Evaluates a gallery using tag fast-path, cache, in-flight deduplication, or inner-page sampling.
  Future<FullColorVerdict> analyzeGallery(Gallery gallery) async {
    if (hasFullColorTag(gallery)) {
      return FullColorVerdict(
        status: FullColorVerdictStatus.pass,
        reason: 'tag_full_color',
        algoVersion: FullColorVerdict.currentAlgoVersion,
        updatedAtEpochMs: _now().millisecondsSinceEpoch,
      );
    }

    final String key = cacheKeyFor(gallery);
    final FullColorVerdict? cached = _cache[key];
    if (cached != null) {
      if (!_isExpired(cached)) {
        return cached;
      }
      _cache.remove(key);
    }

    final Future<FullColorVerdict>? existing = _inFlight[key];
    if (existing != null) {
      return existing;
    }

    if (isInCooldown) {
      return FullColorVerdict(
        status: FullColorVerdictStatus.unknown,
        reason: 'cooldown',
        algoVersion: FullColorVerdict.currentAlgoVersion,
        updatedAtEpochMs: _now().millisecondsSinceEpoch,
      );
    }

    final Future<FullColorVerdict> future = _probeSemaphore.run(() => _runProbe(gallery, key));
    _inFlight[key] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlight[key], future)) {
        _inFlight.remove(key);
      }
    }
  }

  Future<FullColorVerdict> _runProbe(Gallery gallery, String cacheKey) async {
    if (isInCooldown) {
      return FullColorVerdict(
        status: FullColorVerdictStatus.unknown,
        reason: 'cooldown',
        algoVersion: FullColorVerdict.currentAlgoVersion,
        updatedAtEpochMs: _now().millisecondsSinceEpoch,
      );
    }

    DetailPageInfo page0;
    try {
      page0 = await _detailPageFetcher(gallery.galleryUrl.url, 0);
    } catch (e) {
      return _handleProbeError(e, gallery);
    }

    final List<GalleryThumbnail> thumbnails = List<GalleryThumbnail>.from(page0.thumbnails);

    // Fetch at most 1 extra preview page only if page 0 doesn't cover enough inner pages
    // (need at least 7 thumbnails to have 5 inner pages after skipping cover & inside cover).
    if (thumbnails.length < 7 && page0.pageCount > 1) {
      try {
        final DetailPageInfo page1 = await _detailPageFetcher(gallery.galleryUrl.url, 1);
        thumbnails.addAll(page1.thumbnails);
      } catch (e) {
        if (_isRateLimitOrQuotaError(e)) {
          _triggerCooldown();
          return FullColorVerdict(
            status: FullColorVerdictStatus.unknown,
            reason: 'rate_limited',
            algoVersion: FullColorVerdict.currentAlgoVersion,
            updatedAtEpochMs: _now().millisecondsSinceEpoch,
          );
        }
        // Non-fatal: continue with page 0 thumbnails if available.
      }
    }

    final List<int> initialIndices = FullColorAnalyzer.selectInitialInnerPageIndices(thumbnails.length);
    if (initialIndices.length < 3) {
      final FullColorVerdict verdict = FullColorAnalyzer.computeMajorityVerdict(
        coloredSamples: 0,
        monochromeSamples: 0,
        nowEpochMs: _now().millisecondsSinceEpoch,
      );
      _storeCache(cacheKey, verdict);
      return verdict;
    }

    // Track URL sharing across all fetched thumbnails so offset=0 sprite cells are always detected.
    final Map<String, int> urlFrequency = <String, int>{};
    for (final GalleryThumbnail thumb in thumbnails) {
      final String cleanUrl = _normalizeThumbUrl(thumb.thumbUrl);
      urlFrequency[cleanUrl] = (urlFrequency[cleanUrl] ?? 0) + 1;
    }

    final Map<String, Uint8List> downloadedSprites = <String, Uint8List>{};
    final Set<int> sampledIndices = <int>{};
    int coloredSamples = 0;
    int monochromeSamples = 0;
    bool encounteredTransientError = false;
    bool encounteredRateLimit = false;

    Future<void> sampleBatch(List<int> indices) async {
      final Map<String, List<SpriteCropSpec>> byUrl = <String, List<SpriteCropSpec>>{};
      for (final int idx in indices) {
        if (idx < 0 || idx >= thumbnails.length || sampledIndices.contains(idx)) {
          continue;
        }
        sampledIndices.add(idx);
        final GalleryThumbnail thumb = thumbnails[idx];
        final String cleanUrl = _normalizeThumbUrl(thumb.thumbUrl);
        if (cleanUrl.isEmpty) {
          continue;
        }
        final bool isShared = (urlFrequency[cleanUrl] ?? 0) > 1;
        byUrl.putIfAbsent(cleanUrl, () => <SpriteCropSpec>[]).add(
              SpriteCropSpec.fromThumbnail(
                sampleIndex: idx,
                thumbnail: thumb,
                isSharedSpriteUrl: isShared,
              ),
            );
      }

      for (final MapEntry<String, List<SpriteCropSpec>> entry in byUrl.entries) {
        if (encounteredRateLimit) {
          break;
        }
        final String url = entry.key;
        Uint8List? bytes = downloadedSprites[url];
        if (bytes == null) {
          try {
            bytes = await _imageBytesFetcher(url);
            downloadedSprites[url] = bytes;
          } catch (e) {
            if (_isRateLimitOrQuotaError(e)) {
              _triggerCooldown();
              encounteredRateLimit = true;
              break;
            }
            encounteredTransientError = true;
            continue;
          }
        }

        Map<int, PageColorAnalysisResult> batchResults;
        try {
          batchResults = await _decodeSemaphore.run(
            () => _spriteBatchAnalyzer(
              SpriteBatchAnalyzeRequest(
                imageBytes: bytes!,
                crops: entry.value,
              ),
            ),
          );
        } catch (_) {
          encounteredTransientError = true;
          continue;
        }

        for (final PageColorAnalysisResult result in batchResults.values) {
          if (!result.isValid) {
            if (result.reason == 'decode_failed') {
              encounteredTransientError = true;
            }
            continue;
          }
          if (result.isColored) {
            coloredSamples++;
          } else {
            monochromeSamples++;
          }
        }
      }
    }

    // Round 1: sample 3 evenly spaced inner pages.
    await sampleBatch(initialIndices);
    if (encounteredRateLimit) {
      return FullColorVerdict(
        status: FullColorVerdictStatus.unknown,
        reason: 'rate_limited',
        coloredSamples: coloredSamples,
        monochromeSamples: monochromeSamples,
        totalValidSamples: coloredSamples + monochromeSamples,
        algoVersion: FullColorVerdict.currentAlgoVersion,
        updatedAtEpochMs: _now().millisecondsSinceEpoch,
      );
    }

    // Round 2: if first 3 samples disagreed or some were invalid, sample up to 2 more inner pages (~37% & ~63%).
    final bool isUnanimous3 = (coloredSamples == 3 && monochromeSamples == 0) ||
        (monochromeSamples == 3 && coloredSamples == 0);
    if (!isUnanimous3) {
      final List<int> additionalIndices = FullColorAnalyzer.selectAdditionalInnerPageIndices(
        thumbnails.length,
        sampledIndices,
      );
      if (additionalIndices.isNotEmpty) {
        await sampleBatch(additionalIndices);
      }
    }

    if (encounteredRateLimit) {
      return FullColorVerdict(
        status: FullColorVerdictStatus.unknown,
        reason: 'rate_limited',
        coloredSamples: coloredSamples,
        monochromeSamples: monochromeSamples,
        totalValidSamples: coloredSamples + monochromeSamples,
        algoVersion: FullColorVerdict.currentAlgoVersion,
        updatedAtEpochMs: _now().millisecondsSinceEpoch,
      );
    }

    final int totalValid = coloredSamples + monochromeSamples;
    if (totalValid < 3 && encounteredTransientError) {
      // Transient decode/network failure: return unknown WITHOUT permanently caching it.
      return FullColorVerdict(
        status: FullColorVerdictStatus.unknown,
        reason: 'network_error',
        coloredSamples: coloredSamples,
        monochromeSamples: monochromeSamples,
        totalValidSamples: totalValid,
        algoVersion: FullColorVerdict.currentAlgoVersion,
        updatedAtEpochMs: _now().millisecondsSinceEpoch,
      );
    }

    final FullColorVerdict verdict = FullColorAnalyzer.computeMajorityVerdict(
      coloredSamples: coloredSamples,
      monochromeSamples: monochromeSamples,
      nowEpochMs: _now().millisecondsSinceEpoch,
    );

    if (!verdict.isTransientError) {
      _storeCache(cacheKey, verdict);
    }
    return verdict;
  }

  FullColorVerdict _handleProbeError(Object error, Gallery gallery) {
    if (_isRateLimitOrQuotaError(error)) {
      _triggerCooldown();
      log.warning('SmartFullColorService rate-limited/quota hit on gid=${gallery.gid}; cooling down');
      return FullColorVerdict(
        status: FullColorVerdictStatus.unknown,
        reason: 'rate_limited',
        algoVersion: FullColorVerdict.currentAlgoVersion,
        updatedAtEpochMs: _now().millisecondsSinceEpoch,
      );
    }

    log.warning('SmartFullColorService probe failed on gid=${gallery.gid}: $error');
    return FullColorVerdict(
      status: FullColorVerdictStatus.unknown,
      reason: 'network_error',
      algoVersion: FullColorVerdict.currentAlgoVersion,
      updatedAtEpochMs: _now().millisecondsSinceEpoch,
    );
  }

  bool _isRateLimitOrQuotaError(Object error) {
    if (error is DioException) {
      final int? status = error.response?.statusCode;
      if (status == 429 || status == 509) {
        return true;
      }
    }
    if (error is EHSiteException) {
      return error.type == EHSiteExceptionType.exceedLimit ||
          error.type == EHSiteExceptionType.banned ||
          error.type == EHSiteExceptionType.ehServerError;
    }
    return false;
  }

  void _triggerCooldown() {
    _cooldownUntil = _now().add(cooldownDuration);
  }

  bool _isExpired(FullColorVerdict verdict) {
    if (verdict.algoVersion != FullColorVerdict.currentAlgoVersion) {
      return true;
    }
    final int ageMs = _now().millisecondsSinceEpoch - verdict.updatedAtEpochMs;
    return ageMs < 0 || ageMs > cacheTtl.inMilliseconds;
  }

  void _storeCache(String key, FullColorVerdict verdict) {
    if (!verdict.isFinal || verdict.isTransientError) {
      return;
    }
    _cache[key] = verdict;
    _trimCacheIfNeeded();
    _schedulePersistCache();
  }

  void _trimCacheIfNeeded() {
    if (_cache.length <= maxCacheEntries) {
      return;
    }
    final List<MapEntry<String, FullColorVerdict>> entries = _cache.entries.toList()
      ..sort((a, b) => a.value.updatedAtEpochMs.compareTo(b.value.updatedAtEpochMs));
    final int removeCount = _cache.length - maxCacheEntries;
    for (int i = 0; i < removeCount; i++) {
      _cache.remove(entries[i].key);
    }
  }

  void _schedulePersistCache() {
    _persistTimer?.cancel();
    _persistTimer = Timer(const Duration(milliseconds: 500), persistCacheNow);
  }

  Future<void> loadCache() async {
    if (_cacheLoaded) {
      return;
    }
    _cacheLoaded = true;
    try {
      final String? raw = await _cacheReader();
      if (raw == null || raw.isEmpty) {
        return;
      }
      final dynamic decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        return;
      }
      for (final MapEntry<String, dynamic> entry in decoded.entries) {
        if (entry.value is! Map<String, dynamic>) {
          continue;
        }
        final FullColorVerdict verdict = FullColorVerdict.fromJson(entry.value as Map<String, dynamic>);
        if (verdict.isFinal && !verdict.isTransientError && !_isExpired(verdict)) {
          _cache[entry.key] = verdict;
        }
      }
      _trimCacheIfNeeded();
    } catch (e) {
      log.warning('SmartFullColorService failed to load cache: $e');
    }
  }

  Future<void> persistCacheNow() async {
    _persistTimer?.cancel();
    _persistTimer = null;
    try {
      final Map<String, dynamic> payload = <String, dynamic>{};
      for (final MapEntry<String, FullColorVerdict> entry in _cache.entries) {
        if (!_isExpired(entry.value) && entry.value.isFinal && !entry.value.isTransientError) {
          payload[entry.key] = entry.value.toJson();
        }
      }
      await _cacheWriter(jsonEncode(payload));
    } catch (e) {
      log.warning('SmartFullColorService failed to persist cache: $e');
    }
  }

  void clearMemoryCache() {
    _cache.clear();
    _cooldownUntil = null;
  }

  static String _normalizeThumbUrl(String rawUrl) {
    String trimmed = rawUrl.trim();
    if ((trimmed.startsWith('"') && trimmed.endsWith('"')) ||
        (trimmed.startsWith("'") && trimmed.endsWith("'"))) {
      trimmed = trimmed.substring(1, trimmed.length - 1).trim();
    }
    return trimmed;
  }
}
