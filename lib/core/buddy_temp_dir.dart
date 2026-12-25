import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'buddy_path_provider_linux.dart';

const _lockName = '.buddy-lock';

const _staleClipAge = Duration(hours: 1);
final _errno = _libc
    .lookupFunction<Pointer<Int32> Function(), Pointer<Int32> Function()>(
      Platform.isMacOS || Platform.isIOS
          ? '__error'
          : Platform.isAndroid
          ? '__errno'
          : '__errno_location',
    );
final _libc = DynamicLibrary.process();

final _mkdtemp = _libc
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Utf8>),
      Pointer<Utf8> Function(Pointer<Utf8>)
    >('mkdtemp');
// POSIX mkdtemp uses six alphanumerics; Dart's Windows createTemp uses
// an unpadded hexadecimal uint32 (one through eight digits).
final _ownedRootName = RegExp(
  r'^buddy-temp-(?:[A-Za-z0-9]{6}|[A-Fa-f0-9]{1,8})$',
);
typedef _OwnedTempRoot = ({Directory directory, RandomAccessFile lock});
Future<_OwnedTempRoot>? _ownedTempDirectory;
// POSIX record locks do not conflict within one process. Never open another
// descriptor for one of our own roots: closing it would release our lock.
final _processTempRoots = <String>{};

Future<Directory> buddyTempDir() {
  final owned = _ownedTempDirectory;
  late final Future<_OwnedTempRoot> pending;
  pending =
      (() async {
        if (owned != null) {
          final root = await owned;
          final directory = root.directory;
          if (await FileSystemEntity.type(directory.path, followLinks: false) ==
                  FileSystemEntityType.directory &&
              await FileSystemEntity.type(
                    '${directory.path}/$_lockName',
                    followLinks: false,
                  ) ==
                  FileSystemEntityType.file) {
            return root;
          }
          await root.lock.close();
          _processTempRoots.remove(directory.path);
        }
        final root = await _createOwnedTempDirectory();
        // Local-only reading also reaches cleanup, not just cloud playback.
        // Cleanup must never prevent using this root.
        try {
          await scavengeInactiveBuddyTempRoots(
            root.directory,
            (root) => scavengeBuddyTempContents(root),
          );
        } on FileSystemException {
          // Cache cleanup is best effort (e.g. Windows decoder still holds a file).
        }
        return root;
      })().catchError((Object error, StackTrace stack) {
        if (identical(_ownedTempDirectory, pending)) _ownedTempDirectory = null;
        Error.throwWithStackTrace(error, stack);
      });
  _ownedTempDirectory = pending;
  return pending.then((root) => root.directory);
}

// On Linux, even a Flatpak's temp root is outside our canonical namespace.
// Only the owned roots under io.github.asingingbird.buddy are eligible for cleanup.
bool buddyTempIsPrivate(Directory root) =>
    Platform.isAndroid ||
    Platform.isIOS ||
    Platform.isMacOS &&
        (Platform.environment.containsKey('APP_SANDBOX_CONTAINER_ID') ||
            root.path.contains('/Library/Containers/'));

/// This run's private temp root, or null when this run made none: a clean-up
/// at quit must not make one.
Future<Directory?> buddyTempDirIfMade() async {
  final owned = _ownedTempDirectory;
  if (owned == null) return null;
  try {
    return (await owned).directory;
  } on Object {
    return null;
  }
}

Future<void> deleteBuddyTempDir() async {
  final pending = _ownedTempDirectory;
  _ownedTempDirectory = null;
  if (pending == null) return;
  final root = await pending;
  final directory = root.directory;
  await root.lock.close();
  if (await directory.exists()) await directory.delete(recursive: true);
  _processTempRoots.remove(directory.path);
}

bool isBuddyTempLockPath(String path) => p.windows.basename(path) == _lockName;

/// Startup cleanup must not create a cache root or make the database depend on
/// cache writability. A missing, unavailable or busy cache is harmless.
Future<void> scavengeBuddyTempCache() async {
  try {
    installBuddyLinuxPathProvider();
    final cache = await getApplicationCacheDirectory();
    if (!await cache.exists()) return;
    final owned = _ownedTempDirectory;
    final current = owned == null
        ? Directory('${cache.path}/.buddy-temp-unallocated')
        : (await owned).directory;
    await scavengeInactiveBuddyTempRoots(
      current,
      (root) => scavengeBuddyTempContents(root),
    );
  } catch (_) {
    // An optional cache sweep must never prevent startup/history access.
  }
}

