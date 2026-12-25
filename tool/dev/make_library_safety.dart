// The safety rules of tool/dev/make_library.dart, as plain Dart (no Flutter),
// so the launcher, the writer and the tests all use the same code.
//
// The tool writes only inside the one folder it is given, and only when that
// folder is empty or missing. It refuses Buddy's real data folders, any path
// inside one and any folder that holds one, after following symbolic links.
// It never lists, reads or writes a real folder: the checks look at paths and
// ask only whether the folders on the way exist.
library;

import 'dart:io';

/// Buddy's app ID.
const realAppIds = ['io.github.asingingbird.buddy'];

/// The folders Buddy keeps its real data in on every platform, for the user
/// whose home is [home] ([env] is the environment, for `XDG_DATA_HOME` and
/// `APPDATA`). More than the two Linux folders the task names: refusing a
/// folder that cannot be one is free, and the tool may run on a Mac.
List<String> realDataFolders(String home, Map<String, String> env) {
  final sep = Platform.pathSeparator;
  String join(List<String> parts) => parts.join(sep);
  final dataHome = env['XDG_DATA_HOME'];
  final appData = env['APPDATA'];
  return [
    for (final id in realAppIds) ...[
      join([home, '.local', 'share', id]),
      if (dataHome != null && dataHome.isNotEmpty) join([dataHome, id]),
      join([home, '.var', 'app', id]),
    ],
    // macOS: the sandbox container and Application Support.
    for (final id in ['io.github.asingingbird.Buddy']) ...[
      join([home, 'Library', 'Containers', id]),
      join([home, 'Library', 'Application Support', id]),
    ],
    // Windows keeps it in a folder with no app ID in its name.
    if (appData != null && appData.isNotEmpty) join([appData, 'asingingbird']),
  ];
}

/// The folder every path is judged against: [path] made absolute and
/// normalized, with symbolic links followed as far as the path exists, and
/// the rest of it appended as written. A link to a real folder therefore
/// counts as that folder, also when the folder it points into is missing
/// below the link.
String canonicalPath(String path) {
  final absolute = Directory(path).absolute.uri.toFilePath();
  final parts = Uri.directory(absolute).pathSegments.where((s) => s.isNotEmpty);
  final sep = Platform.pathSeparator;
  var resolved = Platform.isWindows ? '' : sep;
  var missing = false;
  for (final part in parts) {
    if (part == '.') continue;
    if (part == '..') {
      resolved = Directory(resolved).parent.path;
      continue;
    }
    final next = resolved.isEmpty || resolved.endsWith(sep)
        ? '$resolved$part'
        : '$resolved$sep$part';
    if (!missing) {
      final type = FileSystemEntity.typeSync(next, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        missing = true;
      } else if (type == FileSystemEntityType.link) {
        try {
          resolved = Link(next).resolveSymbolicLinksSync();
          continue;
        } on FileSystemException {
          // A link that leads nowhere: judge it by its own name.
        }
      }
    }
    resolved = next;
  }
  return resolved;
}

bool _isWithin(String inner, String outer) {
  if (inner == outer) return true;
  final prefix = outer.endsWith(Platform.pathSeparator)
      ? outer
      : '$outer${Platform.pathSeparator}';
  return inner.startsWith(prefix);
}

/// Why [path] must not be written to, or null when it may be: it is not a real
/// data folder, not inside one, does not hold one, and is either missing or
/// an empty folder. [wanted] is what the path is for, in the message.
String? refuseDataFolder(
  String path, {
  required String home,
  Map<String, String>? env,
  String wanted = 'folder',
}) {
  if (path.trim().isEmpty) return 'No $wanted given.';
  final target = canonicalPath(path);
  for (final real in realDataFolders(home, env ?? Platform.environment)) {
    final protected = canonicalPath(real);
    if (_isWithin(target, protected)) {
      return 'Refusing $path: it is Buddy\'s real data folder $real, or '
          'inside it.';
    }
    if (_isWithin(protected, target)) {
      return 'Refusing $path: it holds Buddy\'s real data folder $real.';
    }
  }
  final type = FileSystemEntity.typeSync(target);
  if (type == FileSystemEntityType.notFound) return null;
  if (type != FileSystemEntityType.directory) {
    return 'Refusing $path: it exists and is not a folder.';
  }
  if (Directory(target).listSync(followLinks: false).isNotEmpty) {
    return 'Refusing $path: the folder is not empty. Give an empty or a '
        'missing folder.';
  }
  return null;
}

/// Why a backup file may not be written at [path], or null: it does not
/// exist, its folder does, and neither is a real data folder or inside one.
String? refuseBackupFile(
  String path, {
  required String home,
  Map<String, String>? env,
}) {
  if (path.trim().isEmpty) return 'No backup file given.';
  final target = canonicalPath(path);
  for (final real in realDataFolders(home, env ?? Platform.environment)) {
    if (_isWithin(target, canonicalPath(real))) {
      return 'Refusing $path: it is inside Buddy\'s real data folder $real.';
    }
  }
  if (FileSystemEntity.typeSync(target) != FileSystemEntityType.notFound) {
    return 'Refusing $path: it exists; the tool never overwrites a file.';
  }
  if (!Directory(File(target).parent.path).existsSync()) {
    return 'Refusing $path: its folder does not exist.';
  }
  return null;
}

/// The user's home folder, or null when the environment names none.
String? homeFolder(Map<String, String> env) {
  final home = env['HOME'] ?? env['USERPROFILE'];
  return home == null || home.isEmpty ? null : home;
}
