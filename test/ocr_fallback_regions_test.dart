import 'dart:io';

import 'package:buddy/services/ocr/ocr_chains.dart';
import 'package:buddy/services/ocr/ocr_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;

/// Lines the layout model leaves uncovered get geometric regions (design
/// §5.11). Each column must stay one region however its rows interleave with
/// the next column's: chains never cross regions, so a column cut at every
/// line reached the translation model as single lines, and a sentence the
/// model joined across that cut was rejected and left untranslated.
void main() {
  final modelDir = Platform.environment['BUDDY_OCR_MODEL_DIR'];

  test('with no layout model, each of two interleaved columns is one region '
      'and one chain', () {
    // No layout model: every line is in a fallback region.
    final ocr = OcrEngine(
      detPath: '$modelDir/ppocrv6_det.onnx',
      recPath: '$modelDir/ppocrv6_rec.onnx',
      dict: File('$modelDir/ppocrv6_dict.txt').readAsLinesSync(),
    );
    final page = image.Image(width: 1080, height: 400);
    image.fill(page, color: image.ColorRgb8(255, 255, 255));
    for (var row = 0; row < 4; row++) {
      image.drawString(
        page,
        'Left column line $row',
        font: image.arial24,
        x: 40,
        y: 40 + 40 * row,
        color: image.ColorRgb8(0, 0, 0),
      );
      // Half a row lower, so the columns' rows interleave down the page.
      image.drawString(
        page,
        'Right column line $row',
        font: image.arial24,
        x: 600,
        y: 60 + 40 * row,
        color: image.ColorRgb8(0, 0, 0),
      );
    }
    try {
      final document = ocr.recognizeDocument(image.encodePng(page));
      final texts = {for (final l in document.lines) l.id: l.text};
      expect(texts.values, hasLength(8));
      final regions = [
        for (final r in document.regions)
          [for (final id in r.lineIds) texts[id]],
      ];
      expect(regions, [
        [for (var row = 0; row < 4; row++) 'Left column line $row'],
        [for (var row = 0; row < 4; row++) 'Right column line $row'],
      ]);
      expect([
        for (final chain in ocrChains(document))
          [for (final l in chain.lines) l.text],
      ], regions);
    } finally {
      ocr.dispose();
    }
  }, skip: modelDir == null);
}
