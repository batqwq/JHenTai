import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/service/content_filter/content_filter_models.dart';

class SpriteCropSpec {
  final int sampleIndex;
  final bool isLarge;
  final bool isSharedSpriteUrl;
  final double? offSet;
  final double? thumbWidth;
  final double? thumbHeight;

  const SpriteCropSpec({
    required this.sampleIndex,
    required this.isLarge,
    required this.isSharedSpriteUrl,
    this.offSet,
    this.thumbWidth,
    this.thumbHeight,
  });

  factory SpriteCropSpec.fromThumbnail({
    required int sampleIndex,
    required GalleryThumbnail thumbnail,
    required bool isSharedSpriteUrl,
  }) {
    return SpriteCropSpec(
      sampleIndex: sampleIndex,
      isLarge: thumbnail.isLarge,
      isSharedSpriteUrl: isSharedSpriteUrl,
      offSet: thumbnail.offSet,
      thumbWidth: thumbnail.thumbWidth,
      thumbHeight: thumbnail.thumbHeight,
    );
  }
}

class SpriteBatchAnalyzeRequest {
  final Uint8List imageBytes;
  final List<SpriteCropSpec> crops;

  const SpriteBatchAnalyzeRequest({
    required this.imageBytes,
    required this.crops,
  });
}

class PageColorAnalysisResult {
  final bool isValid;
  final bool isColored;
  final double coloredRatio;
  final double nonBlankColoredRatio;
  final int coloredGridCells;
  final double meanColoredChroma;
  final double top2AdjacentHueRatio;
  final String reason;

  const PageColorAnalysisResult({
    required this.isValid,
    required this.isColored,
    this.coloredRatio = 0.0,
    this.nonBlankColoredRatio = 0.0,
    this.coloredGridCells = 0,
    this.meanColoredChroma = 0.0,
    this.top2AdjacentHueRatio = 0.0,
    required this.reason,
  });

  const PageColorAnalysisResult.invalid(String reason)
      : this(
          isValid: false,
          isColored: false,
          reason: reason,
        );

  @override
  String toString() {
    return 'PageColorAnalysisResult(valid: $isValid, colored: $isColored, ratio: ${coloredRatio.toStringAsFixed(3)}, '
        'nonBlank: ${nonBlankColoredRatio.toStringAsFixed(3)}, cells: $coloredGridCells, '
        'chroma: ${meanColoredChroma.toStringAsFixed(1)}, top2Hue: ${top2AdjacentHueRatio.toStringAsFixed(2)}, reason: $reason)';
  }
}

/// Top-level isolate entrypoint: decodes a sprite or standalone thumbnail once
/// and analyzes every requested cell crop.
Map<int, PageColorAnalysisResult> analyzeSpriteBatchTopLevel(SpriteBatchAnalyzeRequest request) {
  final img.Image? decoded = img.decodeImage(request.imageBytes);
  final Map<int, PageColorAnalysisResult> results = <int, PageColorAnalysisResult>{};

  if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
    for (final SpriteCropSpec crop in request.crops) {
      results[crop.sampleIndex] = const PageColorAnalysisResult.invalid('decode_failed');
    }
    return results;
  }

  for (final SpriteCropSpec crop in request.crops) {
    final img.Image? cell = FullColorAnalyzer.cropThumbnailCell(
      decodedImage: decoded,
      isLarge: crop.isLarge,
      isSharedSpriteUrl: crop.isSharedSpriteUrl,
      offSet: crop.offSet,
      thumbWidth: crop.thumbWidth,
      thumbHeight: crop.thumbHeight,
    );
    if (cell == null) {
      results[crop.sampleIndex] = const PageColorAnalysisResult.invalid('out_of_bounds_crop');
      continue;
    }
    results[crop.sampleIndex] = FullColorAnalyzer.analyzeImage(cell);
  }

  return results;
}

class FullColorAnalyzer {
  static const int maxAnalysisWidth = 128;
  static const double marginTrimFraction = 0.05;
  static const int gridSize = 4;
  static const int hueBinCount = 12;

  static final Float64List _srgbToLinearLut = _buildSrgbToLinearLut();

  static Float64List _buildSrgbToLinearLut() {
    final Float64List lut = Float64List(256);
    for (int i = 0; i < 256; i++) {
      final double v = i / 255.0;
      lut[i] = v <= 0.04045 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
    }
    return lut;
  }

