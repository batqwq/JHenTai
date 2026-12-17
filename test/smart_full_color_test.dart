import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/detail_page_info.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/service/content_filter/content_filter_models.dart';
import 'package:jhentai/src/service/content_filter/full_color_analyzer.dart';
import 'package:jhentai/src/service/content_filter/smart_full_color_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';

Gallery _makeGallery({
  int gid = 2001,
  String token = 'abcdef1234',
  Map<String, List<String>> rawTags = const <String, List<String>>{},
}) {
  final LinkedHashMap<String, List<GalleryTag>> tags = LinkedHashMap<String, List<GalleryTag>>();
  rawTags.forEach((String ns, List<String> keys) {
    tags[ns] = keys.map((String key) => GalleryTag(tagData: TagData(namespace: ns, key: key))).toList();
  });

  return Gallery(
    galleryUrl: GalleryUrl(isEH: true, gid: gid, token: token),
    title: 'Color Test $gid',
    category: 'Manga',
    cover: GalleryImage(url: 'https://ehgt.org/t/00/00/$gid.jpg'),
    pageCount: 20,
    rating: 4.5,
    hasRated: false,
    publishTime: '2026-01-01 00:00',
    isExpunged: false,
    tags: tags,
  );
}

img.Image _buildFullColorPage({int width = 100, int height = 140}) {
  final img.Image image = img.Image(width: width, height: height);
  for (int y = 0; y < height; y++) {
    for (int x = 0; x < width; x++) {
      // White manga panel gutters / speech bubbles (~25% of area)
      if (x < 10 || y < 10 || (x > 45 && x < 55) || (y > 65 && y < 75)) {
        image.setPixelRgb(x, y, 248, 248, 248);
      } else if (x < width ~/ 2 && y < height ~/ 2) {
        // Sky blue
        image.setPixelRgb(x, y, 65, 145, 230);
      } else if (x >= width ~/ 2 && y < height ~/ 2) {
        // Warm skin / peach
        image.setPixelRgb(x, y, 245, 195, 165);
      } else if (x < width ~/ 2 && y >= height ~/ 2) {
        // Forest green
        image.setPixelRgb(x, y, 60, 175, 95);
      } else {
        // Vibrant crimson / magenta
        image.setPixelRgb(x, y, 220, 75, 120);
      }
    }
  }
  return image;
}

img.Image _buildBwMangaPage({int width = 100, int height = 140}) {
  final img.Image image = img.Image(width: width, height: height);
  for (int y = 0; y < height; y++) {
    for (int x = 0; x < width; x++) {
      if ((x + y) % 11 == 0) {
        image.setPixelRgb(x, y, 18, 18, 18); // Black ink line
      } else if (x > 25 && x < 75 && y > 30 && y < 110) {
        image.setPixelRgb(x, y, 148, 148, 148); // Gray screentone
      } else {
        image.setPixelRgb(x, y, 246, 246, 246); // White paper
      }
    }
  }
  return image;
}

img.Image _buildYellowedPaperBwScan({int width = 100, int height = 140}) {
  final img.Image image = img.Image(width: width, height: height);
  for (int y = 0; y < height; y++) {
    for (int x = 0; x < width; x++) {
      if ((x + y) % 9 == 0) {
        // Dark warm ink
        image.setPixelRgb(x, y, 42, 37, 29);
      } else if (x > 20 && x < 80 && y > 25 && y < 115) {
        // Yellowed gray halftone
        image.setPixelRgb(x, y, 162, 150, 122);
      } else {
        // Yellowed warm paper
        image.setPixelRgb(x, y, 242, 226, 185);
      }
    }
  }
  return image;
}

img.Image _buildSepiaDuotoneBwScan({int width = 100, int height = 140}) {
  final img.Image image = img.Image(width: width, height: height);
  for (int y = 0; y < height; y++) {
    for (int x = 0; x < width; x++) {
      // Pure white paper border so paper WB stays ~1.0, testing single-hue duotone guard
      if (x < 18 || x >= width - 18 || y < 18 || y >= height - 18) {
        image.setPixelRgb(x, y, 250, 250, 250);
      } else if ((x + y) % 7 == 0) {
        image.setPixelRgb(x, y, 70, 48, 30);
      } else {
        // Sepia midtone brown (all single hue)
        image.setPixelRgb(x, y, 178, 142, 108);
      }
    }
  }
  return image;
}

