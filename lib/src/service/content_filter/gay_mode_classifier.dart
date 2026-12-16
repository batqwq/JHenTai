import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/service/content_filter/content_filter_models.dart';

typedef FullColorVerdictLookup = FullColorVerdict? Function(Gallery gallery);

class GayModeClassifier {
  /// Verified explicit hetero / mixed-sex interaction tags on E-Hentai / ExHentai.
  static const Set<String> explicitHeteroOrMixedSexTags = {
    'mixed:group',
    'mixed:ffm threesome',
    'mixed:mmf threesome',
    'mixed:threesome',
    'mixed:foursome',
    'mixed:orgy',
    'mixed:swinging',
    'mixed:bisexual',
    'male:bisexual',
    'female:bisexual',
    'mixed:hetero',
    'female:hetero',
    'male:hetero',
    'mixed:mmf',
    'mixed:ffm',
  };

  static const Set<String> standardPositiveTags = {
    'male:yaoi',
    'male:bara',
    'male:males only',
    'mixed:males only',
  };

  static const Set<String> strictPositiveTags = {
    'male:males only',
    'mixed:males only',
  };

  static FilterDecision classifyGallery(
    Gallery gallery, {
    GayModeLevel level = GayModeLevel.standard,
  }) {
    return classifyNormalizedTags(
      extractNormalizedGalleryTags(gallery),
      level: level,
    );
  }

  static FilterDecision classifyNormalizedTags(
    Set<String> normalizedTags, {
    GayModeLevel level = GayModeLevel.standard,
  }) {
    // 1. Always reject verified explicit hetero / mixed-sex interaction tags first.
    for (final String tag in normalizedTags) {
      if (explicitHeteroOrMixedSexTags.contains(tag)) {
        return FilterDecision.reject;
      }
    }

    // 2. Check positive tags according to the active level.
    final Set<String> positiveSet = level == GayModeLevel.strict ? strictPositiveTags : standardPositiveTags;
    bool hasPositive = false;
    for (final String tag in normalizedTags) {
      if (positiveSet.contains(tag)) {
        hasPositive = true;
        break;
      }
    }

    if (!hasPositive) {
      // Do NOT blindly reject arbitrary female: / mixed: tags or untagged items; fold as unknown.
      return FilterDecision.unknown;
    }

    // 3. If positive male-only / gay tag co-exists with any female: tag or mixed:females only,
    // treat as conflicting and fold into unknown instead of passing or blindly rejecting.
    for (final String tag in normalizedTags) {
      if (tag.startsWith('female:') || tag == 'mixed:females only') {
        return FilterDecision.unknown;
      }
    }

    return FilterDecision.pass;
  }

  /// Partitions [rawGalleries] according to [config] and any cached [fullColorVerdictLookup].
  ///
  /// When [config.isActive] is false, returns [rawGalleries] untouched with zero filtering or probes.
  /// When [config.isActive] is true:
  /// - Synthetic `blockedByLocalRules` placeholders are strictly excluded from visible, unknown,
  ///   hidden counts, and probes.
  /// - Cheap Gay Mode classification always runs first; rejected galleries never trigger full-color probes.
  /// - Intersection semantics apply when both switches are enabled:
  ///   both pass -> visible; either rejects -> hidden; otherwise -> unknown (folded).
  static ContentFilterPartition partitionGalleries({
    required List<Gallery> rawGalleries,
    required ContentFilterConfig config,
    required FullColorVerdictLookup fullColorVerdictLookup,
  }) {
    if (!config.isActive) {
      return ContentFilterPartition(
        visible: List<Gallery>.from(rawGalleries),
        unknown: const <Gallery>[],
        hiddenCount: 0,
        pendingCount: 0,
        galleriesNeedingFullColorProbe: const <Gallery>[],
      );
    }

    final List<Gallery> visible = <Gallery>[];
    final List<Gallery> unknown = <Gallery>[];
    final List<Gallery> needsProbe = <Gallery>[];
    int hiddenCount = 0;
    int pendingCount = 0;

    for (final Gallery gallery in rawGalleries) {
      // CRITICAL GUARD: Never treat JHenTai's synthetic blockedByLocalRules placeholder
      // as a valid visible gallery, unknown gallery, or probe target.
      if (gallery.blockedByLocalRules) {
        continue;
      }

      final FilterDecision gayDecision = config.enableGayMode
          ? classifyGallery(gallery, level: config.gayModeLevel)
          : FilterDecision.pass;

      if (gayDecision == FilterDecision.reject) {
        hiddenCount++;
        continue;
      }

      FilterDecision fullColorDecision = FilterDecision.pass;
      bool isPending = false;

      if (config.enableSmartFullColorMode) {
        if (hasFullColorTag(gallery)) {
          fullColorDecision = FilterDecision.pass;
        } else {
          final FullColorVerdict? cached = fullColorVerdictLookup(gallery);
          if (cached != null) {
            switch (cached.status) {
              case FullColorVerdictStatus.pass:
                fullColorDecision = FilterDecision.pass;
                break;
              case FullColorVerdictStatus.reject:
                fullColorDecision = FilterDecision.reject;
                break;
              case FullColorVerdictStatus.unknown:
                fullColorDecision = FilterDecision.unknown;
                break;
              case FullColorVerdictStatus.pending:
                fullColorDecision = FilterDecision.unknown;
                isPending = true;
                break;
            }
          } else {
            fullColorDecision = FilterDecision.unknown;
            // Only probe items that have already passed Gay Mode (avoid wasting network quota on gay-unknown items).
            if (gayDecision == FilterDecision.pass) {
              isPending = true;
              needsProbe.add(gallery);
            }
          }
        }
      }

      if (fullColorDecision == FilterDecision.reject) {
        hiddenCount++;
        continue;
      }

      if (gayDecision == FilterDecision.pass && fullColorDecision == FilterDecision.pass) {
        visible.add(gallery);
      } else {
        unknown.add(gallery);
        if (isPending) {
          pendingCount++;
        }
      }
    }

    return ContentFilterPartition(
      visible: visible,
      unknown: unknown,
      hiddenCount: hiddenCount,
      pendingCount: pendingCount,
      galleriesNeedingFullColorProbe: needsProbe,
    );
  }
}
