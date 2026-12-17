import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/detail_page_info.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/pages/base/base_page_logic.dart';
import 'package:jhentai/src/pages/base/base_page_state.dart';
import 'package:jhentai/src/pages/base/old_base_page_logic.dart';
import 'package:jhentai/src/pages/base/old_base_page_state.dart';
import 'package:jhentai/src/pages/favorite/favorite_page_logic.dart';
import 'package:jhentai/src/pages/history/history_page_logic.dart';
import 'package:jhentai/src/service/content_filter/full_color_analyzer.dart';
import 'package:jhentai/src/service/content_filter/smart_full_color_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

Gallery _makeGallery({
  required int gid,
  String token = '0123456789',
  Map<String, List<String>> rawTags = const <String, List<String>>{},
  bool blockedByLocalRules = false,
}) {
  final LinkedHashMap<String, List<GalleryTag>> tags = LinkedHashMap<String, List<GalleryTag>>();
  rawTags.forEach((String ns, List<String> keys) {
    tags[ns] = keys.map((String key) => GalleryTag(tagData: TagData(namespace: ns, key: key))).toList();
  });

  return Gallery(
    galleryUrl: GalleryUrl(isEH: true, gid: gid, token: token),
    title: 'Gallery $gid',
    category: 'Doujinshi',
    cover: GalleryImage(url: 'https://ehgt.org/t/00/00/$gid.jpg'),
    pageCount: 20,
    rating: 4.5,
    hasRated: false,
    publishTime: '2026-01-01 00:00',
    isExpunged: false,
    tags: tags,
    blockedByLocalRules: blockedByLocalRules,
  );
}

class _TestBasePageState extends BasePageState {
  @override
  String get route => '/test';
}

class _TestBasePageLogic extends BasePageLogic {
  @override
  final _TestBasePageState state = _TestBasePageState();

  @override
  bool get useSearchConfig => false;

  @override
  bool get autoLoadForFirstTime => false;

  final bool _enableFilter;
  final SmartFullColorService _service;
  final Future<GalleryPageInfo> Function(String? nextGid) pageFetcher;
  final Future<List<Gallery>> Function(List<Gallery>)? blockingRuleOverride;
  final List<String?> requestedCursors = <String?>[];

  _TestBasePageLogic({
    required this.pageFetcher,
    required SmartFullColorService service,
    bool enableFilter = true,
    this.blockingRuleOverride,
  })  : _enableFilter = enableFilter,
        _service = service;

  @override
  bool get enableContentFilter => _enableFilter;

  @override
  SmartFullColorService get fullColorService => _service;

  @override
  Future<GalleryPageInfo> getGalleryPage({String? prevGid, String? nextGid, DateTime? seek}) async {
    requestedCursors.add(nextGid);
    return pageFetcher(nextGid);
  }

  @override
  Future<List<Gallery>> executeBlockingRules(List<Gallery> newGalleries) async {
    if (blockingRuleOverride != null) {
      return blockingRuleOverride!(newGalleries);
    }
    return List<Gallery>.from(newGalleries);
  }

  @override
  Future<void> translateGalleryTagsIfNeeded(List<Gallery> galleries) async {}
}

class _TestOldBasePageState extends OldBasePageState {
  @override
  String get route => '/test_old';
}

class _TestOldBasePageLogic extends OldBasePageLogic {
  @override
  final _TestOldBasePageState state = _TestOldBasePageState();

  @override
  bool get useSearchConfig => false;

  @override
  bool get autoLoadForFirstTime => false;

  final SmartFullColorService _service;
  final Future<List<dynamic>> Function(int pageIndex) pageFetcher;
  final List<int> requestedPages = <int>[];

  _TestOldBasePageLogic({
    required this.pageFetcher,
    required SmartFullColorService service,
  }) : _service = service;

  @override
  SmartFullColorService get fullColorService => _service;

  @override
  Future<List<dynamic>> getGalleriesAndPageInfoByPage(int pageIndex) async {
    requestedPages.add(pageIndex);
    return pageFetcher(pageIndex);
  }

  @override
  Future<List<Gallery>> executeBlockingRules(List<Gallery> newGalleries) async {
    return List<Gallery>.from(newGalleries);
  }

  @override
  Future<void> translateGalleryTagsIfNeeded(List<Gallery> galleries) async {}
}

