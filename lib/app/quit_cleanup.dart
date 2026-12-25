import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../core/log.dart';
import '../services/dictionary/word_audio_cache.dart';

/// Tidying due when Buddy quits: started and never awaited, so it never
/// holds or slows the quit, and a failure is only logged. What it does not
/// finish before the process ends, the next launch's temp-folder sweep
/// clears (`scavengeBuddyTempCache`), as it does after a phone quits without
/// notice, after a crash, or for a file Windows still holds.
///
/// Today it deletes the run's pronunciation recordings (owner, 2026-11-26,
/// "Recording cache" B: each word's clip is kept until Buddy quits).
///
/// Where it starts: the orderly shutdown (`BuddyApp`'s, run by the window
/// close on Linux and Windows and by every quit on macOS), a confirmed quit
/// that skips it on Linux and Windows (`AppExitGuard.exitConfirmed`), and the
/// app's lifecycle reaching `detached` (Android, when Buddy's activity ends
/// with its engine). Back never ends it: it sends Buddy to the background on
/// every Android, and the engine stays (owner, 2026-11-30, APP-33 A), so
/// there, as on iOS, the next launch's sweep usually clears them.
abstract final class QuitCleanup {
  /// What runs; a test swaps in a fake.
  @visibleForTesting
  static Future<void> Function() task = WordAudioCache.deleteAtQuit;

  /// Starts the clean-up and returns at once.
  static void start() {
    try {
      unawaited(task().catchError(_log));
    } on Object catch (error, stack) {
      _log(error, stack);
    }
  }

  static void _log(Object error, StackTrace stack) =>
      AppLog.error('app', 'quit clean-up failed', error, stack);
}
