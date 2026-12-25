import 'dart:ui';

/// Places a fitted overlay block on its source line, keeping the line's own
/// start, centre or end per [alignment], then clamps it to the image. The
/// same rect drives both the plate and glyph paint origin. The line's own
/// edge, not its region's: a region may be far wider than the line's real
/// container (a column as wide as the window), and a label guessed centred
/// or end-aligned in it jumped to the region's middle or its far edge.
Rect alignedOverlayRect({
  required Rect source,
  required Size blockSize,
  required TextAlign alignment,
  required Rect image,
}) {
  final width = blockSize.width.isFinite
      ? blockSize.width.clamp(0.0, image.width)
      : image.width;
  final height = blockSize.height.isFinite
      ? blockSize.height.clamp(0.0, image.height)
      : image.height;
  final anchorX = switch (alignment) {
    TextAlign.center => source.center.dx,
    TextAlign.end || TextAlign.right => source.right,
    _ => source.left,
  };
  var left = switch (alignment) {
    TextAlign.center => anchorX - width / 2,
    TextAlign.end || TextAlign.right => anchorX - width,
    _ => anchorX,
  };
  left = left.clamp(image.left, image.right - width);
  final top = (source.center.dy - height / 2).clamp(
    image.top,
    image.bottom - height,
  );
  return Rect.fromLTWH(left, top, width, height);
}