  /// Selects initial 3 evenly spaced distinct inner page indices (0-based),
  /// strictly skipping page 1 (index 0, cover) and page 2 (index 1, inside cover).
  static List<int> selectInitialInnerPageIndices(int totalAvailableThumbnails) {
    if (totalAvailableThumbnails <= 2) {
      return const <int>[];
    }
    const int start = 2;
    final int end = totalAvailableThumbnails - 1;
    final int availableInnerCount = end - start + 1;
    if (availableInnerCount <= 3) {
      return List<int>.generate(availableInnerCount, (int i) => start + i);
    }

    return _pickDistinctIndicesByFractions(
      start: start,
      end: end,
      fractions: const <double>[0.25, 0.50, 0.75],
      alreadyPicked: <int>{},
      maxCount: 3,
    );
  }

  /// Selects up to 2 additional distinct inner page indices (~37% & ~63%)
  /// when the first 3 samples disagree or some failed.
  static List<int> selectAdditionalInnerPageIndices(
    int totalAvailableThumbnails,
    Set<int> alreadySampled,
  ) {
    if (totalAvailableThumbnails <= 2) {
      return const <int>[];
    }
    const int start = 2;
    final int end = totalAvailableThumbnails - 1;
    return _pickDistinctIndicesByFractions(
      start: start,
      end: end,
      fractions: const <double>[0.37, 0.63],
      alreadyPicked: Set<int>.from(alreadySampled),
      maxCount: 2,
    );
  }

  static List<int> _pickDistinctIndicesByFractions({
    required int start,
    required int end,
    required List<double> fractions,
    required Set<int> alreadyPicked,
    required int maxCount,
  }) {
    final List<int> picked = <int>[];
    final int span = end - start;

    for (final double f in fractions) {
      if (picked.length >= maxCount) {
        break;
      }
      final int target = (start + (span * f)).round().clamp(start, end);
      final int? chosen = _findNearestUnusedIndex(target, start, end, alreadyPicked);
      if (chosen != null) {
        alreadyPicked.add(chosen);
        picked.add(chosen);
      }
    }

    picked.sort();
    return picked;
  }

  static int? _findNearestUnusedIndex(int target, int start, int end, Set<int> used) {
    if (!used.contains(target)) {
      return target;
    }
    final int maxDelta = math.max(target - start, end - target);
    for (int delta = 1; delta <= maxDelta; delta++) {
      final int right = target + delta;
      if (right <= end && !used.contains(right)) {
        return right;
      }
      final int left = target - delta;
      if (left >= start && !used.contains(left)) {
        return left;
      }
    }
    return null;
  }

  /// Crops the exact cell from a decoded sprite sheet or returns the full decoded image
  /// if it is a genuine standalone thumbnail.
  ///
  /// Returns `null` if sprite-sheet dimensions are missing or out-of-bounds
  /// (never falls back to analyzing the full sprite sheet!).
  static img.Image? cropThumbnailCell({
    required img.Image decodedImage,
    required bool isLarge,
    required bool isSharedSpriteUrl,
    double? offSet,
    double? thumbWidth,
    double? thumbHeight,
  }) {
    final bool hasDims = (thumbWidth ?? 0) > 0 && (thumbHeight ?? 0) > 0;
    final bool hasExplicitOffset = offSet != null;

    // NOTE: EH's new thumbnail parser leaves `offSet == null` and `isLarge == true`
    // for the first cell (`0px 0px`) of a horizontal sprite sheet!
    // Detect sprite sheets even when `offSet == 0` or `offSet == null` via shared URL
    // or when decoded image width is much larger than `thumbWidth`.
    final bool isSpriteSheet = !isLarge ||
        hasExplicitOffset ||
        isSharedSpriteUrl ||
        (hasDims && decodedImage.width >= thumbWidth! * 1.5);

    if (!isSpriteSheet) {
      return decodedImage;
    }

    if (!hasDims) {
      return null;
    }

    final int x = (offSet ?? 0).round();
    const int y = 0;
    final int w = thumbWidth!.round();
    final int h = thumbHeight!.round();

    if (x < 0 || w <= 0 || h <= 0) {
      return null;
    }
    if (x + w > decodedImage.width || y + h > decodedImage.height) {
      return null;
    }

    return img.copyCrop(decodedImage, x: x, y: y, width: w, height: h);
  }

