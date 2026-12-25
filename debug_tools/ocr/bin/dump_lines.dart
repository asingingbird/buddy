// Prints the real engine's source-image line geometry and reading order.
import 'dart:io';

import '_engine.dart';

void main(List<String> args) {
  if (args.length != 1) {
    stderr.writeln('usage: dart run bin/dump_lines.dart <image>');
    exitCode = 2;
    return;
  }
  final engine = openOcrEngine();
  try {
    final document = engine.recognizeDocument(File(args[0]).readAsBytesSync());
    for (var i = 0; i < document.lines.length; i++) {
      final line = document.lines[i];
      final gap = i == 0 ? 0.0 : line.y - document.lines[i - 1].bottom;
      stdout.writeln(
        'L$i left=${line.x} top=${line.y} w=${line.w} h=${line.h} gapAbove=$gap order=${line.readingOrder} region=${line.regionId} text=${line.text}',
      );
    }
    stdout.writeln(
      '${document.lines.length} lines → ${document.regions.length} regions',
    );
  } finally {
    engine.dispose();
  }
}
