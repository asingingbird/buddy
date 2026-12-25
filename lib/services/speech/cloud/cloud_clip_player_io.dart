import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:path/path.dart' as p;

import '../../../core/buddy_temp_dir.dart';
import '../../../core/log.dart';
import '../read_aloud_focus.dart';
import '../tts_backend.dart';
import 'cloud_speech_adapter.dart';
import 'wav_sanitize.dart';

const String _kTempDirPrefix = 'buddy_cloud_tts_';
bool _scavenged = false;

void resetScavengeForTesting() => _scavenged = false;

Future<void> _scavengeStaleClips(String root) async {
  if (_scavenged) return;
  _scavenged = true;
  try {
    final current = Directory(root);
    await scavengeBuddyTempContents(current, cloudOnly: true);
  } catch (_) {}
}

String _extFor(String mime) => switch (mime) {
  'audio/mpeg' => 'mp3',
  'audio/aac' => 'aac',
  'audio/opus' => 'opus',
  'audio/flac' => 'flac',
  _ => 'wav',
};

Future<bool> playCloudClip({
  required AudioPlayer player,
  required CloudAudioClip clip,
  required bool Function() isCancelled,
}) async {
  Directory? privateDir;
  String? path;
  StreamSubscription<void>? doneSub;
  final doneCompleter = Completer<void>();
  // Awaited only once the clip has started; an error before that fails
  // play() as well.
  doneCompleter.future.ignore();
  var clipEnded = false;
  var started = false;
  try {
    final root = (await buddyTempDir()).path;
    await _scavengeStaleClips(root);
    privateDir = await Directory(root).createTemp(_kTempDirPrefix);
    if (Platform.isLinux || Platform.isMacOS) {
      final chmodDir = await Process.run('chmod', ['700', privateDir.path]);
      if (chmodDir.exitCode != 0) {
        throw FileSystemException(
          'Unable to secure cloud TTS temporary directory',
          privateDir.path,
        );
      }
    }
    path = p.join(privateDir.path, 'clip.${_extFor(clip.mime)}');
    final file = await File(path).create(exclusive: true);
    if (Platform.isLinux || Platform.isMacOS) {
      final chmodFile = await Process.run('chmod', ['600', file.path]);
      if (chmodFile.exitCode != 0) {
        throw FileSystemException(
          'Unable to secure cloud TTS temporary file',
          file.path,
        );
      }
    }
    // Every WAV clip passes through here, so this is the one place a
    // proxy-mangled file (see [sanitizeWavBytes]) is repaired before the
    // player can render its trailing chunks as a buzz.
    final bytes = clip.mime == 'audio/wav'
        ? sanitizeWavBytes(clip.bytes)
        : clip.bytes;
    await file.writeAsBytes(bytes, flush: true);
    if (isCancelled()) return false;
    doneSub = player.onPlayerComplete.listen(
      (_) {
        if (!doneCompleter.isCompleted) doneCompleter.complete();
      },
      // A clip that breaks off while it plays is reported here, with no
      // completion after it: without this the read waited until Stop.
      onError: (Object error, StackTrace stack) {
        if (!doneCompleter.isCompleted) {
          doneCompleter.completeError(error, stack);
        }
      },
    );
    await player.play(DeviceFileSource(path), ctx: readAloudAudioContext());
    started = true;
    if (isCancelled()) return false;
    final halt = ReadAloudHaltWatch(player);
    await Future.any<void>([
      doneCompleter.future,
      Future(() async {
        while (!clipEnded && !isCancelled()) {
          await Future<void>.delayed(ReadAloudHaltWatch.tick);
          if (clipEnded || isCancelled()) break;
          await halt.check();
        }
      }),
    ]);
    if (isCancelled()) return false;
    await player.stop();
    return true;
  } catch (e, s) {
    if (isCancelled()) {
      AppLog.log('tts', 'cloud playback interrupted (preempted)');
      return false;
    }
    if (e is TtsPlaybackHalted) {
      // Another app took the audio: the read ends as Stop ends it.
      try {
        await player.stop();
      } catch (_) {}
      rethrow;
    }
    if (started) {
      // Broke off while it played: the read ends, with the error.
      AppLog.error('tts', 'cloud playback broke off', e, s);
      try {
        await player.stop();
      } catch (_) {}
      Error.throwWithStackTrace(TtsPlaybackBrokeOff(e), s);
    }
    AppLog.error('tts', 'cloud playback failed', e, s);
    rethrow;
  } finally {
    clipEnded = true;
    await doneSub?.cancel();
    // A cancelled caller must not leave the clip AUDIBLE: every cancel exit
    // above (`return false` before/inside the wait) passes through here.
    if (isCancelled()) {
      try {
        await player.stop();
      } catch (_) {}
    }
    if (path != null) {
      try {
        await File(path).delete();
      } catch (_) {}
    }
    if (privateDir != null) {
      try {
        await privateDir.delete(recursive: true);
      } catch (_) {}
    }
  }
}
