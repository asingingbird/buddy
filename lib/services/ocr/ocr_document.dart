import 'dart:math' as math;

/// Structured OCR output. Geometry is normalized to the source image.
class OcrDocument {
  const OcrDocument({
    required this.width,
    required this.height,
    required this.lines,
    required this.regions,
    this.rules = const [],
    this.timings = const OcrTimings(),
  });

  const OcrDocument.empty()
    : width = 0,
      height = 0,
      lines = const [],
      regions = const [],
      rules = const [],
      timings = const OcrTimings();

  final int width;
  final int height;
  final List<OcrTextLine> lines;
  final List<OcrLayoutRegion> regions;

  /// Frames, table rules and box borders outside the text, normalized
  /// `[left, top, width, height]` (`ocrRules`): the lines a translation
  /// tries to stay inside (IMG-10 B).
  final List<List<double>> rules;

  /// How long the worker spent on each stage producing this document.
  final OcrTimings timings;

  /// This document without its lines under [confidence], and without the
  /// regions that leaves empty.
  OcrDocument withoutLinesBelow(double confidence) {
    final kept = [
      for (final line in lines)
        if (line.confidence >= confidence) line,
    ];
    if (kept.length == lines.length) return this;
    final ids = {for (final line in kept) line.id};
    return OcrDocument(
      width: width,
      height: height,
      lines: List.unmodifiable(kept),
      regions: List.unmodifiable([
        for (final region in regions)
          if (region.lineIds.any(ids.contains))
            OcrLayoutRegion(
              id: region.id,
              kind: region.kind,
              rect: region.rect,
              lineIds: List.unmodifiable(region.lineIds.where(ids.contains)),
              readingOrder: region.readingOrder,
            ),
      ]),
      rules: rules,
      timings: timings,
    );
  }
}

/// Milliseconds per OCR stage, for the debug log and the benchmark tool.
/// Durations and counts only: never recognized text, which can be private.
class OcrTimings {
  const OcrTimings({
    this.decodeMs = 0,
    this.detectMs = 0,
    this.recognizeMs = 0,
    this.layoutMs = 0,
    this.lines = 0,
  });

  final int decodeMs;
  final int detectMs;
  final int recognizeMs;
  final int layoutMs;

  /// How many detected lines recognition read.
  final int lines;

  String describe() =>
      'decode $decodeMs ms, detect $detectMs ms, '
      'recognize $recognizeMs ms ($lines lines), layout $layoutMs ms';
}

class OcrTextLine {
  const OcrTextLine({
    required this.id,
    required this.text,
    required this.rect,
    required this.readingOrder,
    required this.estimatedLineHeight,
    this.regionId,
    this.confidence = 1,
    this.angle = 0,
    this.quad,
    this.ink,
    this.weight,
    this.background,
    this.charEdges,
  });

  final String id;
  final String text;

  /// Normalized [left, top, width, height].
  final List<double> rect;
  final int readingOrder;
  final double estimatedLineHeight;
  final String? regionId;
  final double confidence;

  /// The turn, in degrees clockwise, that reads the line upright: its long
  /// axis, plus 180 when it was read upside down. 0 for a level line.
  final double angle;

  /// Normalized corners, x then y, of the line along its axis (top-left,
  /// top-right, bottom-right, bottom-left as read); null for a level line,
  /// which [rect] describes.
  final List<double>? quad;

  /// The colour of the line's text, 0xAARRGGBB, as read from its crop
  /// (`ocrInkColour`); null when unknown.
  final int? ink;

  /// How heavy its strokes are, their width over the text's height, as read
  /// from its crop (`ocrInkOf`; bold per `ocrLooksBold`); null when unknown.
  final double? weight;

  /// The colour behind the line's text, 0xAARRGGBB, as read from its crop
  /// (`ocrInkOf`); null when unknown.
  final int? background;

  /// Where [text] lies along the line, as the recognizer placed it: for
  /// each code unit of [text], and after its last, the fraction of the
  /// line's length (along [quad] when it has one, else across [rect]) where
  /// it begins, in reading order. Null when unknown (a vision model, an
  /// older history).
  final List<double>? charEdges;

  double get x => rect[0];
  double get y => rect[1];
  double get w => rect[2];
  double get h => rect[3];
  double get right => x + w;
  double get bottom => y + h;
  double get centerX => x + w / 2;
  double get centerY => y + h / 2;

  OcrTextLine copyWith({
    int? readingOrder,
    String? regionId,
    bool clearRegionId = false,
  }) => OcrTextLine(
    id: id,
    text: text,
    rect: rect,
    readingOrder: readingOrder ?? this.readingOrder,
    estimatedLineHeight: estimatedLineHeight,
    regionId: clearRegionId ? null : (regionId ?? this.regionId),
    confidence: confidence,
    angle: angle,
    quad: quad,
    ink: ink,
    weight: weight,
    background: background,
    charEdges: charEdges,
  );
}

enum OcrRegionKind {
  text,
  title,
  caption,
  list,
  table,
  header,
  footer,
  reference,
  equation,
  unknown,
}

class OcrLayoutRegion {
  const OcrLayoutRegion({
    required this.id,
    required this.kind,
    required this.rect,
    required this.lineIds,
    required this.readingOrder,
  });

  final String id;
  final OcrRegionKind kind;

  /// Normalized [left, top, width, height].
  final List<double> rect;
  final List<String> lineIds;
  final int readingOrder;

  double get x => rect[0];
  double get y => rect[1];
  double get w => rect[2];
  double get h => rect[3];
  double get right => x + w;
  double get bottom => y + h;
}

List<double> unionOcrRects(Iterable<List<double>> rects) {
  final values = rects.toList();
  if (values.isEmpty) return const [0, 0, 0, 0];
  var left = values.first[0];
  var top = values.first[1];
  var right = left + values.first[2];
  var bottom = top + values.first[3];
  for (final r in values.skip(1)) {
    left = math.min(left, r[0]);
    top = math.min(top, r[1]);
    right = math.max(right, r[0] + r[2]);
    bottom = math.max(bottom, r[1] + r[3]);
  }
  return [left, top, right - left, bottom - top];
}
