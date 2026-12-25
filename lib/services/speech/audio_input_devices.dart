import 'package:flutter/foundation.dart';
import 'package:record/record.dart';

import '../../core/log.dart';

/// Whether the system has an audio input device (a microphone) to capture
/// from, so voice features can say "connect a microphone" instead of failing
/// generically or worse.
///
/// Checked on macOS only, where it matters: a Mac mini or Mac Studio ships
/// without a microphone. record lists the capture devices without opening
/// one.
///
/// Not on iOS: every iPhone and iPad has a built-in microphone, and record's
/// iOS listing switches the shared audio session to play-and-record (routing
/// playback to the speaker and Bluetooth) without switching it back, while an
/// inactive session can report no inputs at all. Elsewhere, and whenever the
/// list cannot be read, this answers true: only a device list that is
/// positively empty blocks voice.
Future<bool> hasAudioInputDevice() async {
  if (defaultTargetPlatform != TargetPlatform.macOS) return true;
  final recorder = AudioRecorder();
  try {
    return (await recorder.listInputDevices()).isNotEmpty;
  } on Object catch (e) {
    AppLog.log('audio', 'input device listing failed: $e');
    return true;
  } finally {
    try {
      await recorder.dispose();
    } on Object {
      // Listing never opened the device; nothing to release.
    }
  }
}
