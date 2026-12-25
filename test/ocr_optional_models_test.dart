import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/services/ocr/ocr_engine.dart';
import 'package:buddy/services/ocr/ocr_geometry.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;

/// Review 2026-11-23: the layout model and the Korean recognizer are
/// optional, yet a broken layout file failed the worker's start, so OCR could
/// not run at all, and a broken Korean recognizer failed every request that
/// needed it. Read with the real models when BUDDY_OCR_MODEL_DIR names a
/// downloaded package.
void main() {
  final modelDir = Platform.environment['BUDDY_OCR_MODEL_DIR'];
  const missing = '/nonexistent/buddy-ocr-test/model.onnx';

  List<int> picture() {
    final page = image.Image(width: 640, height: 200);
    image.fill(page, color: image.ColorRgb8(255, 255, 255));
    image.drawString(
      page,
      'Opening hours are nine to six',
      font: image.arial24,
      x: 40,
      y: 80,
      color: image.ColorRgb8(20, 20, 20),
    );
    return image.encodePng(page);
  }

  OcrEngine engine({
    String? layoutPath,
    String? koreanRecPath,
    required List<Object> failures,
  }) => OcrEngine(
    detPath: '$modelDir/ppocrv6_det.onnx',
    recPath: '$modelDir/ppocrv6_rec.onnx',
    dict: File('$modelDir/ppocrv6_dict.txt').readAsLinesSync(),
    layoutPath: layoutPath,
    koreanRecPath: koreanRecPath,
    koreanDict: koreanRecPath == null ? null : const ['가', '나'],
    onLayoutFailure: (error, _) => failures.add(error),
    onKoreanFailure: (error, _) => failures.add(error),
  );

  test(
    'a layout model that cannot be loaded leaves OCR working, told once',
    () {
      final failures = <Object>[];
      final ocr = engine(layoutPath: missing, failures: failures);
      try {
        ocr.prewarm();
        for (var i = 0; i < 2; i++) {
          final document = ocr.recognizeDocument(Uint8List.fromList(picture()));
          expect(document.lines.map((l) => l.text), [
            'Opening hours are nine to six',
          ]);
        }
        expect(failures, hasLength(1));
      } finally {
        ocr.dispose();
      }
    },
    skip: modelDir == null,
  );

  test('a Korean recognizer that cannot be loaded leaves the general one '
      'reading, told once', () {
    final failures = <Object>[];
    final ocr = engine(koreanRecPath: missing, failures: failures)
      ..script = OcrScript.korean;
    try {
      for (var i = 0; i < 2; i++) {
        final document = ocr.recognizeDocument(Uint8List.fromList(picture()));
        expect(document.lines.map((l) => l.text), [
          'Opening hours are nine to six',
        ]);
      }
      expect(failures, hasLength(1));
    } finally {
      ocr.dispose();
    }
  }, skip: modelDir == null);
}