img.Image _buildBwWithCornerColorWatermark({int width = 100, int height = 140}) {
  final img.Image image = _buildBwMangaPage(width: width, height: height);
  // Paint a vivid rainbow watermark in bottom-right 12x12 corner
  for (int y = height - 16; y < height - 4; y++) {
    for (int x = width - 16; x < width - 4; x++) {
      if ((x + y) % 3 == 0) {
        image.setPixelRgb(x, y, 255, 30, 30);
      } else if ((x + y) % 3 == 1) {
        image.setPixelRgb(x, y, 30, 230, 60);
      } else {
        image.setPixelRgb(x, y, 30, 90, 255);
      }
    }
  }
  return image;
}

img.Image _stitchHorizontalSprite(List<img.Image> tiles) {
  final int tileW = tiles.first.width;
  final int tileH = tiles.first.height;
  final img.Image strip = img.Image(width: tileW * tiles.length, height: tileH);
  for (int i = 0; i < tiles.length; i++) {
    img.compositeImage(strip, tiles[i], dstX: i * tileW, dstY: 0);
  }
  return strip;
}

void main() {
  late Directory tempLogDir;

  setUpAll(() {
    tempLogDir = Directory.systemTemp.createTempSync('jhentai_color_test_logs_');
    log.logDirPath = tempLogDir.path;
  });

  tearDownAll(() {
    if (tempLogDir.existsSync()) {
      tempLogDir.deleteSync(recursive: true);
    }
  });

  group('FullColorAnalyzer pixel classification', () {
    test('passes genuine full-color inner page (PNG and JPEG)', () {
      final img.Image colorPage = _buildFullColorPage();
      final PageColorAnalysisResult pngResult = FullColorAnalyzer.analyzeEncodedBytes(
        Uint8List.fromList(img.encodePng(colorPage)),
      );
      final PageColorAnalysisResult jpgResult = FullColorAnalyzer.analyzeEncodedBytes(
        Uint8List.fromList(img.encodeJpg(colorPage, quality: 85)),
      );

      expect(pngResult.isValid, isTrue);
      expect(pngResult.isColored, isTrue, reason: pngResult.toString());
      expect(jpgResult.isValid, isTrue);
      expect(jpgResult.isColored, isTrue, reason: jpgResult.toString());
    });

    test('rejects B&W manga page', () {
      final PageColorAnalysisResult result = FullColorAnalyzer.analyzeEncodedBytes(
        Uint8List.fromList(img.encodePng(_buildBwMangaPage())),
      );
      expect(result.isValid, isTrue);
      expect(result.isColored, isFalse, reason: result.toString());
    });

    test('rejects yellowed warm-paper B&W scan via color-cast correction', () {
      final PageColorAnalysisResult result = FullColorAnalyzer.analyzeEncodedBytes(
        Uint8List.fromList(img.encodeJpg(_buildYellowedPaperBwScan(), quality: 85)),
      );
      expect(result.isValid, isTrue);
      expect(result.isColored, isFalse, reason: result.toString());
    });

    test('rejects sepia single-hue duotone B&W scan', () {
      final PageColorAnalysisResult result = FullColorAnalyzer.analyzeEncodedBytes(
        Uint8List.fromList(img.encodePng(_buildSepiaDuotoneBwScan())),
      );
      expect(result.isValid, isTrue);
      expect(result.isColored, isFalse, reason: result.toString());
    });

    test('rejects B&W page with tiny corner rainbow watermark', () {
      final PageColorAnalysisResult result = FullColorAnalyzer.analyzeEncodedBytes(
        Uint8List.fromList(img.encodePng(_buildBwWithCornerColorWatermark())),
      );
      expect(result.isValid, isTrue);
      expect(result.isColored, isFalse, reason: result.toString());
    });
  });

  group('FullColorAnalyzer sprite-sheet cropping & voting', () {
    test('crops exact tile at offset=0 (including EH new parser null offset) and non-zero offsets', () {
      // Tile 0: full color, Tile 1: B&W, Tile 2: full color
      final img.Image sprite = _stitchHorizontalSprite([
        _buildFullColorPage(width: 100, height: 140),
        _buildBwMangaPage(width: 100, height: 140),
        _buildFullColorPage(width: 100, height: 140),
      ]);
      final Uint8List spriteBytes = Uint8List.fromList(img.encodePng(sprite));

      final Map<int, PageColorAnalysisResult> results = analyzeSpriteBatchTopLevel(
        SpriteBatchAnalyzeRequest(
          imageBytes: spriteBytes,
          crops: const [
            // EH new thumbnail parser marks first cell with isLarge=true, offSet=null
            SpriteCropSpec(
              sampleIndex: 0,
              isLarge: true,
              isSharedSpriteUrl: true,
              offSet: null,
              thumbWidth: 100,
              thumbHeight: 139,
            ),
            // Explicit offset=0
            SpriteCropSpec(
              sampleIndex: 10,
              isLarge: false,
              isSharedSpriteUrl: true,
              offSet: 0,
              thumbWidth: 100,
              thumbHeight: 139,
            ),
            // Non-zero offset=100 -> B&W tile
            SpriteCropSpec(
              sampleIndex: 1,
              isLarge: false,
              isSharedSpriteUrl: true,
              offSet: 100,
              thumbWidth: 100,
              thumbHeight: 139,
            ),
            // Non-zero offset=200 -> color tile
            SpriteCropSpec(
              sampleIndex: 2,
              isLarge: false,
              isSharedSpriteUrl: true,
              offSet: 200,
              thumbWidth: 100,
              thumbHeight: 139,
            ),
          ],
        ),
      );

      expect(results[0]!.isValid, isTrue);
      expect(results[0]!.isColored, isTrue);
      expect(results[10]!.isValid, isTrue);
      expect(results[10]!.isColored, isTrue);
      expect(results[1]!.isValid, isTrue);
      expect(results[1]!.isColored, isFalse);
      expect(results[2]!.isValid, isTrue);
      expect(results[2]!.isColored, isTrue);
    });

    test('out-of-bounds sprite crop returns invalid sample instead of analyzing full sprite sheet', () {
      final img.Image sprite = _stitchHorizontalSprite([
        _buildFullColorPage(width: 100, height: 140),
        _buildFullColorPage(width: 100, height: 140),
      ]);
      final Uint8List spriteBytes = Uint8List.fromList(img.encodePng(sprite));

      final Map<int, PageColorAnalysisResult> results = analyzeSpriteBatchTopLevel(
        SpriteBatchAnalyzeRequest(
          imageBytes: spriteBytes,
          crops: const [
            SpriteCropSpec(
              sampleIndex: 99,
              isLarge: false,
              isSharedSpriteUrl: true,
              offSet: 150,
              thumbWidth: 100,
              thumbHeight: 140,
            ),
          ],
        ),
      );

      expect(results[99]!.isValid, isFalse);
      expect(results[99]!.reason, 'out_of_bounds_crop');
    });

    test('majority voting handles 2/3 pass, 1/3 reject, 2/4 tie -> unknown, <3 -> unknown', () {
      expect(
        FullColorAnalyzer.computeMajorityVerdict(coloredSamples: 2, monochromeSamples: 1).status,
        FullColorVerdictStatus.pass,
      );
      expect(
        FullColorAnalyzer.computeMajorityVerdict(coloredSamples: 3, monochromeSamples: 2).status,
        FullColorVerdictStatus.pass,
      );
      expect(
        FullColorAnalyzer.computeMajorityVerdict(coloredSamples: 1, monochromeSamples: 2).status,
        FullColorVerdictStatus.reject,
      );
      expect(
        FullColorAnalyzer.computeMajorityVerdict(coloredSamples: 2, monochromeSamples: 3).status,
        FullColorVerdictStatus.reject,
      );
      expect(
        FullColorAnalyzer.computeMajorityVerdict(coloredSamples: 2, monochromeSamples: 2).status,
        FullColorVerdictStatus.unknown,
      );
      expect(
        FullColorAnalyzer.computeMajorityVerdict(coloredSamples: 2, monochromeSamples: 0).status,
        FullColorVerdictStatus.unknown,
      );
      expect(
        FullColorAnalyzer.computeMajorityVerdict(coloredSamples: 0, monochromeSamples: 2).status,
        FullColorVerdictStatus.unknown,
      );
    });
  });

  group('SmartFullColorService end-to-end offline probe', () {
    test('color cover + color inside cover + B&W inner pages MUST reject (never relies on cover)', () async {
      // 10-page sprite: pages 1 & 2 (indices 0, 1) are full color; pages 3..10 (indices 2..9) are B&W!
      final List<img.Image> tiles = [
        _buildFullColorPage(),
        _buildFullColorPage(),
        for (int i = 2; i < 10; i++) _buildBwMangaPage(),
      ];
      final Uint8List spriteBytes = Uint8List.fromList(img.encodePng(_stitchHorizontalSprite(tiles)));

      // Build real EH new-style detail HTML and parse with real EHSpiderParser!
      final StringBuffer gdtHtml = StringBuffer();
      for (int i = 0; i < 10; i++) {
        final String pos = i == 0 ? '0px' : '-${i * 100}px';
        gdtHtml.write(
          '<a href="https://e-hentai.org/s/aaaaaaaaaa/2001-${i + 1}">'
          '<div style="width:100px;height:141px;background:transparent url(https://ehgt.org/cm/test/2001-0.jpg) $pos 0 no-repeat"></div>'
          '</a>',
        );
      }
      final String detailHtml = '''
        <html><body>
          <div class="gtb"><p class="gpc">Showing 1 - 10 of 10 images</p></div>
          <table class="ptt"><tbody><tr><td>&lt;</td><td class="ptds"><a href="#">1</a></td><td>&gt;</td></tr></tbody></table>
          <div id="gdt" class="gdtl">$gdtHtml</div>
        </body></html>
      ''';

      int imageDownloads = 0;
      final SmartFullColorService service = SmartFullColorService(
        detailPageFetcher: (String url, int page) async =>
            EHSpiderParser.detailPage2RangeAndThumbnails(Headers(), detailHtml),
        imageBytesFetcher: (String url) async {
          imageDownloads++;
          return spriteBytes;
        },
        spriteBatchAnalyzer: (req) async => analyzeSpriteBatchTopLevel(req),
        cacheReader: () async => null,
        cacheWriter: (_) async {},
      );

      final FullColorVerdict verdict = await service.analyzeGallery(_makeGallery(gid: 2001));

      expect(verdict.status, FullColorVerdictStatus.reject);
      expect(verdict.coloredSamples, 0);
      expect(verdict.monochromeSamples, 3);
      // Coalesced sprite download: only 1 download for all 3 inner pages!
      expect(imageDownloads, 1);
    });

    test('real full-color inner pages pass and adaptive 3->5 sampling handles mixed pages', () async {
      // 10 pages: cover B&W, inside cover B&W, inner pages 2..9 = 6 color + 2 B&W
      // Initial picks from [2..9] (~25%, 50%, 75%) -> indices 4, 6, 7. Make index 4 B&W so first 3 disagree (2-1) -> triggers 2 extra picks!
      final List<img.Image> tiles = [
        _buildBwMangaPage(), // 0 cover
        _buildBwMangaPage(), // 1 inside cover
        _buildFullColorPage(), // 2
        _buildFullColorPage(), // 3
        _buildBwMangaPage(), // 4 (sampled in round 1)
        _buildFullColorPage(), // 5 (sampled in round 2)
        _buildFullColorPage(), // 6 (sampled in round 1)
        _buildFullColorPage(), // 7 (sampled in round 1)
        _buildFullColorPage(), // 8
        _buildBwMangaPage(), // 9
      ];
      final Uint8List spriteBytes = Uint8List.fromList(img.encodePng(_stitchHorizontalSprite(tiles)));

      int spriteDownloads = 0;
      final SmartFullColorService service = SmartFullColorService(
        detailPageFetcher: (_, __) async => DetailPageInfo(
          imageNoFrom: 0,
          imageNoTo: 9,
          imageCount: 10,
          currentPageNo: 1,
          pageCount: 1,
          thumbnails: List<GalleryThumbnail>.generate(
            10,
            (int i) => GalleryThumbnail(
              href: 'https://e-hentai.org/s/aaaaaaaaaa/2002-${i + 1}',
              isLarge: false,
              thumbUrl: 'https://ehgt.org/cm/test/2002-0.jpg',
              thumbWidth: 100,
              thumbHeight: 140,
              offSet: (i * 100).toDouble(),
            ),
          ),
        ),
        imageBytesFetcher: (_) async {
          spriteDownloads++;
          return spriteBytes;
        },
        spriteBatchAnalyzer: (req) async => analyzeSpriteBatchTopLevel(req),
        cacheReader: () async => null,
        cacheWriter: (_) async {},
      );

      final FullColorVerdict verdict = await service.analyzeGallery(_makeGallery(gid: 2002));
      expect(verdict.status, FullColorVerdictStatus.pass);
      expect(verdict.totalValidSamples, 5);
      expect(verdict.coloredSamples, 4);
      expect(verdict.monochromeSamples, 1);
      // Even across round 1 + round 2, sprite URL is downloaded ONLY ONCE!
      expect(spriteDownloads, 1);
    });

    test('other:full color tag fast-path passes with zero network probes', () async {
      int detailCalls = 0;
      final SmartFullColorService service = SmartFullColorService(
        detailPageFetcher: (_, __) async {
          detailCalls++;
          throw StateError('should not fetch');
        },
        imageBytesFetcher: (_) async => throw StateError('should not fetch'),
        spriteBatchAnalyzer: (req) async => analyzeSpriteBatchTopLevel(req),
        cacheReader: () async => null,
        cacheWriter: (_) async {},
      );

      final FullColorVerdict verdict = await service.analyzeGallery(
        _makeGallery(gid: 2003, rawTags: {'other': ['full color']}),
      );

      expect(verdict.status, FullColorVerdictStatus.pass);
      expect(verdict.reason, 'tag_full_color');
      expect(detailCalls, 0);
    });

    test('short gallery (<3 inner pages) returns unknown without rejecting', () async {
      final SmartFullColorService service = SmartFullColorService(
        detailPageFetcher: (_, __) async => DetailPageInfo(
          imageNoFrom: 0,
          imageNoTo: 3,
          imageCount: 4,
          currentPageNo: 1,
          pageCount: 1,
          thumbnails: List<GalleryThumbnail>.generate(
            4,
            (int i) => GalleryThumbnail(
              href: 'https://e-hentai.org/s/aaaaaaaaaa/2004-${i + 1}',
              isLarge: true,
              thumbUrl: 'https://ehgt.org/t/2004-$i.jpg',
            ),
          ),
        ),
        imageBytesFetcher: (_) async => Uint8List.fromList(img.encodePng(_buildBwMangaPage())),
        spriteBatchAnalyzer: (req) async => analyzeSpriteBatchTopLevel(req),
        cacheReader: () async => null,
        cacheWriter: (_) async {},
      );

      final FullColorVerdict verdict = await service.analyzeGallery(_makeGallery(gid: 2004));
      expect(verdict.status, FullColorVerdictStatus.unknown);
      expect(verdict.reason, 'insufficient_samples');
    });

    test('decode/network errors return unknown and are NEVER permanently cached', () async {
      int fetchAttempts = 0;
      String? persisted;
      final SmartFullColorService service = SmartFullColorService(
        detailPageFetcher: (_, __) async {
          fetchAttempts++;
          if (fetchAttempts == 1) {
            throw Exception('transient network failure');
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
                href: 'https://e-hentai.org/s/aaaaaaaaaa/2005-${i + 1}',
                isLarge: true,
                thumbUrl: 'https://ehgt.org/t/2005-$i.jpg',
              ),
            ),
          );
        },
        imageBytesFetcher: (_) async => Uint8List.fromList(img.encodePng(_buildFullColorPage())),
        spriteBatchAnalyzer: (req) async => analyzeSpriteBatchTopLevel(req),
        cacheReader: () async => null,
        cacheWriter: (String json) async => persisted = json,
      );

      final Gallery gallery = _makeGallery(gid: 2005);
      final FullColorVerdict first = await service.analyzeGallery(gallery);
      expect(first.status, FullColorVerdictStatus.unknown);
      expect(service.getCachedVerdict(gallery), isNull);

      // Second attempt succeeds because error was not cached!
      final FullColorVerdict second = await service.analyzeGallery(gallery);
      expect(second.status, FullColorVerdictStatus.pass);
      await service.persistCacheNow();
      expect(persisted, isNotNull);
      expect(persisted!, contains('eh_2005_abcdef1234_v1'));
    });

    test('HTTP 429 triggers short-term cooldown and is not cached', () async {
      DateTime now = DateTime(2026, 12, 17, 1, 0, 0);
      int calls = 0;
      final SmartFullColorService service = SmartFullColorService(
        detailPageFetcher: (_, __) async {
          calls++;
          throw DioException(
            requestOptions: RequestOptions(path: '/g/2006/abcdef1234/'),
            response: Response(
              requestOptions: RequestOptions(path: '/g/2006/abcdef1234/'),
              statusCode: 429,
            ),
          );
        },
        imageBytesFetcher: (_) async => Uint8List(0),
        spriteBatchAnalyzer: (req) async => analyzeSpriteBatchTopLevel(req),
        cacheReader: () async => null,
        cacheWriter: (_) async {},
        nowProvider: () => now,
        cooldownDuration: const Duration(seconds: 60),
      );

      final Gallery gallery = _makeGallery(gid: 2006);
      final FullColorVerdict v1 = await service.analyzeGallery(gallery);
      expect(v1.status, FullColorVerdictStatus.unknown);
      expect(v1.reason, 'rate_limited');
      expect(service.isInCooldown, isTrue);
      expect(calls, 1);

      // During cooldown, does not hit network
      final FullColorVerdict v2 = await service.analyzeGallery(_makeGallery(gid: 2007));
      expect(v2.status, FullColorVerdictStatus.unknown);
      expect(v2.reason, 'cooldown');
      expect(calls, 1);

      // After cooldown expires, resumes probing
      now = now.add(const Duration(seconds: 61));
      expect(service.isInCooldown, isFalse);
    });

    test('in-flight deduplication and cache persistence with TTL', () async {
      DateTime now = DateTime(2026, 12, 17, 2, 0, 0);
      String? storedJson;
      int detailCalls = 0;
      final Uint8List colorBytes = Uint8List.fromList(img.encodePng(_buildFullColorPage()));

      SmartFullColorService createService() => SmartFullColorService(
            detailPageFetcher: (_, __) async {
              detailCalls++;
              await Future<void>.delayed(const Duration(milliseconds: 20));
              return DetailPageInfo(
                imageNoFrom: 0,
                imageNoTo: 5,
                imageCount: 6,
                currentPageNo: 1,
                pageCount: 1,
                thumbnails: List<GalleryThumbnail>.generate(
                  6,
                  (int i) => GalleryThumbnail(
                    href: 'https://e-hentai.org/s/aaaaaaaaaa/2008-${i + 1}',
                    isLarge: true,
                    thumbUrl: 'https://ehgt.org/t/2008-$i.jpg',
                  ),
                ),
              );
            },
            imageBytesFetcher: (_) async => colorBytes,
            spriteBatchAnalyzer: (req) async => analyzeSpriteBatchTopLevel(req),
            cacheReader: () async => storedJson,
            cacheWriter: (String s) async => storedJson = s,
            nowProvider: () => now,
            cacheTtl: const Duration(days: 7),
          );

      final Gallery gallery = _makeGallery(gid: 2008);
      final SmartFullColorService s1 = createService();
      final List<FullColorVerdict> concurrent = await Future.wait([
        s1.analyzeGallery(gallery),
        s1.analyzeGallery(gallery),
      ]);
      expect(detailCalls, 1);
      expect(concurrent[0].status, FullColorVerdictStatus.pass);
      expect(concurrent[1].status, FullColorVerdictStatus.pass);
      await s1.persistCacheNow();

      // Reload in a fresh service instance -> hits persistent cache with 0 network calls
      final SmartFullColorService s2 = createService();
      await s2.loadCache();
      final FullColorVerdict cached = await s2.analyzeGallery(gallery);
      expect(cached.status, FullColorVerdictStatus.pass);
      expect(detailCalls, 1);

      // Advance clock past 7-day TTL -> cache expires and re-probes
      now = now.add(const Duration(days: 8));
      expect(s2.getCachedVerdict(gallery), isNull);
      await s2.analyzeGallery(gallery);
      expect(detailCalls, 2);
    });

    test('P1 #3: cancelled waiters in _probeSemaphore short-circuit with cancelled and fire 0 fetches', () async {
      final Completer<DetailPageInfo> blocker1 = Completer<DetailPageInfo>();
      final Completer<DetailPageInfo> blocker2 = Completer<DetailPageInfo>();
      final List<String> fetchedUrls = <String>[];
      final Uint8List colorBytes = Uint8List.fromList(img.encodePng(_buildFullColorPage()));

      DetailPageInfo makeInfo(int gid) => DetailPageInfo(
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

      final SmartFullColorService service = SmartFullColorService(
        maxConcurrentProbes: 2,
        detailPageFetcher: (String url, int page) {
          fetchedUrls.add(url);
          if (url.contains('/2101/')) {
            return blocker1.future;
          }
          if (url.contains('/2102/')) {
            return blocker2.future;
          }
          return Future<DetailPageInfo>.value(makeInfo(2106));
        },
        imageBytesFetcher: (_) async => colorBytes,
        spriteBatchAnalyzer: (req) async => analyzeSpriteBatchTopLevel(req),
        cacheReader: () async => null,
        cacheWriter: (_) async {},
      );

      bool oldBatchCancelled = false;
      final Future<FullColorVerdict> f1 = service.analyzeGallery(_makeGallery(gid: 2101), isCancelled: () => oldBatchCancelled);
      final Future<FullColorVerdict> f2 = service.analyzeGallery(_makeGallery(gid: 2102), isCancelled: () => oldBatchCancelled);
      // Queued behind permits 1 & 2:
      final Future<FullColorVerdict> f3 = service.analyzeGallery(_makeGallery(gid: 2103), isCancelled: () => oldBatchCancelled);
      final Future<FullColorVerdict> f4 = service.analyzeGallery(_makeGallery(gid: 2104), isCancelled: () => oldBatchCancelled);
      final Future<FullColorVerdict> f5 = service.analyzeGallery(_makeGallery(gid: 2105), isCancelled: () => oldBatchCancelled);

      // Cancel old batch and prune queued waiters immediately
      oldBatchCancelled = true;
      service.pruneCancelledProbes();

      final List<FullColorVerdict> cancelledResults = await Future.wait([f3, f4, f5]);
      for (final FullColorVerdict v in cancelledResults) {
        expect(v.status, FullColorVerdictStatus.unknown);
        expect(v.reason, 'cancelled');
      }

      // Enqueue a fresh non-cancelled gallery and release blockers
      final Future<FullColorVerdict> fresh = service.analyzeGallery(_makeGallery(gid: 2106), isCancelled: () => false);
      blocker1.complete(makeInfo(2101));
      blocker2.complete(makeInfo(2102));

      final FullColorVerdict v1 = await f1;
      final FullColorVerdict v2 = await f2;
      final FullColorVerdict vFresh = await fresh;

      expect(v1.reason, 'cancelled');
      expect(v2.reason, 'cancelled');
      expect(vFresh.status, FullColorVerdictStatus.pass);
      // Queued 2103, 2104, 2105 NEVER fired a single detail fetch!
      expect(fetchedUrls.any((u) => u.contains('/2103/') || u.contains('/2104/') || u.contains('/2105/')), isFalse);
      expect(fetchedUrls.any((u) => u.contains('/2106/')), isTrue);
    });

    test('P1 #3: shared in-flight key stays alive if only one of two callers cancels', () async {
      final Completer<DetailPageInfo> completer = Completer<DetailPageInfo>();
      final Uint8List colorBytes = Uint8List.fromList(img.encodePng(_buildFullColorPage()));

      final SmartFullColorService service = SmartFullColorService(
        detailPageFetcher: (_, __) => completer.future,
        imageBytesFetcher: (_) async => colorBytes,
        spriteBatchAnalyzer: (req) async => analyzeSpriteBatchTopLevel(req),
        cacheReader: () async => null,
        cacheWriter: (_) async {},
      );

      bool callerACancelled = false;
      final Gallery g = _makeGallery(gid: 2110);
      final Future<FullColorVerdict> fa = service.analyzeGallery(g, isCancelled: () => callerACancelled);
      final Future<FullColorVerdict> fb = service.analyzeGallery(g, isCancelled: () => false);

      callerACancelled = true;
      completer.complete(
        DetailPageInfo(
          imageNoFrom: 0,
          imageNoTo: 5,
          imageCount: 6,
          currentPageNo: 1,
          pageCount: 1,
          thumbnails: List<GalleryThumbnail>.generate(
            6,
            (int i) => GalleryThumbnail(
              href: 'https://e-hentai.org/s/aaaaaaaaaa/2110-${i + 1}',
              isLarge: true,
              thumbUrl: 'https://ehgt.org/t/2110-$i.jpg',
            ),
          ),
        ),
      );

      final FullColorVerdict vb = await fb;
      await fa;
      expect(vb.status, FullColorVerdictStatus.pass);
    });

    test('P2 #6: transient page 1 fetch error on short page 0 is NOT cached as insufficient_samples', () async {
      int page1Attempts = 0;
      final Uint8List colorBytes = Uint8List.fromList(img.encodePng(_buildFullColorPage()));

      final SmartFullColorService service = SmartFullColorService(
        detailPageFetcher: (String url, int page) async {
          if (page == 0) {
            return DetailPageInfo(
              imageNoFrom: 0,
              imageNoTo: 3,
              imageCount: 8,
              currentPageNo: 1,
              pageCount: 2,
              thumbnails: List<GalleryThumbnail>.generate(
                4,
                (int i) => GalleryThumbnail(
                  href: 'https://e-hentai.org/s/aaaaaaaaaa/2120-${i + 1}',
                  isLarge: true,
                  thumbUrl: 'https://ehgt.org/t/2120-$i.jpg',
                ),
              ),
            );
          }
          page1Attempts++;
          if (page1Attempts == 1) {
            throw Exception('transient page 1 timeout');
          }
          return DetailPageInfo(
            imageNoFrom: 4,
            imageNoTo: 7,
            imageCount: 8,
            currentPageNo: 2,
            pageCount: 2,
            thumbnails: List<GalleryThumbnail>.generate(
              4,
              (int i) => GalleryThumbnail(
                href: 'https://e-hentai.org/s/aaaaaaaaaa/2120-${i + 5}',
                isLarge: true,
                thumbUrl: 'https://ehgt.org/t/2120-${i + 4}.jpg',
              ),
            ),
          );
        },
        imageBytesFetcher: (_) async => colorBytes,
        spriteBatchAnalyzer: (req) async => analyzeSpriteBatchTopLevel(req),
        cacheReader: () async => null,
        cacheWriter: (_) async {},
      );

      final Gallery gallery = _makeGallery(gid: 2120);
      final FullColorVerdict first = await service.analyzeGallery(gallery);
      expect(first.status, FullColorVerdictStatus.unknown);
      expect(first.reason, 'network_error');
      // Must NOT have cached insufficient_samples!
      expect(service.getCachedVerdict(gallery), isNull);

      // Retry after transient error clears -> succeeds!
      final FullColorVerdict second = await service.analyzeGallery(gallery);
      expect(second.status, FullColorVerdictStatus.pass);
      expect(page1Attempts, 2);
    });
  });
}