  /// Analyzes encoded PNG/JPEG/WebP bytes of a single page (convenience wrapper for tests/direct use).
  static PageColorAnalysisResult analyzeEncodedBytes(Uint8List bytes) {
    final img.Image? decoded = img.decodeImage(bytes);
    if (decoded == null) {
      return const PageColorAnalysisResult.invalid('decode_failed');
    }
    return analyzeImage(decoded);
  }

  /// Analyzes a single cropped inner page image to determine whether it is genuinely full-color.
  static PageColorAnalysisResult analyzeImage(img.Image source) {
    if (source.width < 4 || source.height < 4) {
      return const PageColorAnalysisResult.invalid('image_too_small');
    }

    final img.Image working = source.width > maxAnalysisWidth
        ? img.copyResize(
            source,
            width: maxAnalysisWidth,
            interpolation: img.Interpolation.average,
          )
        : source;

    final int w = working.width;
    final int h = working.height;
    final int marginX = (w * marginTrimFraction).floor();
    final int marginY = (h * marginTrimFraction).floor();
    final int x0 = marginX;
    final int y0 = marginY;
    final int x1 = math.max(x0 + 1, w - marginX);
    final int y1 = math.max(y0 + 1, h - marginY);
    final int innerW = x1 - x0;
    final int innerH = y1 - y0;
    final int totalInteriorPixels = innerW * innerH;
    if (totalInteriorPixels < 16) {
      return const PageColorAnalysisResult.invalid('interior_too_small');
    }

    final double channelScale = working.maxChannelValue > 0 ? 255.0 / working.maxChannelValue : 1.0;

    // Pass 1: Estimate paper background color from bright low-saturation pixels for mild white-balance.
    double paperSumR = 0.0;
    double paperSumG = 0.0;
    double paperSumB = 0.0;
    int paperCount = 0;

    for (int y = y0; y < y1; y++) {
      for (int x = x0; x < x1; x++) {
        final img.Pixel p = working.getPixel(x, y);
        final double r = (p.r * channelScale).clamp(0.0, 255.0);
        final double g = (p.g * channelScale).clamp(0.0, 255.0);
        final double b = (p.b * channelScale).clamp(0.0, 255.0);
        final double luma = 0.299 * r + 0.587 * g + 0.114 * b;
        if (luma < 175.0) {
          continue;
        }
        final double maxC = math.max(r, math.max(g, b));
        final double minC = math.min(r, math.min(g, b));
        final double spread = maxC - minC;
        final double sat = maxC > 0 ? spread / maxC : 0.0;
        if (sat <= 0.33 && spread <= 75.0) {
          paperSumR += r;
          paperSumG += g;
          paperSumB += b;
          paperCount++;
        }
      }
    }

    double gainR = 1.0;
    double gainG = 1.0;
    double gainB = 1.0;
    if (paperCount >= math.max(8, (totalInteriorPixels * 0.05).round())) {
      final double avgR = paperSumR / paperCount;
      final double avgG = paperSumG / paperCount;
      final double avgB = paperSumB / paperCount;
      final double avgMean = (avgR + avgG + avgB) / 3.0;
      if (avgR > 1.0 && avgG > 1.0 && avgB > 1.0) {
        gainR = (avgMean / avgR).clamp(0.75, 1.35);
        gainG = (avgMean / avgG).clamp(0.75, 1.35);
        gainB = (avgMean / avgB).clamp(0.75, 1.35);
      }
    }

    // Pass 2: Evaluate corrected pixels in CIE Lab chroma + HSV saturation + 4x4 spatial spread + hue bins.
    int nonBlankPixels = 0;
    int coloredPixels = 0;
    int strongColoredPixels = 0;
    double coloredChromaSum = 0.0;

    final List<int> gridTotal = List<int>.filled(gridSize * gridSize, 0);
    final List<int> gridColored = List<int>.filled(gridSize * gridSize, 0);
    final List<int> hueBins = List<int>.filled(hueBinCount, 0);

    for (int y = y0; y < y1; y++) {
      final int gy = (((y - y0) * gridSize) ~/ innerH).clamp(0, gridSize - 1);
      for (int x = x0; x < x1; x++) {
        final int gx = (((x - x0) * gridSize) ~/ innerW).clamp(0, gridSize - 1);
        final int cellIdx = gy * gridSize + gx;
        gridTotal[cellIdx]++;

        final img.Pixel p = working.getPixel(x, y);
        final double r = (p.r * channelScale * gainR).clamp(0.0, 255.0);
        final double g = (p.g * channelScale * gainG).clamp(0.0, 255.0);
        final double b = (p.b * channelScale * gainB).clamp(0.0, 255.0);

        final double maxC = math.max(r, math.max(g, b));
        final double minC = math.min(r, math.min(g, b));
        final double spread = maxC - minC;
        final double luma = 0.299 * r + 0.587 * g + 0.114 * b;

        // Ignore near-white paper and near-black ink pixels.
        final bool isNearWhite = luma > 242.0 && spread < 15.0;
        final bool isNearBlack = luma < 18.0 || maxC < 22.0;
        if (isNearWhite || isNearBlack) {
          continue;
        }

        nonBlankPixels++;

        if (spread < 18.0) {
          continue;
        }

        final double hsvSat = maxC > 0 ? spread / maxC : 0.0;
        if (hsvSat < 0.14) {
          continue;
        }

        final double chroma = _computeLabChroma(r.round(), g.round(), b.round());
        if (chroma < 15.0) {
          continue;
        }

        coloredPixels++;
        coloredChromaSum += chroma;
        gridColored[cellIdx]++;

        if (chroma >= 24.0 && hsvSat >= 0.22 && spread >= 28.0) {
          strongColoredPixels++;
        }

        final double hueDeg = _computeHueDegrees(r, g, b, maxC, spread);
        final int bin = ((hueDeg / 360.0) * hueBinCount).floor() % hueBinCount;
        hueBins[bin]++;
      }
    }

    int coloredGridCells = 0;
    for (int i = 0; i < gridTotal.length; i++) {
      if (gridTotal[i] > 0 && (gridColored[i] / gridTotal[i]) >= 0.06) {
        coloredGridCells++;
      }
    }

    final double coloredRatio = coloredPixels / totalInteriorPixels;
    final double strongColoredRatio = strongColoredPixels / totalInteriorPixels;
    final double nonBlankColoredRatio = nonBlankPixels > 0 ? coloredPixels / nonBlankPixels : 0.0;
    final double meanColoredChroma = coloredPixels > 0 ? coloredChromaSum / coloredPixels : 0.0;

    // Circular 2-adjacent-bin peak to catch single-hue sepia / duotone scans.
    double top2AdjacentHueRatio = 0.0;
    if (coloredPixels > 0) {
      int maxPair = 0;
      for (int i = 0; i < hueBinCount; i++) {
        final int pair = hueBins[i] + hueBins[(i + 1) % hueBinCount];
        if (pair > maxPair) {
          maxPair = pair;
        }
      }
      top2AdjacentHueRatio = maxPair / coloredPixels;
    }

    final bool hasEnoughCoverage = coloredRatio >= 0.10 && nonBlankColoredRatio >= 0.16 && coloredGridCells >= 5;
    if (!hasEnoughCoverage) {
      return PageColorAnalysisResult(
        isValid: true,
        isColored: false,
        coloredRatio: coloredRatio,
        nonBlankColoredRatio: nonBlankColoredRatio,
        coloredGridCells: coloredGridCells,
        meanColoredChroma: meanColoredChroma,
        top2AdjacentHueRatio: top2AdjacentHueRatio,
        reason: 'low_color_coverage_or_spread',
      );
    }

    // Reject single-hue sepia / duotone tints unless the page is overwhelmingly vivid full color.
    final bool isSingleHueDuotone = top2AdjacentHueRatio >= 0.93 && meanColoredChroma < 38.0;
    if (isSingleHueDuotone) {
      return PageColorAnalysisResult(
        isValid: true,
        isColored: false,
        coloredRatio: coloredRatio,
        nonBlankColoredRatio: nonBlankColoredRatio,
        coloredGridCells: coloredGridCells,
        meanColoredChroma: meanColoredChroma,
        top2AdjacentHueRatio: top2AdjacentHueRatio,
        reason: 'single_hue_duotone',
      );
    }

    final bool isVividOrMultiHue = top2AdjacentHueRatio < 0.93 ||
        (strongColoredRatio >= 0.25 && coloredGridCells >= 8 && meanColoredChroma >= 38.0);

    return PageColorAnalysisResult(
      isValid: true,
      isColored: isVividOrMultiHue,
      coloredRatio: coloredRatio,
      nonBlankColoredRatio: nonBlankColoredRatio,
      coloredGridCells: coloredGridCells,
      meanColoredChroma: meanColoredChroma,
      top2AdjacentHueRatio: top2AdjacentHueRatio,
      reason: isVividOrMultiHue ? 'colored' : 'single_hue_insufficient_chroma',
    );
  }

