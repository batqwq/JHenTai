import 'dart:collection';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/service/content_filter/content_filter_models.dart';
import 'package:jhentai/src/service/content_filter/gay_mode_classifier.dart';
import 'package:jhentai/src/setting/preference_setting.dart';

Gallery _makeGallery({
  int gid = 1001,
  String token = '0123456789',
  String title = 'Sample Gallery',
  Map<String, List<String>> rawTags = const <String, List<String>>{},
  bool blockedByLocalRules = false,
}) {
  final LinkedHashMap<String, List<GalleryTag>> tags = LinkedHashMap<String, List<GalleryTag>>();
  rawTags.forEach((String ns, List<String> keys) {
    tags[ns] = keys.map((String key) => GalleryTag(tagData: TagData(namespace: ns, key: key))).toList();
  });

  return Gallery(
    galleryUrl: GalleryUrl(isEH: true, gid: gid, token: token),
    title: title,
    category: 'Doujinshi',
    cover: GalleryImage(url: 'https://ehgt.org/t/00/00/$gid.jpg'),
    pageCount: 24,
    rating: 4.5,
    hasRated: false,
    publishTime: '2026-01-01 00:00',
    isExpunged: false,
    tags: tags,
    blockedByLocalRules: blockedByLocalRules,
  );
}

