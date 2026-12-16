import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_tag.dart';

enum GayModeLevel {
  standard,
  strict,
}

enum FilterDecision {
  pass,
  reject,
  unknown,
}

enum FullColorVerdictStatus {
  pass,
  reject,
  unknown,
  pending,
}

class ContentFilterConfig {
  final bool enableGayMode;
  final GayModeLevel gayModeLevel;
  final bool enableSmartFullColorMode;

  const ContentFilterConfig({
    this.enableGayMode = false,
    this.gayModeLevel = GayModeLevel.standard,
    this.enableSmartFullColorMode = false,
  });

  bool get isActive => enableGayMode || enableSmartFullColorMode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ContentFilterConfig &&
          runtimeType == other.runtimeType &&
          enableGayMode == other.enableGayMode &&
          gayModeLevel == other.gayModeLevel &&
          enableSmartFullColorMode == other.enableSmartFullColorMode;

  @override
  int get hashCode => Object.hash(enableGayMode, gayModeLevel, enableSmartFullColorMode);

  @override
  String toString() {
    return 'ContentFilterConfig(enableGayMode: $enableGayMode, gayModeLevel: $gayModeLevel, enableSmartFullColorMode: $enableSmartFullColorMode)';
  }
}

class FullColorVerdict {
  static const int currentAlgoVersion = 1;

  final FullColorVerdictStatus status;
  final int coloredSamples;
  final int monochromeSamples;
  final int totalValidSamples;
  final String? reason;
  final int algoVersion;
  final int updatedAtEpochMs;

  const FullColorVerdict({
    required this.status,
    this.coloredSamples = 0,
    this.monochromeSamples = 0,
    this.totalValidSamples = 0,
    this.reason,
    this.algoVersion = currentAlgoVersion,
    required this.updatedAtEpochMs,
  });

  bool get isFinal => status != FullColorVerdictStatus.pending;

  bool get isTransientError =>
      status == FullColorVerdictStatus.unknown &&
      (reason == 'network_error' ||
          reason == 'rate_limited' ||
          reason == 'cooldown' ||
          reason == 'decode_error' ||
          reason == 'cancelled');

  Map<String, dynamic> toJson() {
    return {
      'status': status.name,
      'coloredSamples': coloredSamples,
      'monochromeSamples': monochromeSamples,
      'totalValidSamples': totalValidSamples,
      'reason': reason,
      'algoVersion': algoVersion,
      'updatedAtEpochMs': updatedAtEpochMs,
    };
  }

  factory FullColorVerdict.fromJson(Map<String, dynamic> json) {
    final String? statusName = json['status'] as String?;
    final FullColorVerdictStatus status = FullColorVerdictStatus.values.firstWhere(
      (e) => e.name == statusName,
      orElse: () => FullColorVerdictStatus.unknown,
    );
    return FullColorVerdict(
      status: status,
      coloredSamples: (json['coloredSamples'] as num?)?.toInt() ?? 0,
      monochromeSamples: (json['monochromeSamples'] as num?)?.toInt() ?? 0,
      totalValidSamples: (json['totalValidSamples'] as num?)?.toInt() ?? 0,
      reason: json['reason'] as String?,
      algoVersion: (json['algoVersion'] as num?)?.toInt() ?? 0,
      updatedAtEpochMs: (json['updatedAtEpochMs'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FullColorVerdict &&
          runtimeType == other.runtimeType &&
          status == other.status &&
          coloredSamples == other.coloredSamples &&
          monochromeSamples == other.monochromeSamples &&
          totalValidSamples == other.totalValidSamples &&
          reason == other.reason &&
          algoVersion == other.algoVersion &&
          updatedAtEpochMs == other.updatedAtEpochMs;

  @override
  int get hashCode => Object.hash(
        status,
        coloredSamples,
        monochromeSamples,
        totalValidSamples,
        reason,
        algoVersion,
        updatedAtEpochMs,
      );

  @override
  String toString() {
    return 'FullColorVerdict(status: $status, colored: $coloredSamples, mono: $monochromeSamples, valid: $totalValidSamples, reason: $reason, v$algoVersion)';
  }
}

class ContentFilterPartition {
  final List<Gallery> visible;
  final List<Gallery> unknown;
  final int hiddenCount;
  final int pendingCount;
  final List<Gallery> galleriesNeedingFullColorProbe;

  const ContentFilterPartition({
    required this.visible,
    required this.unknown,
    required this.hiddenCount,
    required this.pendingCount,
    required this.galleriesNeedingFullColorProbe,
  });
}

/// Extracts normalized lowercase `'namespace:key'` tags from a [Gallery].
Set<String> extractNormalizedGalleryTags(Gallery gallery) {
  final Set<String> normalized = <String>{};
  for (final MapEntry<String, List<GalleryTag>> entry in gallery.tags.entries) {
    final String mapNamespace = entry.key.trim().toLowerCase();
    for (final GalleryTag tag in entry.value) {
      String ns = tag.tagData.namespace.trim().toLowerCase();
      String key = tag.tagData.key.trim().toLowerCase();
      if (ns.isEmpty) {
        ns = mapNamespace;
      }
      if (key.isEmpty) {
        continue;
      }
      if (ns.isEmpty && key.contains(':')) {
        final int idx = key.indexOf(':');
        ns = key.substring(0, idx).trim();
        key = key.substring(idx + 1).trim();
      }
      if (ns.isNotEmpty && key.isNotEmpty) {
        normalized.add('$ns:$key');
      } else if (key.isNotEmpty) {
        normalized.add(key);
      }
    }
  }
  return normalized;
}

/// Fast-path check for the E-Hentai `other:full color` tag.
bool hasFullColorTag(Gallery gallery) {
  return extractNormalizedGalleryTags(gallery).contains('other:full color');
}
