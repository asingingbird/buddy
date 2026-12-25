import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';

/// Plays Youdao's pronunciation recordings one at a time, on one
/// [AudioPlayer] made on the first clip: Lookup's, Saved words' and Call's
/// word buttons.
///
/// Each recording is downloaded by Buddy ([download], the Youdao lookups'
/// client) and the player is given the local copy: a platform media player
/// fetching the URL itself sends a User-Agent naming the OS and its media
/// stack, and on Linux does not check the certificate (PA-api-1). The copy
/// is the downloader's, kept for the run so a repeat tap plays at once
/// ([WordAudioCache]); this player never deletes it.
///
/// A clip can fail before it plays (no network, a recording the player
/// cannot open: the download or `play()` throws) or while it plays (the
/// decoder gives up: the player reports it on its event stream after
/// `play()` has returned). Both reach [onFailed], once a clip, so a screen
/// answers either with the same feedback, and the player is stopped, so the
/// next tap starts afresh. A clip that plays to its end reaches [onEnded].
class PronunciationClipPlayer {
  PronunciationClipPlayer({
    required this.download,
    required this.onFailed,
    this.onEnded,
  });

  /// The recording at a URL, as a local file the downloader keeps.
  final Future<File> Function(String url) download;
  final void Function(Object error, StackTrace? stack) onFailed;
  final void Function()? onEnded;

  AudioPlayer? _player;
  StreamSubscription<AudioEvent>? _events;
  bool _disposed = false;

  /// Counts the clips asked for; the last one is the one that may play.
  int _clip = 0;
  _ClipPhase _phase = _ClipPhase.idle;

  /// A failure the player reported while `play()` was still starting the
  /// clip: `play()` throws most of them itself, and one it does not throw is
  /// answered once it returns.
  (Object, StackTrace?)? _startFailure;

  /// Stops the clip before, downloads [url] and plays it from its start.
  /// [proceed], asked once the last clip has stopped and again once the
  /// recording is in, can still call it off. Returns whether the clip
  /// started.
  Future<bool> play(String url, {bool Function()? proceed}) async {
    if (_disposed) return false;
    final clip = ++_clip;
    _phase = _ClipPhase.idle;
    bool calledOff() =>
        clip != _clip || _disposed || !(proceed?.call() ?? true);
    AudioPlayer? player;
    try {
      player = _player ??= _open();
      await player.stop();
      if (calledOff()) return false;
      final file = await download(url);
      if (calledOff()) return false;
      _phase = _ClipPhase.starting;
      _startFailure = null;
      await player.play(DeviceFileSource(file.path));
      if (clip != _clip || _disposed) return true;
      if (_startFailure case (final error, final stack)?) {
        _fail(player, error, stack);
        return false;
      }
      if (_phase == _ClipPhase.starting) _phase = _ClipPhase.playing;
      return true;
    } catch (error, stack) {
      // A clip the user has already replaced is not worth a notice.
      if (clip != _clip || _disposed) return false;
      _phase = _ClipPhase.idle;
      if (player != null) _quietly(player.stop());
      onFailed(error, stack);
      return false;
    }
  }

  /// Stops the clip that is playing, if one is; no failure is reported for it.
  Future<void> stop() async {
    _clip++;
    _phase = _ClipPhase.idle;
    await _player?.stop();
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _phase = _ClipPhase.idle;
    await _events?.cancel();
    await _player?.dispose();
  }

  AudioPlayer _open() {
    final player = AudioPlayer();
    _events = player.eventStream.listen(
      (event) {
        if (event.eventType != AudioEventType.complete) return;
        _phase = _ClipPhase.idle;
        if (!_disposed) onEnded?.call();
      },
      onError: (Object error, StackTrace stack) {
        switch (_phase) {
          case _ClipPhase.starting:
            _startFailure ??= (error, stack);
          case _ClipPhase.playing:
            _fail(player, error, stack);
          case _ClipPhase.idle:
            // Nothing is playing: a stopped or finished clip has nothing
            // left to report.
            break;
        }
      },
    );
    return player;
  }

  void _fail(AudioPlayer player, Object error, StackTrace? stack) {
    _phase = _ClipPhase.idle;
    _startFailure = null;
    _quietly(player.stop());
    if (!_disposed) onFailed(error, stack);
  }

  /// Lets [stopped] run out: a player that fails to stop has nothing more
  /// to be done about it.
  static void _quietly(Future<void> stopped) =>
      unawaited(stopped.then((_) {}, onError: (Object _) {}));
}

enum _ClipPhase { idle, starting, playing }
