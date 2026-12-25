// Throwaway spike — STEP 1: verify dart_onnx can load the app's bundled
// libonnxruntime (via DART_ONNX_LIB_PATH) and create the PP-OCRv6
// det + rec sessions WITHOUT a duplicate-ORT clash. Prints input/output specs.
//
// Run:
//   DART_ONNX_LIB_PATH=<abs path to libonnxruntime> \
//     dart run bin/load_probe.dart
import 'dart:io';

import 'package:dart_onnx/dart_onnx.dart';

void main() {
  final libPath = Platform.environment['DART_ONNX_LIB_PATH'];
  stdout.writeln('DART_ONNX_LIB_PATH = $libPath');
  if (libPath == null || !File(libPath).existsSync()) {
    stderr.writeln(
      'FAIL: set DART_ONNX_LIB_PATH to the app libonnxruntime dylib',
    );
    exit(2);
  }

  stdout.writeln('Creating DartONNX env…');
  final env = DartONNX(loggingLevel: DartONNXLoggingLevel.warning);
  stdout.writeln('  ok — ORT loaded, no symbol clash.');

  final models = Platform.environment['BUDDY_OCR_MODEL_DIR'];
  if (models == null) {
    stderr.writeln('set BUDDY_OCR_MODEL_DIR to the PP-OCRv6 model directory');
    exit(2);
  }
  for (final name in ['$models/ppocrv6_det.onnx', '$models/ppocrv6_rec.onnx']) {
    stdout.writeln('Loading $name …');
    final s = DartONNXSession.fromFile(env, name);
    stdout.writeln('  inputs:  ${s.inputNames}');
    stdout.writeln('  outputs: ${s.outputNames}');
    s.dispose();
  }
  stdout.writeln(
    '\nLOAD PROBE OK ✅  (dart_onnx + shared ORT, both models opened)',
  );
}
