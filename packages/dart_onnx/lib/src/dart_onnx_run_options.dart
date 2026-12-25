import 'dart:ffi';

import 'package:ffi/ffi.dart';

import 'ffi/ort_bindings.dart';
import 'ort_ffi.dart';

/// Owned by one request. Dispose only after all runs and cancellation users
/// have acknowledged that they no longer use the pointer.
class DartONNXRunOptions {
  DartONNXRunOptions()
    : pointer = using((arena) {
        final output = arena<Pointer<OrtRunOptions>>();
        final ort = OrtFFI.instance;
        final create = ort.api.ref.CreateRunOptions
            .asFunction<
              Pointer<OrtStatus> Function(Pointer<Pointer<OrtRunOptions>>)
            >();
        ort.checkStatus(create(output));
        return output.value;
      });

  final Pointer<OrtRunOptions> pointer;
  bool _disposed = false;

  static void terminateAddress(int address) {
    final ort = OrtFFI.instance;
    final terminate = ort.api.ref.RunOptionsSetTerminate
        .asFunction<Pointer<OrtStatus> Function(Pointer<OrtRunOptions>)>();
    ort.checkStatus(terminate(Pointer.fromAddress(address)));
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    OrtFFI.instance.api.ref.ReleaseRunOptions
        .asFunction<void Function(Pointer<OrtRunOptions>)>()(pointer);
  }
}
