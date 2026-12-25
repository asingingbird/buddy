import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/log.dart';
import '../../core/storage_full.dart';
import '../../data/attachments/attachment_store.dart' show AttachmentStore;
import '../../data/db/database_file.dart' show legacyDatabaseFileName;
import 'trim_silence.dart';
import 'turn_audio_store.dart';

/// Native turn audio, persisted as WAV files under the application-support
/// directory's `call_audio/` subdirectory.
///
/// The stored ref is PORTABLE: just the clip's file name (`<turnId>.wav`),
/// never an absolute path. An iOS/Android container MOVES between launches —
/// an absolute path persisted by an older run would point nowhere and orphan
/// every replay it named. Resolution always happens against the CURRENT
/// support directory, by file name; legacy rows holding an older build's
/// absolute path resolve the same way (their file name is the clip), and a
/// ref that tries to escape `call_audio/` is confined to it.

/// Path resolution for the seam below. Kept off the top level, so the seam
/// declares only its functions.
final class _CallAudioFiles {
  /// The last component of [path], `/` or `\\` separated.
  static String baseName(String path) =>
      path.replaceAll('\\', '/').split('/').last;

  /// The file-name component of a ref: the ref itself when portable, the
  /// base name when it is a legacy absolute path. Empty or dot-only names
  /// are no clip at all — callers treat them as unresolvable.
  static String? clipNameOf(String audioRef) {
    final name = baseName(audioRef);
    if (name.isEmpty || name == '.' || name == '..' || !name.endsWith('.wav')) {
      return null;
    }
    return name;
  }

  static Future<Directory> audioDir() async =>
      Directory('${(await getApplicationSupportDirectory()).path}/call_audio');

  /// Resolves [audioRef] to the clip file inside the CURRENT `call_audio/`
  /// directory — portable refs and legacy absolute refs alike. Null when the
  /// ref names no clip (empty, dot paths, non-wav).
  static Future<File?> resolveClip(String audioRef) async {
    final name = clipNameOf(audioRef);
    if (name == null) return null;
    return File('${(await audioDir()).path}/$name');
  }

  /// The clip [audioRef] names when it is in `call_audio/`, a clip the
  /// Call-start sweep set aside put back first: a ref names it, so
  /// something uses it again. Null when there is no such clip. Both places
  /// are checked at once, so a clip in place costs one wait, as before.
  static Future<File?> placedClip(String audioRef) async {
    final file = await resolveClip(audioRef);
    if (file == null) return null;
    final name = baseName(file.path);
    final held = File('${file.parent.path}/$turnAudioHeldFolderName/$name');
    final (inPlace, isHeld) = await (file.exists(), held.exists()).wait;
    if (inPlace || (isHeld && await putBack(name))) return file;
    return null;
  }

  static Future<Directory> heldDir() async =>
      Directory('${(await audioDir()).path}/$turnAudioHeldFolderName');

  /// Moves the held clip [name] back into `call_audio/`. False when no clip
  /// of that name is held, or one is already in place. As with pictures,
  /// putting a clip back is a recovery: when it can't be done the clip
  /// counts as not held, and the caller reports it missing as before.
  static Future<bool> putBack(String name) async {
    try {
      final dir = await audioDir();
      final held = File('${dir.path}/$turnAudioHeldFolderName/$name');
      final target = File('${dir.path}/$name');
      if (!await held.exists() || await target.exists()) return false;
      try {
        await held.rename(target.path);
        return true;
      } on PathNotFoundException {
        // Another caller put it back first.
        return await target.exists();
      }
    } on Object catch (error) {
      AppLog.warn('call', 'recording not put back: ${error.runtimeType}');
      return false;
    }
  }

  /// Moves [file] into the holding folder, its modified time set to [now]
  /// first so the time it was set aside survives the move. A clip whose
  /// time can't be set stays where it is, for the next sweep, rather than
  /// being held with its old time, which a later sweep would take for the
  /// time it was set aside.
  static Future<void> hold(File file, DateTime now) async {
    try {
      await file.setLastModified(now);
    } on PathNotFoundException {
      return; // Gone already: a session delete or Delete all data.
    } on FileSystemException catch (error) {
      AppLog.warn('call', 'recording not set aside: ${error.osError?.message}');
      return;
    }
    final held = await heldDir();
    if (!await held.exists()) await held.create(recursive: true);
    final target = File('${held.path}/${baseName(file.path)}');
    // Windows refuses to rename onto an existing file. A clip's name is its
    // own (a turn's id, or a restore's new id), so a clip held under it
    // before is the same recording.
    if (await target.exists()) await target.delete();
    try {
      await file.rename(target.path);
    } on PathNotFoundException {
      // Gone between the two steps, as above.
    }
  }
}

/// The folder inside `call_audio/` where the Call-start sweep keeps the
/// recordings no call turn names, until it deletes them or a turn names
/// them again: the pictures' `attachments/.unused/` for recordings.
const turnAudioHeldFolderName = '.unused';

/// The clip file name a saved turn's audio ref points at, or null when it
/// names no clip. Backup restore uses it to check that a recording exists.
String? turnAudioClipName(String audioRef) =>
    _CallAudioFiles.clipNameOf(audioRef);

/// The clip file a saved turn's audio ref names in the current
/// `call_audio/`, put back first when the Call-start sweep set it aside;
/// null when there is no such clip. Backup export and Merge read
/// recordings through it.
Future<File?> turnAudioFile(String audioRef) async {
  try {
    return await _CallAudioFiles.placedClip(audioRef);
  } catch (e) {
    AppLog.log('call', 'audio file unavailable: $e');
    return null;
  }
}

