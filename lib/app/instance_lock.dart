import 'dart:io';

import 'package:path/path.dart' as p;

/// The data folder belongs to a different running Buddy process.
class InstanceAlreadyRunningException implements Exception {
  const InstanceAlreadyRunningException();
}

/// Owns the data folder independently of Riverpod scopes and in-app reloads.
/// The kernel releases the lock if the process exits or crashes. Never unlink
/// its file while held: another process could otherwise lock a new inode.
class AppInstanceLock {
  static const fileName = 'instance.lock';

  RandomAccessFile? _handle;
  String? _path;
  Future<void>? _acquiring;

  Future<void> acquire(Directory directory) {
    final path = p.join(directory.path, fileName);
    if (_handle != null) {
      if (_path != path) {
        throw StateError('Buddy already owns a different data folder');
      }
      return Future.value();
    }
    return _acquiring ??= _acquire(path).whenComplete(() => _acquiring = null);
  }

  Future<void> _acquire(String path) async {
    final handle = await File(path).open(mode: FileMode.append);
    try {
      // Non-blocking: a second launch gets recovery UI, not a hung startup.
      await handle.lock(FileLock.exclusive);
    } on FileSystemException catch (error) {
      await handle.close();
      final code = error.osError?.errorCode;
      if (code == 11 || code == 35 || (Platform.isWindows && code == 33)) {
        throw const InstanceAlreadyRunningException();
      }
      rethrow; // Permission and filesystem failures need ordinary recovery.
    } on Object {
      await handle.close();
      rethrow;
    }
    _handle = handle;
    _path = path;
  }

  /// Only for explicit owner shutdown (and test teardown), never scope disposal.
  Future<void> close() async {
    await _acquiring;
    final handle = _handle;
    _handle = null;
    _path = null;
    await handle?.close();
  }
}
