// Draws the exact line boxes returned by the app's OCR pipeline.
import 'dart:io';

import 'package:image/image.dart' as img;

import '_engine.dart';

void main(List<String> args) {
  if (args.length != 2) {
    stderr.writeln('usage: dart run bin/ocr_boxes.dart <input> <output>');
    exitCode = 2;
    return;
  }
  final bytes = File(args[0]).readAsBytesSync();
  final src = img.decodeImage(bytes);
  if (src == null) throw const FormatException('unreadable image');
  final engine = openOcrEngine();
  try {
    final lines = engine.recognizeDocument(bytes).lines;
    for (final line in lines) {
      final r = line.rect;
      img.drawRect(
        src,
        x1: (r[0] * src.width).round(),
        y1: (r[1] * src.height).round(),
        x2: ((r[0] + r[2]) * src.width).round(),
        y2: ((r[1] + r[3]) * src.height).round(),
        color: img.ColorRgba8(255, 0, 0, 255),
        thickness: 2,
      );
      stdout.writeln('$r: ${line.text}');
    }
    File(args[1]).writeAsBytesSync(img.encodePng(src));
    stdout.writeln('${lines.length} lines; saved ${args[1]}');
  } finally {
    engine.dispose();
  }
}
