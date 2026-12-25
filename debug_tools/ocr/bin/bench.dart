// Times the real engine's OCR stages on each image (design §4.1).
//
//   dart run bin/bench.dart [--runs N] [--det F] [--rec F] [--dict F]
//       [--layout F] [--korean-rec F --korean-dict F] [--script korean]
//       [--threads N] [--spin 1] [--arena 1] [--dump DIR] IMAGE...
//
// Each image runs once to warm up, then N more times (default 1); the last run
// is reported, so model warm-up stays out of the numbers. --dump makes DIR if
// it is missing and writes `<image>.lines.json` (the recognized lines, their
// confidence and the OCR milliseconds) for an evaluation scorer, and
// `<image>.chains.json`: the chains of lines it is sure of that Translate
// sends (design §5.11), each a list of line texts.
//
// `dart run` compiles just in time, which slows the Dart stages. For numbers
// like a release build: `dart build cli -t bin/bench.dart -o OUT`, then
// `OUT/bundle/bin/bench --layout ../../assets/ocr/layout_cdla.onnx IMAGE...`.
import 'dart:convert';
import 'dart:io';

import 'package:buddy/features/translate/translate_image_batch.dart';
import 'package:buddy/services/ocr/ocr_chains.dart';
import 'package:buddy/services/ocr/ocr_geometry.dart';

import '_engine.dart';

void main(List<String> args) {
  final options = <String, String>{};
  final images = <String>[];
  for (var i = 0; i < args.length; i++) {
    if (args[i].startsWith('--') && i + 1 < args.length) {
      options[args[i].substring(2)] = args[++i];
    } else {
      images.add(args[i]);
    }
  }
  final runs = int.tryParse(options['runs'] ?? '1') ?? 1;
  if (images.isEmpty || runs < 1) {
    stderr.writeln(
      'usage: dart run bin/bench.dart [--runs N] [--det F] [--rec F] '
      '[--dict F] [--layout F] [--korean-rec F --korean-dict F] '
      '[--script korean] [--threads N] [--spin 1] [--arena 1] '
      '[--dump DIR] IMAGE...',
    );
    exitCode = 2;
    return;
  }
  final dump = options['dump'];
  // Before the models load, so a folder that can't be made fails at once.
  if (dump != null) Directory(dump).createSync(recursive: true);
  final load = Stopwatch()..start();
  final engine = openOcrEngine(
    detPath: options['det'],
    recPath: options['rec'],
    dictPath: options['dict'],
    layoutPath: options['layout'],
    koreanRecPath: options['korean-rec'],
    koreanDictPath: options['korean-dict'],
    threads: int.tryParse(options['threads'] ?? '') ?? 0,
    spinning: options['spin'] == '1',
    arena: options['arena'] == '1',
  )..prewarm();
  if (options['script'] == 'korean') engine.script = OcrScript.korean;
  stdout.writeln('sessions loaded in ${load.elapsedMilliseconds} ms');
  try {
    for (final path in images) {
      final bytes = File(path).readAsBytesSync();
      final total = Stopwatch();
      var document = engine.recognizeDocument(bytes);
      for (var run = 0; run < runs; run++) {
        total
          ..reset()
          ..start();
        document = engine.recognizeDocument(bytes);
        total.stop();
      }
      final name = path.split(Platform.pathSeparator).last;
      stdout.writeln(
        '$name ${document.width}x${document.height}: '
        '${total.elapsedMilliseconds} ms; ${document.timings.describe()}',
      );
      if (dump != null) {
        File('$dump/$name.lines.json').writeAsStringSync(
          jsonEncode({
            'ms': total.elapsedMilliseconds,
            'lines': [for (final line in document.lines) line.text],
            'confidence': [
              for (final line in document.lines)
                double.parse(line.confidence.toStringAsFixed(4)),
            ],
          }),
        );
        final chains = ocrChains(
          document.withoutLinesBelow(kOcrSureConfidence),
        );
        File('$dump/$name.chains.json').writeAsStringSync(
          jsonEncode([
            for (final chain in chains) [for (final l in chain.lines) l.text],
          ]),
        );
      }
    }
  } finally {
    engine.dispose();
  }
}
