import 'dart:io';

import 'package:buddy/services/ocr/ocr_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;

/// A turned line's rectangle, with the real models when BUDDY_OCR_MODEL_DIR
/// names a downloaded package. Its padding follows its text's height: padded
/// by its length, a column's rectangle was five times as wide as its text and
/// its plate covered the columns beside it.
void main() {
  final modelDir = Platform.environment['BUDDY_OCR_MODEL_DIR'];

  test(
    'a line turned 90 degrees keeps a rectangle about as wide as its text',
    () {
      final ocr = OcrEngine(
        detPath: '$modelDir/ppocrv6_det.onnx',
        recPath: '$modelDir/ppocrv6_rec.onnx',
        dict: File('$modelDir/ppocrv6_dict.txt').readAsLinesSync(),
      );
      final page = image.Image(width: 900, height: 200);
      image.fill(page, color: image.ColorRgb8(255, 255, 255));
      image.drawString(
        page,
        'The museum opens at nine every morning',
        font: image.arial24,
        x: 40,
        y: 80,
        color: image.ColorRgb8(20, 20, 20),
      );
      final turned = image.copyRotate(page, angle: 90);
      try {
        final result = ocr.recognizeDocument(image.encodePng(turned));
        final line = result.lines.singleWhere((l) => l.text.contains('museum'));
        final widthPx = line.rect[2] * turned.width;
        final heightPx = line.rect[3] * turned.height;
        expect(heightPx, greaterThan(400), reason: 'the line runs down');
        expect(widthPx, lessThan(60), reason: 'padded by its 24 px text');
      } finally {
        ocr.dispose();
      }
    },
    skip: modelDir == null,
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
