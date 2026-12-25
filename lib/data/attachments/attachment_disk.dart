import 'dart:typed_data';

import 'attachment_disk_io.dart' as impl;

/// A file the launch sweep set aside ([AttachmentDisk.hold]): its path in
/// the holding folder and when it was set aside.
typedef HeldAttachment = ({String path, DateTime heldAt});

/// Where [AttachmentStore] persists bytes it can't fit inline in the DB row:
/// real files under the app data directory.
abstract class AttachmentDisk {
  /// The folder inside the attachments folder where the launch sweep keeps
  /// files nothing uses, until it deletes them or something uses them again.
  /// [listFiles] never lists it.
  static const heldFolder = impl.heldFolderName;

  /// Writes [bytes] to a new file named `<id><ext>` under the attachments
  /// directory and returns its bare filename (see `attachment_store.dart` for
  /// why a bare filename, not an absolute path).
  static Future<String> write(String id, String ext, Uint8List bytes) =>
      impl.writeAttachmentFile(id, ext, bytes);

  static Future<void> commit(String staged, String filename) =>
      impl.commitAttachmentFile(staged, filename);

  /// The files in the attachments folder itself, the held ones not
  /// included.
  static Future<List<String>> listFiles() => impl.listAttachmentFiles();

  /// Whether the data folder, the one that holds the attachments folder,
  /// has a file named [name].
  static Future<bool> dataFolderHas(String name) =>
      impl.dataFolderHasFile(name);

  /// Reads the bytes stored under [resolvedPath] (as returned by [resolve]),
  /// or null if the file doesn't exist.
  static Future<Uint8List?> read(String resolvedPath) =>
      impl.readAttachmentFile(resolvedPath);

  static Future<bool> exists(String resolvedPath) =>
      impl.attachmentFileExists(resolvedPath);

  /// Deletes the file at [resolvedPath] if it exists.
  static Future<void> delete(String resolvedPath) =>
      impl.deleteAttachmentFile(resolvedPath);

  /// Moves the file at [resolvedPath] into [heldFolder], marked as set aside
  /// at [now]. A file already gone is left so.
  static Future<void> hold(String resolvedPath, DateTime now) =>
      impl.holdAttachmentFile(resolvedPath, now);

  /// The files in [heldFolder].
  static Future<List<HeldAttachment>> listHeld() =>
      impl.listHeldAttachmentFiles();

  /// Moves the held file [name] back into the attachments folder. False when
  /// no file of that name is held, or one is already back in place.
  static Future<bool> unhold(String name) => impl.unholdAttachmentFile(name);

  /// Resolves a stored `path` column value (a bare filename for new rows, or
  /// an absolute path from an older/restored row) to a path [read]/[delete]
  /// can use directly.
  static Future<String> resolve(String path) =>
      impl.resolveAttachmentPath(path);
}
