import 'dart:math' as math;

/// Covers one source axis with overlapping strips that always advance.
Iterable<({int top, int height, int overlap})> ocrStrips(
  int width,
  int height, {
  int? overlapPixels,
}) sync* {
  if (width <= 0 || height <= 0) {
    throw ArgumentError('Invalid image dimensions');
  }
  final overlap = (overlapPixels ?? math.max(64, width ~/ 8)).clamp(
    0,
    width ~/ 2,
  );
  final step = math.max(1, width - overlap);
  for (var top = 0; top < height; top += step) {
    final stripHeight = math.min(width, height - top);
    yield (top: top, height: stripHeight, overlap: overlap);
    if (top + stripHeight >= height) break;
  }
}
