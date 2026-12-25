// Prints the app's recognized lines with normalized source-image boxes.
import 'dart:io';

import '_engine.dart';

void main(List<String> args) {
  if (args.length != 1) {
    stderr.writeln('usage: dart run bin/ocr.dart <image-path>');
    exitCode = 2;
    return;
  }
  final engine = openOcrEngine();
  try {
    final document = engine.recognizeDocument(File(args[0]).readAsBytesSync());
    stdout.writeln('image ${document.width}x${document.height}');
    stdout.writeln('recognized ${document.lines.length} lines');
    for (final line in document.lines) {
      stdout.writeln(
        '[${line.rect.map((n) => n.toStringAsFixed(3)).join(',')}]  ${line.text}',
      );
    }
  } finally {
    engine.dispose();
  }
}
