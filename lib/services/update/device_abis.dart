import 'dart:async';

import 'package:flutter/services.dart';

/// The Android runner's channel that lists the ABIs the device runs
/// (android/app/src/main/kotlin/io/github/asingingbird/buddy/MainActivity.kt).
const deviceAbisChannel = MethodChannel('buddy/device_abis');

/// The ABIs this device runs, best first, as Android lists them
/// (`Build.SUPPORTED_ABIS`: `arm64-v8a`, `armeabi-v7a`, `armeabi` on a
/// 64-bit ARM phone), or null when no runner answers, the answer is empty or
/// it takes longer than [timeout]. Read when an `.apk` build's Download
/// version is tapped, to mark the APK best for the device and grey out those
/// it can't run (owner, 2026-11-27, CH-10). It stays on the device.
Future<List<String>?> deviceAbis({
  MethodChannel channel = deviceAbisChannel,
  Duration timeout = const Duration(seconds: 2),
}) async {
  try {
    final abis = await channel
        .invokeMethod<List<Object?>>('supportedAbis')
        .timeout(timeout);
    final names = [...?abis?.whereType<String>()];
    return names.isEmpty ? null : List.unmodifiable(names);
  } on Exception {
    // MissingPluginException, PlatformException or TimeoutException.
    return null;
  }
}