/// Writes [turnId]'s recording and gives its portable ref, or null when the
/// turn id names no clip. A write that fails (a full disk) throws, tagged as
/// Buddy's own storage ([StorageWriteFailure]), so Call says its save failed
/// rather than lose Replay in silence (owner, 2026-11-30, CALL-58 B).
Future<String?> saveTurnAudioWav(String turnId, List<int> pcm) async {
  final name = _CallAudioFiles.clipNameOf('$turnId.wav');
  if (name == null) {
    AppLog.log('call', 'save audio refused: turn id names no clip');
    return null;
  }
  final dir = await _CallAudioFiles.audioDir();
  try {
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final file = File('${dir.path}/$name');
    final trimmed = trimSilence(Uint8List.fromList(pcm));
    await file.writeAsBytes(wavFromPcm16(trimmed));
  } on FileSystemException catch (e) {
    throw StorageWriteFailure(e);
  }
  return name; // portable: survives the container moving
}

Future<Uint8List?> readTurnAudioBytes(String audioRef) async {
  try {
    final file = await _CallAudioFiles.placedClip(audioRef);
    if (file == null) return null;
    return await file.readAsBytes();
  } catch (e) {
    AppLog.log('call', 'read audio bytes failed: $e');
    return null;
  }
}

Future<bool> playTurnAudio(AudioPlayer player, String audioRef) async {
  try {
    final file = await _CallAudioFiles.placedClip(audioRef);
    if (file == null) return false;
    await player.play(DeviceFileSource(file.path));
    return true;
  } catch (error) {
    AppLog.log('call', 'replay unavailable: $error');
    return false;
  }
}

/// Deletes the clip [audioRef] names, and its set-aside copy when the
/// Call-start sweep held it: its turn is gone.
Future<void> deleteTurnAudio(String audioRef) async {
  try {
    final file = await _CallAudioFiles.resolveClip(audioRef);
    if (file == null) return;
    if (await file.exists()) await file.delete();
    final held = File(
      '${(await _CallAudioFiles.heldDir()).path}/'
      '${_CallAudioFiles.clipNameOf(audioRef)}',
    );
    if (await held.exists()) await held.delete();
  } catch (_) {}
}

/// The Call-start sweep of `call_audio/`, the native half of
/// `CallRepo.sweepOrphanedAudio`: [keepRefs] are the clips the open
/// database's call turns name. Recordings get the pictures' rules (owner,
/// 2026-11-25, DATA-56 A), so none is deleted at once:
///
/// - A held clip [keepRefs] names is put back: its turn is here again, as
///   when a database missing or replaced for a while is put back.
/// - A clip no ref names is set aside in [turnAudioHeldFolderName], marked
///   with [now], and deleted once held for [AttachmentStore.holdFor]. It is
///   the backstop for clips a crash, or a stop that raced their save, left.
/// - Nothing is set aside unless [setAside] (false when the open database
///   was created on this open) and some turn names a clip: both look like
///   the wrong database, not unused recordings. Held clips still go after
///   their 30 days then, but none while a [legacyDatabaseFileName] is in
///   the data folder: until it is renamed, its recordings look unused.
///
/// Keep refs may be portable names or legacy absolute paths; both protect a
/// clip by its file name. Bounded strictly to the app's own `call_audio`
/// directory. Each step is best-effort.
Future<void> sweepTurnAudioExcept(
  Set<String> keepRefs, {
  bool setAside = true,
  DateTime? now,
}) async {
  try {
    final keepNames = {
      for (final ref in keepRefs) ?_CallAudioFiles.clipNameOf(ref),
    };
    final dir = await _CallAudioFiles.audioDir();
    if (!dir.existsSync()) return;
    final at = now ?? DateTime.now();
    final heldDir = await _CallAudioFiles.heldDir();
    final held = <(File, DateTime)>[];
    if (heldDir.existsSync()) {
      await for (final entry in heldDir.list()) {
        if (entry is! File) continue;
        try {
          held.add((entry, await entry.lastModified()));
        } on FileSystemException {
          // Put back or deleted since the listing.
        }
      }
    }
    for (final (file, _) in held) {
      final name = _CallAudioFiles.baseName(file.path);
      if (keepNames.contains(name)) await _CallAudioFiles.putBack(name);
    }
    final support = await getApplicationSupportDirectory();
    if (await File('${support.path}/$legacyDatabaseFileName').exists()) {
      if (held.isNotEmpty) {
        AppLog.log(
          'call',
          'sweep deleted no set-aside recording: $legacyDatabaseFileName',
        );
      }
    } else {
      for (final (file, heldAt) in held) {
        if (keepNames.contains(_CallAudioFiles.baseName(file.path)) ||
            at.difference(heldAt) < AttachmentStore.holdFor) {
          continue;
        }
        try {
          if (await file.exists()) await file.delete();
        } catch (_) {}
      }
    }
    if (!setAside || keepNames.isEmpty) {
      AppLog.log(
        'call',
        'sweep set no recording aside: '
            '${setAside ? 'no turn has a recording' : 'new database'}',
      );
      return;
    }
    await for (final entry in dir.list()) {
      if (entry is! File) continue;
      if (keepNames.contains(_CallAudioFiles.clipNameOf(entry.path))) continue;
      try {
        await _CallAudioFiles.hold(entry, at);
      } catch (error) {
        AppLog.log('call', 'recording not set aside: $error');
      }
    }
  } catch (_) {}
}