void main() {
  late Directory tempLogDir;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    tempLogDir = Directory.systemTemp.createTempSync('jhentai_filter_test_logs_');
    log.logDirPath = tempLogDir.path;
  });

  tearDownAll(() {
    if (tempLogDir.existsSync()) {
      tempLogDir.deleteSync(recursive: true);
    }
  });

  setUp(() {
    preferenceSetting.enableGayMode.value = false;
    preferenceSetting.gayModeLevel.value = GayModeLevel.standard;
    preferenceSetting.enableSmartFullColorMode.value = false;
    preferenceSetting.preloadGalleryCover.value = false;
  });

  group('BasePageLogic content filtering, pagination, and guards', () {
    test('blockedByLocalRules placeholder is preserved when off, excluded from visible & unknown when on', () async {
      final SmartFullColorService service = SmartFullColorService(
        cacheReader: () async => null,
        cacheWriter: (_) async {},
      );

      final _TestBasePageLogic logic = _TestBasePageLogic(
        service: service,
        // Simulate all galleries blocked by local rules -> _filterByBlockingRules creates placeholder
        blockingRuleOverride: (_) async => <Gallery>[],
        pageFetcher: (_) async => GalleryPageInfo(
          galleries: [
            _makeGallery(gid: 10, rawTags: {'male': ['males only']}),
          ],
          nextGid: null,
        ),
      );
      logic.onInit();

      // Off -> placeholder preserved as JHenTai originally does
      await logic.loadMore();
      expect(logic.state.galleries.length, 1);
      expect(logic.state.galleries.first.blockedByLocalRules, isTrue);

      // Enable Gay Mode -> placeholder MUST disappear from both visible and unknown!
      preferenceSetting.enableGayMode.value = true;
      await Future<void>.delayed(Duration.zero);

      expect(logic.state.galleries, isEmpty);
      expect(logic.state.unknownGalleries, isEmpty);
      expect(logic.state.contentFilteredHiddenCount, 0);

      logic.onClose();
    });

    test('raw-cursor pagination advances strictly from server and caps auto-fetch at 2 extra pages', () async {
      final SmartFullColorService service = SmartFullColorService(
        cacheReader: () async => null,
        cacheWriter: (_) async {},
      );

      final Map<String?, GalleryPageInfo> pages = {
        null: GalleryPageInfo(
          galleries: [_makeGallery(gid: 100)], // untagged -> unknown
          nextGid: 'cursor_1',
        ),
        'cursor_1': GalleryPageInfo(
          galleries: [_makeGallery(gid: 101)], // untagged -> unknown
          nextGid: 'cursor_2',
        ),
        'cursor_2': GalleryPageInfo(
          galleries: [_makeGallery(gid: 102)], // untagged -> unknown
          nextGid: 'cursor_3',
        ),
        'cursor_3': GalleryPageInfo(
          galleries: [_makeGallery(gid: 103, rawTags: {'male': ['yaoi']})], // pass!
          nextGid: null,
        ),
      };

      preferenceSetting.enableGayMode.value = true;

      final _TestBasePageLogic logic = _TestBasePageLogic(
        service: service,
        pageFetcher: (String? cursor) async => pages[cursor]!,
      );
      logic.onInit();

      await logic.loadMore();

      // 1 initial + 2 extra = 3 pages fetched, NOT page 4!
      expect(logic.requestedCursors, [null, 'cursor_1', 'cursor_2']);
      expect(logic.state.nextGid, 'cursor_3');
      expect(logic.state.galleries, isEmpty);
      expect(logic.state.unknownGalleries.map((g) => g.gid).toList(), [100, 101, 102]);
      expect(logic.state.contentFilterPausedOnEmptyPages, isTrue);
      expect(logic.state.loadingState, LoadingState.idle);

      // User taps "Continue loading" -> fetches cursor_3 and finds passing item!
      await logic.loadMore();
      expect(logic.requestedCursors, [null, 'cursor_1', 'cursor_2', 'cursor_3']);
      expect(logic.state.galleries.map((g) => g.gid).toList(), [103]);
      expect(logic.state.unknownGalleries.map((g) => g.gid).toList(), [100, 101, 102]);
      expect(logic.state.contentFilterPausedOnEmptyPages, isFalse);
      expect(logic.state.loadingState, LoadingState.noMore);

      // Turning filter off immediately restores all 4 raw galleries in order!
      preferenceSetting.enableGayMode.value = false;
      await Future<void>.delayed(Duration.zero);
      expect(logic.state.galleries.map((g) => g.gid).toList(), [100, 101, 102, 103]);
      expect(logic.state.unknownGalleries, isEmpty);

      logic.onClose();
    });

    test('auto-fetch stops immediately on repeated cursor', () async {
      final SmartFullColorService service = SmartFullColorService(
        cacheReader: () async => null,
        cacheWriter: (_) async {},
      );
      preferenceSetting.enableGayMode.value = true;

      final _TestBasePageLogic logic = _TestBasePageLogic(
        service: service,
        pageFetcher: (String? cursor) async => GalleryPageInfo(
          galleries: [_makeGallery(gid: cursor == null ? 200 : 201)],
          nextGid: 'stuck_cursor',
        ),
      );
      logic.onInit();

      await logic.loadMore();
      // Fetches initial (null -> stuck_cursor), extra 1 (stuck_cursor -> stuck_cursor), then STOPS immediately!
      expect(logic.requestedCursors, [null, 'stuck_cursor']);
      expect(logic.state.unknownGalleries.length, 2);

      logic.onClose();
    });

    test('auto-fetch stops immediately on network error while preserving previously folded unknown items', () async {
      final SmartFullColorService service = SmartFullColorService(
        cacheReader: () async => null,
        cacheWriter: (_) async {},
      );
      preferenceSetting.enableGayMode.value = true;

      final _TestBasePageLogic logic = _TestBasePageLogic(
        service: service,
        pageFetcher: (String? cursor) async {
          if (cursor == null) {
            return GalleryPageInfo(
              galleries: [_makeGallery(gid: 250)],
              nextGid: 'cursor_err',
            );
          }
          throw Exception('simulated network drop');
        },
      );
      logic.onInit();

      await logic.loadMore();
      expect(logic.requestedCursors, [null, 'cursor_err']);
      expect(logic.state.galleries, isEmpty);
      expect(logic.state.unknownGalleries.map((g) => g.gid).toList(), [250]);
      expect(logic.state.loadingState, LoadingState.error);

      logic.onClose();
    });

    test('OldBasePageLogic advances server page index and caps auto-fetch at 2 extra pages', () async {
      final SmartFullColorService service = SmartFullColorService(
        cacheReader: () async => null,
        cacheWriter: (_) async {},
      );
      preferenceSetting.enableGayMode.value = true;

      final _TestOldBasePageLogic logic = _TestOldBasePageLogic(
        service: service,
        pageFetcher: (int pageIndex) async => [
          [
            pageIndex == 3
                ? _makeGallery(gid: 300 + pageIndex, rawTags: {'male': ['bara']})
                : _makeGallery(gid: 300 + pageIndex),
          ],
          5, // pageCount
          pageIndex > 0 ? pageIndex - 1 : null,
          pageIndex < 4 ? pageIndex + 1 : null,
        ],
      );
      logic.onInit();

      await logic.loadMore();
      expect(logic.requestedPages, [0, 1, 2]);
      expect(logic.state.nextPageIndexToLoad, 3);
      expect(logic.state.galleries, isEmpty);
      expect(logic.state.unknownGalleries.length, 3);
      expect(logic.state.contentFilterPausedOnEmptyPages, isTrue);

      await logic.loadMore();
      expect(logic.requestedPages, [0, 1, 2, 3]);
      expect(logic.state.galleries.map((g) => g.gid).toList(), [303]);

      logic.onClose();
    });

    test('stale async full-color callback is discarded on filter toggle / refresh', () async {
      final Completer<DetailPageInfo> probeCompleter = Completer<DetailPageInfo>();
      final SmartFullColorService service = SmartFullColorService(
        detailPageFetcher: (_, __) => probeCompleter.future,
        imageBytesFetcher: (_) async => throw StateError('not needed'),
        spriteBatchAnalyzer: (_) async => {
          2: const PageColorAnalysisResult(isValid: true, isColored: true, reason: 'colored'),
          3: const PageColorAnalysisResult(isValid: true, isColored: true, reason: 'colored'),
          4: const PageColorAnalysisResult(isValid: true, isColored: true, reason: 'colored'),
        },
        cacheReader: () async => null,
        cacheWriter: (_) async {},
      );

      preferenceSetting.enableSmartFullColorMode.value = true;

      final _TestBasePageLogic logic = _TestBasePageLogic(
        service: service,
        pageFetcher: (_) async => GalleryPageInfo(
          galleries: [_makeGallery(gid: 500)],
          nextGid: null,
        ),
      );
      logic.onInit();

      await logic.loadMore();
      expect(logic.state.galleries, isEmpty);
      expect(logic.state.unknownGalleries.map((g) => g.gid).toList(), [500]);
      expect(logic.state.contentFilterPendingCount, 1);

      // User clears/turns off filter before probe resolves -> bumps generation!
      final int oldGen = logic.contentFilterGeneration;
      preferenceSetting.enableSmartFullColorMode.value = false;
      await Future<void>.delayed(Duration.zero);
      expect(logic.contentFilterGeneration, greaterThan(oldGen));
      expect(logic.state.galleries.map((g) => g.gid).toList(), [500]);

      // Now complete the stale probe -> should NOT throw or corrupt state!
      probeCompleter.complete(
        DetailPageInfo(
          imageNoFrom: 0,
          imageNoTo: 5,
          imageCount: 6,
          currentPageNo: 1,
          pageCount: 1,
          thumbnails: List<GalleryThumbnail>.generate(
            6,
            (int i) => GalleryThumbnail(
              href: 'https://e-hentai.org/s/aaaaaaaaaa/500-${i + 1}',
              isLarge: true,
              thumbUrl: 'https://ehgt.org/t/500-$i.jpg',
            ),
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(logic.state.galleries.map((g) => g.gid).toList(), [500]);
      expect(logic.state.unknownGalleries, isEmpty);

      logic.onClose();
    });

    test('exempt pages (Favorites, History) disable content filter and trigger zero probes', () async {
      expect(FavoritePageLogic().enableContentFilter, isFalse);
      expect(HistoryPageLogic().enableContentFilter, isFalse);

      int probeCalls = 0;
      final SmartFullColorService service = SmartFullColorService(
        detailPageFetcher: (_, __) async {
          probeCalls++;
          throw StateError('Exempt page must NEVER trigger probes!');
        },
        cacheReader: () async => null,
        cacheWriter: (_) async {},
      );

      preferenceSetting.enableGayMode.value = true;
      preferenceSetting.enableSmartFullColorMode.value = true;

      final _TestBasePageLogic exemptLogic = _TestBasePageLogic(
        service: service,
        enableFilter: false,
        pageFetcher: (_) async => GalleryPageInfo(
          galleries: [
            _makeGallery(gid: 600, rawTags: {'mixed': ['ffm threesome']}),
            _makeGallery(gid: 601),
          ],
          nextGid: null,
        ),
      );
      exemptLogic.onInit();

      await exemptLogic.loadMore();
      expect(exemptLogic.state.galleries.map((g) => g.gid).toList(), [600, 601]);
      expect(exemptLogic.state.unknownGalleries, isEmpty);
      expect(probeCalls, 0);

      exemptLogic.onClose();
    });

    test('SearchConfig keywords and query parameters are strictly preserved when filters are active', () {
      preferenceSetting.enableGayMode.value = true;
      preferenceSetting.gayModeLevel.value = GayModeLevel.strict;
      preferenceSetting.enableSmartFullColorMode.value = true;

      final SearchConfig config = SearchConfig(
        keyword: 'artist:example',
        tags: const [TagData(namespace: 'language', key: 'chinese')],
      );

      expect(config.computeFullKeywords(), 'artist:example language:"chinese\$"');
      final Map<String, dynamic> params = config.toQueryParameters();
      expect(params['f_search'], 'artist:example language:"chinese\$"');
      expect(params['f_search'].toString(), isNot(contains('yaoi')));
      expect(params['f_search'].toString(), isNot(contains('full color')));
    });

    test('P0: non-empty visible list hitting 2-extra-page cap sets contentFilterPausedOnEmptyPages on BasePageLogic and OldBasePageLogic', () async {
      final SmartFullColorService service = SmartFullColorService(
        cacheReader: () async => null,
        cacheWriter: (_) async {},
      );
      preferenceSetting.enableGayMode.value = true;

      // Page 0 has a passing gallery so state.galleries is NON-EMPTY.
      // Next 3 pages (cursor_1, cursor_2, cursor_3) all have 0 passing galleries.
      // Page 4 (cursor_4) has another passing gallery.
      final Map<String?, GalleryPageInfo> pages = {
        null: GalleryPageInfo(
          galleries: [_makeGallery(gid: 700, rawTags: {'male': ['yaoi']})],
          nextGid: 'c1',
        ),
        'c1': GalleryPageInfo(galleries: [_makeGallery(gid: 701)], nextGid: 'c2'),
        'c2': GalleryPageInfo(galleries: [_makeGallery(gid: 702)], nextGid: 'c3'),
        'c3': GalleryPageInfo(galleries: [_makeGallery(gid: 703)], nextGid: 'c4'),
        'c4': GalleryPageInfo(
          galleries: [_makeGallery(gid: 704, rawTags: {'male': ['bara']})],
          nextGid: null,
        ),
      };

      final _TestBasePageLogic logic = _TestBasePageLogic(
        service: service,
        pageFetcher: (String? cursor) async => pages[cursor]!,
      );
      logic.onInit();

      // First load gets gid 700 (non-empty visible list)
      await logic.loadMore();
      expect(logic.state.galleries.map((g) => g.gid).toList(), [700]);
      expect(logic.state.contentFilterPausedOnEmptyPages, isFalse);

      // Next loadMore hits c1, c2, c3 (1 initial + 2 extra = cap) with 0 new visible items!
      await logic.loadMore();
      expect(logic.requestedCursors, [null, 'c1', 'c2', 'c3']);
      expect(logic.state.galleries.map((g) => g.gid).toList(), [700]);
      expect(logic.state.unknownGalleries.map((g) => g.gid).toList(), [701, 702, 703]);
      // CRITICAL P0 GUARD: must pause even though galleries is non-empty!
      expect(logic.state.contentFilterPausedOnEmptyPages, isTrue);
      expect(logic.state.loadingState, LoadingState.idle);

      // Explicit user tap on "Continue loading" resumes from c4 and clears pause!
      await logic.loadMore();
      expect(logic.requestedCursors, [null, 'c1', 'c2', 'c3', 'c4']);
      expect(logic.state.galleries.map((g) => g.gid).toList(), [700, 704]);
      expect(logic.state.contentFilterPausedOnEmptyPages, isFalse);
      expect(logic.state.loadingState, LoadingState.noMore);

      logic.onClose();

      // Also verify OldBasePageLogic non-empty list pause behavior
      final _TestOldBasePageLogic oldLogic = _TestOldBasePageLogic(
        service: service,
        pageFetcher: (int pageIndex) async => [
          [
            pageIndex == 0 || pageIndex == 4
                ? _makeGallery(gid: 750 + pageIndex, rawTags: {'male': ['yaoi']})
                : _makeGallery(gid: 750 + pageIndex),
          ],
          5,
          pageIndex > 0 ? pageIndex - 1 : null,
          pageIndex < 4 ? pageIndex + 1 : null,
        ],
      );
      oldLogic.onInit();

      await oldLogic.loadMore();
      expect(oldLogic.state.galleries.map((g) => g.gid).toList(), [750]);
      expect(oldLogic.state.contentFilterPausedOnEmptyPages, isFalse);

      await oldLogic.loadMore();
      expect(oldLogic.requestedPages, [0, 1, 2, 3]);
      expect(oldLogic.state.galleries.map((g) => g.gid).toList(), [750]);
      expect(oldLogic.state.contentFilterPausedOnEmptyPages, isTrue);

      oldLogic.onClose();
    });

    test('P1 #2: transient Smart Full-Color failure settles pendingCount to 0 and does not re-queue on scroll while keeping global cache clean', () async {
      final Map<int, int> probeAttempts = <int, int>{};
      bool failGid800 = true;

      final SmartFullColorService service = SmartFullColorService(
        detailPageFetcher: (String url, int page) async {
          final int gid = url.contains('/800/') ? 800 : 801;
          probeAttempts[gid] = (probeAttempts[gid] ?? 0) + 1;
          if (gid == 800 && failGid800) {
            throw Exception('transient probe error');
          }
          return DetailPageInfo(
            imageNoFrom: 0,
            imageNoTo: 5,
            imageCount: 6,
            currentPageNo: 1,
            pageCount: 1,
            thumbnails: List<GalleryThumbnail>.generate(
              6,
              (int i) => GalleryThumbnail(
                href: 'https://e-hentai.org/s/aaaaaaaaaa/$gid-${i + 1}',
                isLarge: true,
                thumbUrl: 'https://ehgt.org/t/$gid-$i.jpg',
              ),
            ),
          );
        },
        imageBytesFetcher: (_) async => Uint8List.fromList([1, 2, 3]),
        spriteBatchAnalyzer: (req) async => {
          for (final SpriteCropSpec c in req.crops)
            c.sampleIndex: const PageColorAnalysisResult(isValid: true, isColored: true, reason: 'colored'),
        },
        cacheReader: () async => null,
        cacheWriter: (_) async {},
      );

      preferenceSetting.enableSmartFullColorMode.value = true;

      final Gallery g799 = _makeGallery(gid: 799, rawTags: {'other': ['full color']});
      final Gallery g800 = _makeGallery(gid: 800);
      final Gallery g801 = _makeGallery(gid: 801);

      final _TestBasePageLogic logic = _TestBasePageLogic(
        service: service,
        pageFetcher: (String? cursor) async {
          if (cursor == null) {
            return GalleryPageInfo(galleries: [g799, g800], nextGid: 'p2');
          }
          return GalleryPageInfo(galleries: [g801], nextGid: null);
        },
      );
      logic.onInit();

      // Load page 1 (g799 passes by tag; g800 fails transiently)
      await logic.loadMore();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(probeAttempts[800], 1);
      // Pending count MUST settle to 0 (no infinite Analyzing spinner)
      expect(logic.state.contentFilterPendingCount, 0);
      expect(logic.state.galleries.map((g) => g.gid).toList(), [799]);
      expect(logic.state.unknownGalleries.map((g) => g.gid).toList(), [800]);
      // Global cache stays clean (transient error NOT cached globally!)
      expect(service.getCachedVerdict(g800), isNull);

      // Load page 2 -> must NOT re-queue g800!
      await logic.loadMore();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(probeAttempts[800], 1);
      expect(probeAttempts[801], 1);
      expect(logic.state.galleries.map((g) => g.gid).toList(), [799, 801]);
      expect(logic.state.contentFilterPendingCount, 0);

      // Manual refresh clears page-local transient verdicts so g800 retries and passes!
      failGid800 = false;
      await logic.handleRefresh();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(probeAttempts[800], 2);
      expect(logic.state.galleries.map((g) => g.gid).toList(), [799, 800]);

      logic.onClose();
    });

    test('P1 #3: disabling Smart Full-Color Mode cancels queued probes in _probeSemaphore', () async {
      final Completer<DetailPageInfo> blocker1 = Completer<DetailPageInfo>();
      final Completer<DetailPageInfo> blocker2 = Completer<DetailPageInfo>();
      final List<String> fetchedUrls = <String>[];

      final SmartFullColorService service = SmartFullColorService(
        maxConcurrentProbes: 2,
        detailPageFetcher: (String url, int page) {
          fetchedUrls.add(url);
          if (url.contains('/901/')) {
            return blocker1.future;
          }
          if (url.contains('/902/')) {
            return blocker2.future;
          }
          throw StateError('Cancelled queued gallery should never be fetched: $url');
        },
        imageBytesFetcher: (_) async => Uint8List.fromList([1]),
        spriteBatchAnalyzer: (_) async => <int, PageColorAnalysisResult>{},
        cacheReader: () async => null,
        cacheWriter: (_) async {},
      );

      preferenceSetting.enableSmartFullColorMode.value = true;

      final _TestBasePageLogic logic = _TestBasePageLogic(
        service: service,
        pageFetcher: (_) async => GalleryPageInfo(
          galleries: [
            _makeGallery(gid: 901),
            _makeGallery(gid: 902),
            _makeGallery(gid: 903),
            _makeGallery(gid: 904),
          ],
          nextGid: null,
        ),
      );
      logic.onInit();

      await logic.loadMore();
      // Let the 2 active permits enter detailPageFetcher while 903 & 904 wait in the semaphore queue
      await Future<void>.delayed(Duration.zero);
      expect(fetchedUrls.length, 2);

      // Turn off Smart Full-Color Mode -> bumps generation & prunes queued waiters!
      preferenceSetting.enableSmartFullColorMode.value = false;
      await Future<void>.delayed(Duration.zero);

      // Complete active blockers; 903 & 904 MUST NOT fetch!
      blocker1.complete(const DetailPageInfo(imageNoFrom: 0, imageNoTo: 0, imageCount: 0, currentPageNo: 1, pageCount: 1, thumbnails: []));
      blocker2.complete(const DetailPageInfo(imageNoFrom: 0, imageNoTo: 0, imageCount: 0, currentPageNo: 1, pageCount: 1, thumbnails: []));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(fetchedUrls.length, 2);
      expect(fetchedUrls.any((u) => u.contains('/903/') || u.contains('/904/')), isFalse);

      logic.onClose();
    });
  });
}