void main() {
  group('PreferenceSetting content filter persistence', () {
    test('defaults both switches OFF and gayModeLevel to standard', () {
      final PreferenceSetting setting = PreferenceSetting();
      expect(setting.enableGayMode.value, isFalse);
      expect(setting.gayModeLevel.value, GayModeLevel.standard);
      expect(setting.enableSmartFullColorMode.value, isFalse);
    });

    test('backward-compatible deserialization when old config lacks new keys', () {
      final PreferenceSetting setting = PreferenceSetting();
      setting.enableGayMode.value = true;
      setting.gayModeLevel.value = GayModeLevel.strict;
      setting.enableSmartFullColorMode.value = true;

      final String legacyConfig = jsonEncode({
        'locale': 'en_US',
        'showComments': true,
      });

      setting.applyBeanConfig(legacyConfig);

      expect(setting.enableGayMode.value, isFalse);
      expect(setting.gayModeLevel.value, GayModeLevel.standard);
      expect(setting.enableSmartFullColorMode.value, isFalse);
    });

    test('round-trip config serialization preserves content filter settings', () {
      final PreferenceSetting setting = PreferenceSetting();
      setting.enableGayMode.value = true;
      setting.gayModeLevel.value = GayModeLevel.strict;
      setting.enableSmartFullColorMode.value = true;

      final String encoded = setting.toConfigString();

      final PreferenceSetting restored = PreferenceSetting();
      restored.applyBeanConfig(encoded);

      expect(restored.enableGayMode.value, isTrue);
      expect(restored.gayModeLevel.value, GayModeLevel.strict);
      expect(restored.enableSmartFullColorMode.value, isTrue);
    });

    test('falls back safely to standard if gayModeLevel is out-of-range', () {
      final PreferenceSetting setting = PreferenceSetting();
      setting.applyBeanConfig(jsonEncode({
        'enableGayMode': true,
        'gayModeLevel': 999,
        'enableSmartFullColorMode': false,
      }));
      expect(setting.enableGayMode.value, isTrue);
      expect(setting.gayModeLevel.value, GayModeLevel.standard);
      expect(setting.enableSmartFullColorMode.value, isFalse);
    });
  });

  group('GayModeClassifier', () {
    test('standard accepts male:yaoi, male:bara, male:males only, and mixed:males only', () {
      expect(
        GayModeClassifier.classifyGallery(_makeGallery(rawTags: {'male': ['yaoi']})),
        FilterDecision.pass,
      );
      expect(
        GayModeClassifier.classifyGallery(_makeGallery(rawTags: {'male': ['bara']})),
        FilterDecision.pass,
      );
      expect(
        GayModeClassifier.classifyGallery(_makeGallery(rawTags: {'male': ['males only']})),
        FilterDecision.pass,
      );
      expect(
        GayModeClassifier.classifyGallery(_makeGallery(rawTags: {'mixed': ['males only']})),
        FilterDecision.pass,
      );
    });

    test('strict accepts ONLY males only and folds yaoi/bara into unknown', () {
      expect(
        GayModeClassifier.classifyGallery(
          _makeGallery(rawTags: {'male': ['males only']}),
          level: GayModeLevel.strict,
        ),
        FilterDecision.pass,
      );
      expect(
        GayModeClassifier.classifyGallery(
          _makeGallery(rawTags: {'mixed': ['males only']}),
          level: GayModeLevel.strict,
        ),
        FilterDecision.pass,
      );
      expect(
        GayModeClassifier.classifyGallery(
          _makeGallery(rawTags: {'male': ['yaoi']}),
          level: GayModeLevel.strict,
        ),
        FilterDecision.unknown,
      );
      expect(
        GayModeClassifier.classifyGallery(
          _makeGallery(rawTags: {'male': ['bara']}),
          level: GayModeLevel.strict,
        ),
        FilterDecision.unknown,
      );
    });

    test('rejects verified explicit hetero/mixed-sex interaction tags even when positive tags exist', () {
      for (final String conflict in GayModeClassifier.explicitHeteroOrMixedSexTags) {
        final List<String> parts = conflict.split(':');
        final Gallery gallery = _makeGallery(
          rawTags: {
            'male': ['yaoi', 'males only'],
            parts[0]: [parts[1]],
          },
        );
        expect(
          GayModeClassifier.classifyGallery(gallery, level: GayModeLevel.standard),
          FilterDecision.reject,
          reason: 'Expected $conflict to reject in standard mode',
        );
        expect(
          GayModeClassifier.classifyGallery(gallery, level: GayModeLevel.strict),
          FilterDecision.reject,
          reason: 'Expected $conflict to reject in strict mode',
        );
      }
    });

    test('non-rejecting female: and mixed: tags behave properly without blind rejection', () {
      // Non-sexual mixed tag with positive tag -> pass
      expect(
        GayModeClassifier.classifyGallery(
          _makeGallery(rawTags: {
            'male': ['males only'],
            'mixed': ['mosaic censorship', 'story arc'],
          }),
        ),
        FilterDecision.pass,
      );

      // Arbitrary female: tag alone -> unknown (NOT blindly rejected)
      expect(
        GayModeClassifier.classifyGallery(
          _makeGallery(rawTags: {
            'female': ['sole female', 'glasses'],
          }),
        ),
        FilterDecision.unknown,
      );

      // Positive male tag + arbitrary female: tag -> conflict folded into unknown
      expect(
        GayModeClassifier.classifyGallery(
          _makeGallery(rawTags: {
            'male': ['yaoi'],
            'female': ['big breasts'],
          }),
        ),
        FilterDecision.unknown,
      );
    });

    test('untagged, weak-only, and title-word galleries fold into unknown', () {
      expect(
        GayModeClassifier.classifyGallery(_makeGallery(title: '[Yaoi] Bara Boys Only')),
        FilterDecision.unknown,
      );
      expect(
        GayModeClassifier.classifyGallery(_makeGallery(rawTags: {'male': ['sole male', 'anal']})),
        FilterDecision.unknown,
      );
    });
  });

  group('GayModeClassifier.partitionGalleries', () {
    test('both switches OFF causes zero behavior change and preserves blockedByLocalRules placeholder', () {
      final Gallery placeholder = _makeGallery(gid: 1, blockedByLocalRules: true);
      final Gallery normal = _makeGallery(gid: 2);

      final ContentFilterPartition partition = GayModeClassifier.partitionGalleries(
        rawGalleries: [placeholder, normal],
        config: const ContentFilterConfig(),
        fullColorVerdictLookup: (_) => throw StateError('must not lookup when off'),
      );

      expect(partition.visible, [placeholder, normal]);
      expect(partition.unknown, isEmpty);
      expect(partition.hiddenCount, 0);
      expect(partition.pendingCount, 0);
      expect(partition.galleriesNeedingFullColorProbe, isEmpty);
    });

    test('blockedByLocalRules placeholder is never exposed as visible, unknown, or probe target when filter active', () {
      final Gallery placeholder = _makeGallery(
        gid: 1,
        rawTags: {'male': ['males only'], 'other': ['full color']},
        blockedByLocalRules: true,
      );
      final Gallery untaggedPlaceholder = _makeGallery(gid: 2, blockedByLocalRules: true);
      final Gallery validGay = _makeGallery(gid: 3, rawTags: {'male': ['yaoi']});

      final ContentFilterPartition partition = GayModeClassifier.partitionGalleries(
        rawGalleries: [placeholder, untaggedPlaceholder, validGay],
        config: const ContentFilterConfig(enableGayMode: true, enableSmartFullColorMode: true),
        fullColorVerdictLookup: (_) => null,
      );

      expect(partition.visible, isEmpty);
      expect(partition.unknown, [validGay]);
      expect(partition.hiddenCount, 0);
      expect(partition.galleriesNeedingFullColorProbe, [validGay]);
    });

    test('intersection semantics when both Gay Mode and Smart Full-Color Mode are ON', () {
      final Gallery bothPassByTag = _makeGallery(
        gid: 1,
        rawTags: {'male': ['males only'], 'other': ['full color']},
      );
      final Gallery gayPassColorCachedPass = _makeGallery(
        gid: 2,
        rawTags: {'male': ['yaoi']},
      );
      final Gallery gayPassColorCachedReject = _makeGallery(
        gid: 3,
        rawTags: {'male': ['bara']},
      );
      final Gallery gayPassColorPending = _makeGallery(
        gid: 4,
        rawTags: {'male': ['yaoi']},
      );
      final Gallery gayRejectColorTag = _makeGallery(
        gid: 5,
        rawTags: {'male': ['yaoi'], 'mixed': ['ffm threesome'], 'other': ['full color']},
      );
      final Gallery gayUnknownColorTag = _makeGallery(
        gid: 6,
        rawTags: {'other': ['full color']},
      );
      final Gallery gayUnknownColorCachedReject = _makeGallery(
        gid: 7,
        rawTags: {'language': ['japanese']},
      );

      final Map<int, FullColorVerdict> verdicts = {
        2: const FullColorVerdict(status: FullColorVerdictStatus.pass, coloredSamples: 3, totalValidSamples: 3, updatedAtEpochMs: 1),
        3: const FullColorVerdict(status: FullColorVerdictStatus.reject, monochromeSamples: 3, totalValidSamples: 3, updatedAtEpochMs: 1),
        7: const FullColorVerdict(status: FullColorVerdictStatus.reject, monochromeSamples: 3, totalValidSamples: 3, updatedAtEpochMs: 1),
      };

      final ContentFilterPartition partition = GayModeClassifier.partitionGalleries(
        rawGalleries: [
          bothPassByTag,
          gayPassColorCachedPass,
          gayPassColorCachedReject,
          gayPassColorPending,
          gayRejectColorTag,
          gayUnknownColorTag,
          gayUnknownColorCachedReject,
        ],
        config: const ContentFilterConfig(enableGayMode: true, enableSmartFullColorMode: true),
        fullColorVerdictLookup: (Gallery g) => verdicts[g.gid],
      );

      expect(partition.visible, [bothPassByTag, gayPassColorCachedPass]);
      expect(partition.unknown, [gayPassColorPending, gayUnknownColorTag]);
      // Hidden: gid 3 (color reject), gid 5 (gay reject), gid 7 (color reject)
      expect(partition.hiddenCount, 3);
      // Pending: only gid 4 (gayPassColorPending)
      expect(partition.pendingCount, 1);
      // Only gid 4 needs a probe; gay-rejected gid 5 and gay-unknown gid 6 never probe!
      expect(partition.galleriesNeedingFullColorProbe, [gayPassColorPending]);
    });
  });
}
