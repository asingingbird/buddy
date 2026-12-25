import 'dart:io';

import 'package:drift/drift.dart' show CouldNotRollBackException;
import 'package:drift/isolate.dart' show DriftRemoteException;
import 'package:sqlite3/common.dart' show SqliteException;

/// SQLite's primary result code for a write that found the database or the
/// disk full: "database or disk is full".
const _sqliteFull = 13;

/// Whether the file-system failure [error] is its volume being full: no
/// space left (ENOSPC), or the user's quota used up (EDQUOT) where the
/// system has one, or Windows' disk-full codes. OS codes have platform
/// meanings, so [operatingSystem] (this one's by default) reads them.
bool isFileSystemFull(FileSystemException error, {String? operatingSystem}) {
  final code = error.osError?.errorCode;
  final os = operatingSystem ?? Platform.operatingSystem;
  if (os == 'windows') return code == 112 || code == 39;
  return code == 28 ||
      ((os == 'linux' || os == 'android') && code == 122) ||
      ((os == 'macos' || os == 'ios') && code == 69);
}

/// A write into Buddy's own storage that failed, tagged as such: a bare
/// [FileSystemException] may be a file of the user's that couldn't be read,
/// which keeps the general message (REG-291 line 17), so only a write Buddy
/// tags is told as its storage being full. A Call turn's recording is one
/// (owner, 2026-11-30, CALL-58 B).
class StorageWriteFailure implements Exception {
  StorageWriteFailure(this.cause, {String? operatingSystem})
    : operatingSystem = operatingSystem ?? Platform.operatingSystem;

  final FileSystemException cause;
  final String operatingSystem;

  /// Whether the write found its volume full.
  bool get full => isFileSystemFull(cause, operatingSystem: operatingSystem);

  @override
  String toString() => cause.toString();
}

/// Whether [error] is a save that failed because the storage is full:
/// SQLite's "database or disk is full", thrown here or in the database's
/// own isolate (drift passes it on as a [DriftRemoteException]) or behind
/// the rollback that then fails (SQLite ends the transaction itself), or a
/// [StorageWriteFailure] that found its volume full. Every such save reads
/// "Not enough storage space. Free some space and try again." (owner,
/// 2026-11-30, CALL-58 B).
bool isStorageFull(Object? error) {
  var cause = error;
  for (var depth = 0; depth < 8; depth++) {
    switch (cause) {
      case DriftRemoteException(:final remoteCause):
        cause = remoteCause;
      case CouldNotRollBackException(cause: final original):
        cause = original;
      case SqliteException(:final resultCode):
        return resultCode == _sqliteFull;
      case StorageWriteFailure(:final full):
        return full;
      default:
        return false;
    }
  }
  return false;
}
