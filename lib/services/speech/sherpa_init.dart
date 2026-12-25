import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa_onnx;

import '../../core/log.dart';

/// One-time initializer for the native sherpa-onnx bindings.
///
/// The `sherpa_onnx` Flutter plugin bundles the platform dynamic library and
/// resolves it by its default filename, so the no-arg [sherpa_onnx.initBindings]
/// works inside the Flutter app context (the `dart-api-examples` pass an
/// explicit `libPath` because they run as bare Dart, outside the plugin).
///
/// Every sherpa runtime object (OfflineRecognizer / OnlineRecognizer /
/// OfflineTts) must not be constructed before this has run. Both sherpa
/// backends call [ensureSherpaInit] at the top of their heavy work, so callers
/// don't have to sequence it manually.
bool _initialized = false;

/// Initializes the sherpa-onnx native bindings exactly once. Idempotent — safe
/// to call from every backend entry point; subsequent calls are no-ops.
void ensureSherpaInit() {
  if (_initialized) return;
  sherpa_onnx.initBindings();
  _initialized = true;
  AppLog.log('sherpa', 'native bindings initialized');
}

/// The onnxruntime execution provider to request for the on-device models.
///
/// Always `cpu`. A user-facing "hardware acceleration" toggle used to map to
/// coreml / nnapi / directml, but each was a placebo or a hazard — the toggle
/// changed nothing while appearing to work:
///
///  * **CoreML (Apple)** — compiled OUT of sherpa-onnx's prebuilt static libs
///    (`add_definitions(-DSHERPA_ONNX_DISABLE_COREML)`); `session.cc` then logs
///    "CoreML is for Apple only or you have disabled CoreML. Fallback to cpu!".
///    It also rejects dynamic shapes, which VITS TTS inherently needs.
///  * **DirectML (Windows)** — measured no faster upstream; the maintainer
///    abandoned the PR for exactly that reason.
///  * **NNAPI (Android)** — no measured speedup, and VITS/Piper TTS fails on it
///    with ANEURALNETWORKS_OP_FAILED.
///  * **CUDA (NVIDIA)** — the only EP sherpa-onnx supports properly, but it
///    ships as separate GPU builds (hundreds of MB vs ~15MB) and, crucially,
///    does NOT fall back: an unsupported GPU architecture raises
///    cudaErrorNoKernelImageForDevice at inference and crashes the app. Its docs
///    also warn against it for VAD (100% CPU / system hangs), and Qwen3-ASR's
///    implementation is documented as CPU-optimized with GPU "planned".
///
/// So there is currently no execution provider worth shipping. Kept as a
/// function (rather than inlining 'cpu') so a future CUDA opt-in has one place
/// to change.
String sherpaProvider() => 'cpu';