/// Removes aged contents of inactive private roots without following links.
/// In the current root only cloud clip folders are eligible; other contents
/// can still be owned by local playback, SQLite or share recipients.
Future<void> scavengeBuddyTempContents(
  Directory root, {
  bool cloudOnly = false,
}) async {
  final cutoff = DateTime.now().subtract(_staleClipAge);
  await for (final entry in root.list(followLinks: false)) {
    final name = entry.uri.pathSegments.where((part) => part.isNotEmpty).last;
    if (name == _lockName || entry is Link) continue;
    if (cloudOnly &&
        (entry is! Directory || !name.startsWith('buddy_cloud_tts_'))) {
      continue;
    }
    try {
      if (entry is File) {
        if ((await entry.stat()).modified.isBefore(cutoff)) {
          await entry.delete();
        }
        continue;
      }
      if (entry is! Directory) continue;
      DateTime? latestFile;
      var hasLink = false;
      await for (final child in entry.list(
        recursive: true,
        followLinks: false,
      )) {
        if (child is Link) {
          hasLink = true;
          break;
        }
        if (child is! File) continue;
        final modified = (await child.stat()).modified;
        if (latestFile == null || modified.isAfter(latestFile)) {
          latestFile = modified;
        }
      }
      final modified = latestFile ?? (await entry.stat()).modified;
      if (hasLink || !modified.isBefore(cutoff)) continue;
      await entry.delete(recursive: true);
    } on FileSystemException {
      // A locked/unreadable clip remains eligible on a subsequent launch.
    }
  }
}

/// Scans previous private roots only while no live Buddy process owns them.
/// Old releases had no lock file; their stale clips are still eligible.
Future<void> scavengeInactiveBuddyTempRoots(
  Directory current,
  Future<void> Function(Directory root) scavenge,
) async {
  await for (final entry in current.parent.list(followLinks: false)) {
    if (entry is! Directory ||
        entry.path == current.path ||
        _processTempRoots.contains(entry.path)) {
      continue;
    }
    final name = entry.uri.pathSegments.where((part) => part.isNotEmpty).last;
    if (!_ownedRootName.hasMatch(name)) continue;
    final file = File('${entry.path}/$_lockName');
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.file) {
      continue;
    }
    RandomAccessFile? lock;
    try {
      if (_processTempRoots.contains(entry.path)) continue;
      lock = await file.open(mode: FileMode.append);
      // Nonblocking: an active instance's private root must survive cleanup.
      await lock.lock(FileLock.exclusive);
      await scavenge(entry);
      final children = await entry.list(followLinks: false).toList();
      if (children.length == 1 && isBuddyTempLockPath(children.single.path)) {
        // Windows cannot remove the lock while its handle is open. Only prune
        // empty roots, never recursively remove unrelated or newly added files.
        await lock.close();
        lock = null;
        await file.delete();
        await entry.delete();
      }
    } on FileSystemException {
      // Busy or unreadable roots are not ours to clean up now.
    } finally {
      await lock?.close();
    }
  }
}

Future<_OwnedTempRoot> _createOwnedTempDirectory() async {
  installBuddyLinuxPathProvider();
  // Dart's createTemp uses mkdir permissions subject to umask, not mkdtemp's
  // 0700. Use libc on POSIX so the owned directory is private at creation.
  final root = await getApplicationCacheDirectory();
  await root.create(recursive: true);
  if (Platform.isWindows) {
    return _lockOwnedTempDirectory(await root.createTemp('buddy-temp-'));
  }
  final template = '${root.path}/buddy-temp-XXXXXX'.toNativeUtf8();
  try {
    // Resolve the accessor before mkdtemp so lazy symbol lookup cannot clobber
    // the failing call's errno.
    final errorNumber = _errno();
    final created = _mkdtemp(template);
    if (created == nullptr) {
      throw FileSystemException(
        'mkdtemp failed',
        root.path,
        OSError('mkdtemp', errorNumber.value),
      );
    }
    return await _lockOwnedTempDirectory(Directory(created.toDartString()));
  } finally {
    malloc.free(template);
  }
}

Future<_OwnedTempRoot> _lockOwnedTempDirectory(Directory directory) async {
  _processTempRoots.add(directory.path);
  RandomAccessFile? lock;
  try {
    lock = await File(
      '${directory.path}/$_lockName',
    ).open(mode: FileMode.write);
    await lock.lock(FileLock.exclusive);
    return (directory: directory, lock: lock);
  } catch (_) {
    _processTempRoots.remove(directory.path);
    await lock?.close();
    rethrow;
  }
}
