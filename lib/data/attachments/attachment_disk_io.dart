import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/log.dart';

Future<Directory> _dir() async {
  final base = await getApplicationSupportDirectory();
  final dir = Directory(p.join(base.path, 'attachments'));
  if (!await dir.exists()) await dir.create(recursive: true);
  return dir;
}

Future<String> writeAttachmentFile(
  String id,
  String ext,
  Uint8List bytes,
) async {
  final file = File(p.join((await _dir()).path, '$id$ext'));
  await file.writeAsBytes(bytes, flush: true);
  // Stored as a BARE FILENAME, resolved against the attachments dir on read —
  // see attachment_store.dart for why an absolute path doesn't survive.
  return p.basename(file.path);
}

Future<Uint8List?> readAttachmentFile(String resolvedPath) async {
  final file = File(resolvedPath);
  return await file.exists() ? await file.readAsBytes() : null;
}

Future<void> commitAttachmentFile(String staged, String filename) async {
  final dir = await _dir();
  await File(p.join(dir.path, staged)).rename(p.join(dir.path, filename));
}

Future<bool> dataFolderHasFile(String name) async {
  final base = await getApplicationSupportDirectory();
  return File(p.join(base.path, name)).exists();
}

Future<List<String>> listAttachmentFiles() async => [
  await for (final entity in (await _dir()).list())
    if (entity is File) entity.path,
];

Future<void> deleteAttachmentFile(String resolvedPath) async {
  final file = File(resolvedPath);
  if (await file.exists()) await _deleteUnlessGone(file);
}

/// A reference release and the orphan sweep (or Delete all data) can remove
/// the same file at once, so it may be gone between the check or listing and
/// the delete: gone is what was asked for (UNC-161). Other failures throw.
Future<void> _deleteUnlessGone(File file) async {
  try {
    await file.delete();
  } on PathNotFoundException {
    // Already deleted by the other removal.
  }
}

Future<String> resolveAttachmentPath(String path) async {
  if (!p.isAbsolute(path)) return p.join((await _dir()).path, path);
  if (await File(path).exists()) return path;
  // The recovery attempt must not become a NEW failure mode: if the app
  // directory can't be resolved, fall back to the stored path so the caller
  // reports "missing" as before rather than throwing.
  try {
    return p.join((await _dir()).path, p.basename(path));
  } catch (_) {
    return path;
  }
}

/// The folder inside the attachments folder that holds the files the launch
/// sweep set aside.
const heldFolderName = '.unused';

Future<bool> attachmentFileExists(String resolvedPath) =>
    File(resolvedPath).exists();

Future<Directory> _heldDir() async =>
    Directory(p.join((await _dir()).path, heldFolderName));

/// Moves [resolvedPath] into the holding folder. Its modified time is set to
/// [now] first, so the time it was set aside survives the move. A file whose
/// time cannot be set stays where it is, for the next sweep, rather than
/// being held with its old time, which a later sweep would take for the time
/// it was set aside.
Future<void> holdAttachmentFile(String resolvedPath, DateTime now) async {
  final file = File(resolvedPath);
  try {
    await file.setLastModified(now);
  } on PathNotFoundException {
    return; // Gone already: a release or Delete all data removed it.
  } on FileSystemException catch (error) {
    AppLog.warn('attachments', 'not set aside: ${error.osError?.message}');
    return;
  }
  final held = await _heldDir();
  if (!await held.exists()) await held.create(recursive: true);
  final target = p.join(held.path, p.basename(resolvedPath));
  // Windows refuses to rename onto an existing file. A name is an id, so a
  // file held under it before is the same picture.
  final previous = File(target);
  if (await previous.exists()) await _deleteUnlessGone(previous);
  try {
    await _move(file, target);
  } on PathNotFoundException {
    // Gone between the two steps, as above.
  }
}

/// [file] renamed to [target], or copied and deleted when it is on another
/// volume (a row from an older install that names a path outside the
/// attachments folder).
Future<void> _move(File file, String target) async {
  try {
    await file.rename(target);
  } on PathNotFoundException {
    rethrow;
  } on FileSystemException {
    await file.copy(target);
    await _deleteUnlessGone(file);
  }
}

Future<List<({String path, DateTime heldAt})>> listHeldAttachmentFiles() async {
  final held = await _heldDir();
  if (!await held.exists()) return const [];
  final files = <({String path, DateTime heldAt})>[];
  await for (final entity in held.list()) {
    if (entity is! File) continue;
    try {
      files.add((path: entity.path, heldAt: await entity.lastModified()));
    } on PathNotFoundException {
      // Put back or deleted since the listing.
    }
  }
  return files;
}

/// As [resolveAttachmentPath], putting a file back is a recovery: when it
/// cannot be done (no app folder, a refused move) the file counts as not
/// held, and the caller reports it missing as before rather than failing.
Future<bool> unholdAttachmentFile(String name) async {
  if (name.isEmpty || name != p.basename(name)) return false;
  try {
    final dir = await _dir();
    final held = File(p.join(dir.path, heldFolderName, name));
    final target = p.join(dir.path, name);
    if (!await held.exists() || await File(target).exists()) return false;
    try {
      await held.rename(target);
      return true;
    } on PathNotFoundException {
      // Another caller put it back first.
      return await File(target).exists();
    }
  } on Object catch (error) {
    AppLog.warn('attachments', 'not put back: ${error.runtimeType}');
    return false;
  }
}
