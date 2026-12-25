import 'dart:io';

import 'package:buddy/services/ocr/ocr_engine.dart';

/// Use the same downloaded package and bundled layout model as Buddy. All
/// preprocessing, tall-image tiling, detection and recognition stay in OcrEngine.
/// A path given here replaces that file, to compare other model files. The
/// Korean recognizer and its dictionary are used when the package folder has
/// both, as the app's package does.
OcrEngine openOcrEngine({
  String? detPath,
  String? recPath,
  String? dictPath,
  String? layoutPath,
  String? koreanRecPath,
  String? koreanDictPath,
  int threads = 0,
  bool spinning = false,
  bool arena = false,
}) {
  final models = Platform.environment['BUDDY_OCR_MODEL_DIR'];
  if (models == null) {
    throw StateError('set BUDDY_OCR_MODEL_DIR to the PP-OCRv6 model directory');
  }
  final packaged =
      File('$models/korean_rec.onnx').existsSync() &&
      File('$models/korean_dict.txt').existsSync();
  final koreanRec =
      koreanRecPath ?? (packaged ? '$models/korean_rec.onnx' : null);
  final koreanDict =
      koreanDictPath ?? (packaged ? '$models/korean_dict.txt' : null);
  return OcrEngine(
    detPath: detPath ?? '$models/ppocrv6_det.onnx',
    recPath: recPath ?? '$models/ppocrv6_rec.onnx',
    dict: File(dictPath ?? '$models/ppocrv6_dict.txt').readAsLinesSync(),
    koreanRecPath: koreanRec,
    koreanDict: koreanDict == null ? null : File(koreanDict).readAsLinesSync(),
    threads: threads,
    spinning: spinning,
    arena: arena,
    layoutPath:
        layoutPath ??
        Platform.script
            .resolve('../../../assets/ocr/layout_cdla.onnx')
            .toFilePath(),
    onLayoutFailure: (error, stack) {
      stderr.writeln('layout detect failed; geometric group: $error');
      stderr.writeln(stack);
    },
  );
}
