import 'package:dart_onnx/dart_onnx.dart';

T decodeOcrRun<T>(
  DartONNXSession session,
  Map<String, DartONNXTensor> inputs,
  T Function(Map<String, DartONNXTensor>) decode, {
  DartONNXRunOptions? runOptions,
}) {
  Map<String, DartONNXTensor> outputs = const {};
  try {
    outputs = session.run(inputs, runOptions: runOptions);
    return decode(outputs);
  } finally {
    for (final tensor in outputs.values) {
      tensor.dispose();
    }
    for (final tensor in inputs.values) {
      tensor.dispose();
    }
  }
}
