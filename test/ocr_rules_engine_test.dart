import 'dart:io';

import 'package:buddy/services/ocr/ocr_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;

/// IMG-10 B (owner, 2026-11-22): a recognized document carries the frames
/// and rules around its text, the walls a translation tries to stay inside.
void main() {
  final modelDir = Platform.environment['BUDDY_OCR_MODEL_DIR'];

  test('a framed paragraph\'s document carries the frame\'s sides, and no '
      'wall inside its text', () {
    final ocr = OcrEngine(
      detPath: '$modelDir/ppocrv6_det.onnx',
      recPath: '$modelDir/ppocrv6_rec.onnx',
      dict: File('$modelDir/ppocrv6_dict.txt').readAsLinesSync(),
    );
    final page = image.Image(width: 900, height: 500);
    image.fill(page, color: image.ColorRgb8(255, 255, 255));
    for (var row = 0; row < 4; row++) {
      image.drawString(
        page,
        'A framed paragraph line $row of text',
        font: image.arial24,
        x: 120,
        y: 120 + 44 * row,
        color: image.ColorRgb8(0, 0, 0),
      );
    }
    // The frame: 2 px red lines, 60 px from the text.
    final red = image.ColorRgb8(200, 30, 30);
    image.fillRect(page, x1: 60, y1: 60, x2: 840, y2: 61, color: red);
    image.fillRect(page, x1: 60, y1: 400, x2: 840, y2: 401, color: red);
    image.fillRect(page, x1: 60, y1: 60, x2: 61, y2: 401, color: red);
    image.fillRect(page, x1: 839, y1: 60, x2: 840, y2: 401, color: red);
    try {
      final document = ocr.recognizeDocument(image.encodePng(page));
      expect(document.lines, isNotEmpty);
      final rules = document.rules;
      expect(rules, hasLength(4), reason: '$rules');
      for (final r in rules) {
        for (final l in document.lines) {
          final w =
              (r[0] + r[2]).clamp(l.x, l.right) - r[0].clamp(l.x, l.right);
          final h =
              (r[1] + r[3]).clamp(l.y, l.bottom) - r[1].clamp(l.y, l.bottom);
          expect(w * h, 0, reason: 'wall $r inside line ${l.text}');
        }
      }
    } finally {
      ocr.dispose();
    }
  }, skip: modelDir == null);
}