  /// Majority vote over valid inner page samples (requires >= 3 valid samples).
  /// - `> 50%` colored -> pass
  /// - `> 50%` monochrome -> reject
  /// - tie (e.g. 2/4) or `< 3` valid samples -> unknown (never wrongly rejected as monochrome!)
  static FullColorVerdict computeMajorityVerdict({
    required int coloredSamples,
    required int monochromeSamples,
    int algoVersion = FullColorVerdict.currentAlgoVersion,
    int? nowEpochMs,
  }) {
    final int timestamp = nowEpochMs ?? DateTime.now().millisecondsSinceEpoch;
    final int totalValid = coloredSamples + monochromeSamples;

    if (totalValid < 3) {
      return FullColorVerdict(
        status: FullColorVerdictStatus.unknown,
        coloredSamples: coloredSamples,
        monochromeSamples: monochromeSamples,
        totalValidSamples: totalValid,
        reason: 'insufficient_samples',
        algoVersion: algoVersion,
        updatedAtEpochMs: timestamp,
      );
    }

    if (coloredSamples > monochromeSamples) {
      return FullColorVerdict(
        status: FullColorVerdictStatus.pass,
        coloredSamples: coloredSamples,
        monochromeSamples: monochromeSamples,
        totalValidSamples: totalValid,
        reason: 'majority_color',
        algoVersion: algoVersion,
        updatedAtEpochMs: timestamp,
      );
    }

    if (monochromeSamples > coloredSamples) {
      return FullColorVerdict(
        status: FullColorVerdictStatus.reject,
        coloredSamples: coloredSamples,
        monochromeSamples: monochromeSamples,
        totalValidSamples: totalValid,
        reason: 'majority_monochrome',
        algoVersion: algoVersion,
        updatedAtEpochMs: timestamp,
      );
    }

    return FullColorVerdict(
      status: FullColorVerdictStatus.unknown,
      coloredSamples: coloredSamples,
      monochromeSamples: monochromeSamples,
      totalValidSamples: totalValid,
      reason: 'tie',
      algoVersion: algoVersion,
      updatedAtEpochMs: timestamp,
    );
  }

