import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

import '../../core/log.dart';

/// Read-aloud's audio focus on Android: short focus that lets other audio
/// duck, Android's guidance for short spoken audio. Music or a podcast that
/// was playing gets quieter while Buddy reads and comes back after it,
/// instead of stopping for good at the audio package's default permanent
/// focus (owner, 2026-11-30, SPEECH-57.3 A).
///
/// Null elsewhere: on iOS a player's context is the app's one audio session,
/// which the recorder keeps mixable for dictation, so it is left as it is;
/// computers have no audio focus.
AudioContext? readAloudAudioContext() => _onAndroid
    ? AudioContext(
        android: const AudioContextAndroid(
          audioFocus: AndroidAudioFocus.gainTransientMayDuck,
        ),
      )
    : null;

bool get _onAndroid =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

/// A clip whose playback stood still while Buddy waited for it to end: on
/// Android, another app took the audio focus and the audio package paused
/// the player by itself, telling Buddy nothing. The read ends as its Stop
/// ends it ([TtsCancelled]) instead of waiting in silence with its Stop
/// still showing (owner, 2026-11-30, SPEECH-57.3 A).
class TtsPlaybackHalted implements Exception {
  const TtsPlaybackHalted();

  @override
  String toString() => 'playback halted from outside';
}

/// How long a playing clip's position may stand still before its read
/// counts it halted. A playing clip moves at every look; a paused one never.
const kReadAloudHaltAfter = Duration(seconds: 2);

/// Watches one playing clip for a halt from outside ([TtsPlaybackHalted]).
/// The clip's wait calls [check] at every [tick] while it waits; every fifth
/// call reads the player's position. Only Android pauses a player behind
/// Buddy's back, so elsewhere [check] does nothing. A position the player
/// can't give says nothing either way.
class ReadAloudHaltWatch {
  ReadAloudHaltWatch(this._player);

  /// The clip waits' own poll.
  static const tick = Duration(milliseconds: 50);
  static const _every = 5;

  final AudioPlayer _player;
  final bool _on = _onAndroid;
  int _ticks = 0;
  int _stillTicks = 0;
  Duration? _last;

  Future<void> check() async {
    if (!_on || ++_ticks % _every != 0) return;
    Duration? position;
    try {
      position = await _player.getCurrentPosition();
    } catch (_) {
      position = null;
    }
    if (position != null && position == _last) {
      _stillTicks += _every;
      if (tick * _stillTicks >= kReadAloudHaltAfter) {
        AppLog.log('tts', 'read-aloud clip halted: another app took the audio');
        throw const TtsPlaybackHalted();
      }
    } else {
      _stillTicks = 0;
    }
    _last = position;
  }
}
