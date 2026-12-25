import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/log.dart';

/// Keeps a phone's screen from turning off by itself while the user follows
/// something hands-free: a live call, which the phone's auto-lock would
/// otherwise pause as it does any hide (owner, 2026-11-30, CALL-57 A).
/// Android keeps Buddy's window on (`FLAG_KEEP_SCREEN_ON`) and iOS turns its
/// idle timer off, both through `buddy/screen_awake` (MainActivity.kt,
/// AppDelegate.swift); a computer's screen is left as it is.
abstract interface class ScreenAwake {
  /// Keeps the screen on ([on]) or lets it sleep again as it would.
  Future<void> keepOn(bool on);
}

final screenAwakeProvider = Provider<ScreenAwake>(
  (ref) => MethodChannelScreenAwake(),
);

/// [ScreenAwake] through the runners' `buddy/screen_awake` channel, on
/// Android and iOS only; [targetPlatform] stands in for the device's in
/// tests.
final class MethodChannelScreenAwake implements ScreenAwake {
  MethodChannelScreenAwake({
    this._channel = const MethodChannel('buddy/screen_awake'),
    TargetPlatform? targetPlatform,
  }) : _phone =
           !kIsWeb &&
           (targetPlatform == null
               ? Platform.isAndroid || Platform.isIOS
               : targetPlatform == TargetPlatform.android ||
                     targetPlatform == TargetPlatform.iOS);

  final MethodChannel _channel;
  final bool _phone;

  @override
  Future<void> keepOn(bool on) async {
    if (!_phone) return;
    try {
      await _channel.invokeMethod<void>('keepOn', on);
    } on Object catch (error, stack) {
      // The screen then locks as it did; the call itself goes on.
      AppLog.error('screen', 'keeping the screen on failed', error, stack);
    }
  }
}