  static double _computeLabChroma(int r, int g, int b) {
    final double lr = _srgbToLinearLut[r.clamp(0, 255)];
    final double lg = _srgbToLinearLut[g.clamp(0, 255)];
    final double lb = _srgbToLinearLut[b.clamp(0, 255)];

    final double x = (0.4124564 * lr + 0.3575761 * lg + 0.1804375 * lb) / 0.95047;
    final double y = 0.2126729 * lr + 0.7151522 * lg + 0.0721750 * lb;
    final double z = (0.0193339 * lr + 0.1191920 * lg + 0.9503041 * lb) / 1.08883;

    final double fx = _labF(x);
    final double fy = _labF(y);
    final double fz = _labF(z);

    final double a = 500.0 * (fx - fy);
    final double bLab = 200.0 * (fy - fz);
    return math.sqrt(a * a + bLab * bLab);
  }

  static double _labF(double t) {
    if (t > 0.008856) {
      return math.pow(t, 1.0 / 3.0).toDouble();
    }
    return 7.787 * t + (16.0 / 116.0);
  }

  static double _computeHueDegrees(double r, double g, double b, double maxC, double spread) {
    if (spread <= 0.0) {
      return 0.0;
    }
    double hue;
    if (maxC == r) {
      hue = ((g - b) / spread) % 6.0;
    } else if (maxC == g) {
      hue = ((b - r) / spread) + 2.0;
    } else {
      hue = ((r - g) / spread) + 4.0;
    }
    hue *= 60.0;
    if (hue < 0) {
      hue += 360.0;
    }
    return hue;
  }
}
