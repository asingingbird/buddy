import 'dart:io';
import 'dart:ui' as ui;

import 'package:buddy/services/ocr/ocr_engine.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart' show cjkTestFont;

/// Review 2026-11-23: a short vertical label, two characters, is too short
/// for its own axis to be trusted, and read level its tall crop was squeezed
/// to 48 px: 出口 read as 田. Read with the real models when
/// BUDDY_OCR_MODEL_DIR names a downloaded package (design §3.4, §5.8).
void main() {
  final modelDir = Platform.environment['BUDDY_OCR_MODEL_DIR'];

  testWidgets('a short vertical label is read down its height, as a column', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final cjk = ByteData.sublistView(File(cjkTestFont).readAsBytesSync());
      await (FontLoader('OcrTestCjk')..addFont(Future.value(cjk))).load();
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder)
        ..drawRect(
          const Rect.fromLTWH(0, 0, 400, 300),
          Paint()..color = Colors.white,
        );
      for (final (i, char) in ['出', '口'].indexed) {
        TextPainter(
            text: TextSpan(
              text: char,
              style: const TextStyle(
                fontFamily: 'OcrTestCjk',
                fontSize: 40,
                color: Color(0xFF141414),
              ),
            ),
            textDirection: TextDirection.ltr,
          )
          ..layout()
          ..paint(canvas, Offset(120, 60 + i * 38.0));
      }
      final picture = await recorder.endRecording().toImage(400, 300);
      final png = (await picture.toByteData(
        format: ui.ImageByteFormat.png,
      ))!.buffer.asUint8List();
      picture.dispose();

      final ocr = OcrEngine(
        detPath: '$modelDir/ppocrv6_det.onnx',
        recPath: '$modelDir/ppocrv6_rec.onnx',
        dict: File('$modelDir/ppocrv6_dict.txt').readAsLinesSync(),
      );
      try {
        final document = ocr.recognizeDocument(png);
        expect(document.lines.map((l) => l.text), ['出口']);
        final line = document.lines.single;
        expect(line.angle, 90, reason: 'a column, read top to bottom');
        expect(line.quad, isNotNull);
      } finally {
        ocr.dispose();
      }
    });
  }, skip: modelDir == null);
}
