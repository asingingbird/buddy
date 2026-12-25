import 'package:buddy/services/ocr/ocr_document.dart';

/// A document whose flows are [blocks], each of its lines as read: each
/// block a region of its own, its lines stacked one under another, the
/// blocks far apart, as the OCR tool's fakes return them.
OcrDocument ocrDocumentOfBlocks(List<List<String>> blocks) {
  final lines = <OcrTextLine>[];
  final regions = <OcrLayoutRegion>[];
  const lineHeight = 0.02, pitch = 0.03;
  var top = 0.05;
  for (final (b, block) in blocks.indexed) {
    final ids = <String>[];
    final blockTop = top;
    for (final text in block) {
      final id = 'l${lines.length}';
      ids.add(id);
      lines.add(
        OcrTextLine(
          id: id,
          text: text,
          rect: [0.1, top, 0.6, lineHeight],
          readingOrder: lines.length,
          estimatedLineHeight: lineHeight,
          regionId: 'r$b',
        ),
      );
      top += pitch;
    }
    regions.add(
      OcrLayoutRegion(
        id: 'r$b',
        kind: OcrRegionKind.text,
        rect: [0.1, blockTop, 0.6, top - pitch + lineHeight - blockTop],
        lineIds: ids,
        readingOrder: b,
      ),
    );
    top += 0.12;
  }
  return OcrDocument(width: 1000, height: 1000, lines: lines, regions: regions);
}
