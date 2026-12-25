// Draws PicoDet blocks decoded by the app's LayoutAnalyzer.
import 'dart:io';

import 'package:buddy/services/ocr/layout_analyzer.dart';
import 'package:dart_onnx/dart_onnx.dart';
import 'package:image/image.dart' as img;

void main(List<String> args) {
  if (args.length != 2) {
    stderr.writeln('usage: dart run bin/layout_boxes.dart <input> <output>');
    exitCode = 2;
    return;
  }
  final src = img.decodeImage(File(args[0]).readAsBytesSync());
  if (src == null) throw const FormatException('unreadable image');
  final env = DartONNX(loggingLevel: DartONNXLoggingLevel.fatal);
  final model = Platform.script
      .resolve('../../../assets/ocr/layout_cdla.onnx')
      .toFilePath();
  final session = DartONNXSession.fromFile(env, model);
  try {
    final blocks = LayoutAnalyzer(session).analyze(src);
    for (final block in blocks) {
      final rect = block.rect;
      img.drawRect(
        src,
        x1: (rect[0] * src.width).round(),
        y1: (rect[1] * src.height).round(),
        x2: ((rect[0] + rect[2]) * src.width).round(),
        y2: ((rect[1] + rect[3]) * src.height).round(),
        color: block.cls == 0
            ? img.ColorRgba8(255, 0, 0, 255)
            : img.ColorRgba8(0, 128, 255, 255),
        thickness: 3,
      );
      stdout.writeln(
        '${LayoutBlock.labels[block.cls]} ${block.score.toStringAsFixed(2)} $rect',
      );
    }
    File(args[1]).writeAsBytesSync(img.encodePng(src));
    stdout.writeln('${blocks.length} blocks; saved ${args[1]}');
  } finally {
    session.dispose();
  }
}
