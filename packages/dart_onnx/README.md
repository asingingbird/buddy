# dart_onnx

A cross-platform Dart package for running ONNX models using ONNX Runtime via Dart FFI.
This package provides a high-level, Dart-idiomatic API for performing inference with ONNX models without writing C/C++ code.

## Installation

This copy (0.2.0) is vendored in Buddy and not published (`publish_to: none`);
`dart pub add dart_onnx` would fetch the upstream package from pub.dev (0.1.x,
without this copy's build hook). Depend on it by path:

```yaml
dependencies:
  dart_onnx:
    path: packages/dart_onnx
```

## Setup

`dart_onnx` bundles a pinned, SHA-256-verified ONNX Runtime (1.27.0) through
Dart's native-assets build hook on macOS, Android, Linux, and Windows. On those
platforms a consuming app needs no Homebrew, PATH change, or second plugin to
provide ORT.

An app that already loads ONNX Runtime through another plugin can list
platforms under `external_platforms` in its own `pubspec.yaml`. The hook then
bundles nothing for them, and the loader binds to the ONNX Runtime the other
plugin loaded, so the process holds one copy:

```yaml
hooks:
  user_defines:
    dart_onnx:
      external_platforms:
        - android
        - linux
        - windows
```

Buddy does this for Android, Linux, and Windows, where sherpa_onnx loads ONNX
Runtime; on macOS it uses the runtime this package bundles.

iOS packaging is not yet provided by this package. Use a dedicated ONNX Runtime
framework there until the dynamic iOS artifact is added (Buddy links the
`onnxruntime-c` pod).

### Overriding the runtime (development only)

For local loader debugging, `DART_ONNX_LIB_PATH` names an ONNX Runtime library
to load instead of the bundled or host-supplied one, on any platform:

```bash
# macOS
export DART_ONNX_LIB_PATH=/opt/homebrew/lib/libonnxruntime.dylib
# Linux
export DART_ONNX_LIB_PATH=/path/to/onnxruntime/lib/libonnxruntime.so
```

```cmd
set DART_ONNX_LIB_PATH=C:\path\to\onnxruntime\lib\onnxruntime.dll
```

## Basic Usage

Below is a minimal example of how to initialize the ONNX Runtime, load a model, and perform inference.

```dart
import 'dart:typed_data';
import 'package:dart_onnx/dart_onnx.dart';

void main() {
  // 1. Initialize the ONNX Runtime environment
  final env = DartONNX(loggingLevel: DartONNXLoggingLevel.warning);
  print('ONNX Runtime Version: ${env.ortVersion}');

  // 2. Load the model session
  // You can optionally specify execution providers such as CoreML or CUDA.
  final session = DartONNXSession.fromFile(
    env,
    'path/to/your/model.onnx',
    executionProviders: [
      DartONNXExecutionProvider.coreML, // Uses Apple Neural Engine if available
      DartONNXExecutionProvider.cpu,    // Fallback
    ],
  );

  // 3. Prepare input tensors
  // Ensure the shape and data type match your model's expected inputs!
  final inputData = Float32List.fromList([1.0, 2.0, 3.0, 4.0]);
  final inputTensor = DartONNXTensor.float32(
    data: inputData,
    shape: [1, 4], // Example shape: batch size 1, 4 features
  );

  // 4. Run inference
  // Pass a map of input names to tensors.
  final inputs = {'input_name': inputTensor};
  final outputs = session.run(inputs);

  // 5. Read output
  final outputTensor = outputs['output_name'];
  if (outputTensor != null) {
    final outputData = outputTensor.data as Float32List;
    print('Output data: $outputData');
  }

  // 6. Cleanup to prevent memory leaks
  inputTensor.dispose();
  for (final tensor in outputs.values) {
    tensor.dispose();
  }
  session.dispose();
}
```

## Additional Information

### Generating Test Models

The tiny ONNX models used for unit testing (`identity.onnx`, `add.onnx`, `multi_output.onnx`) are checked into the repository under `test/assets/models/`. If you need to regenerate them or add new ones, we provide a Python script:

```bash
# From the project root, ensure you have python with the 'onnx' package installed
# (e.g. via `pip install onnx` or `uv run --with onnx python3 tool/generate_test_models.py`)
python3 tool/generate_test_models.py
```

For more details on ONNX Runtime capabilities, refer to the [ONNX Runtime documentation](https://onnxruntime.ai/docs/). Feel free to open issues or contribute to this package in the [upstream repository](https://github.com/nash0x7e2/dart_onnx).
