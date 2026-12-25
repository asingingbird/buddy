import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

/// Runs [executable] with [arguments] and no shell, as [Process.run] does.
typedef ProcessRunner =
    Future<ProcessResult> Function(String executable, List<String> arguments);

/// Seam for tests: when set, runs the file manager's commands in place of
/// [Process.run], so a test sees each command and launches nothing. Null
/// restores the real one.
@visibleForTesting
ProcessRunner? revealProcessRunner;

/// Seam for tests: when set, opens a folder in place of `launchUrl`; returns
/// whether something opened it.
@visibleForTesting
Future<bool> Function(Uri folder)? revealFolderLauncher;

/// How [revealInFileManager] ended.
enum RevealResult {
  /// A file manager was asked to show the file.
  shown,

  /// No file is at the path.
  missing,

  /// No file manager could be started on it, or this platform has none.
  failed,
}

/// Whether this platform has a file manager that can show one of Buddy's
/// files: the desktops. On Android and iOS Buddy's files are its own, out of
/// the Files app's reach.
bool get canRevealInFileManager => switch (defaultTargetPlatform) {
  TargetPlatform.linux ||
  TargetPlatform.macOS ||
  TargetPlatform.windows => true,
  _ => false,
};

/// Explorer splits its command line at these even inside one argument.
final _explorerDelimiters = RegExp('[,;=]');

/// Shows the file at [path] in the system file manager, selected where the
/// platform can select it:
///
/// - Linux: the desktop's file manager through freedesktop's FileManager1
///   `ShowItems`, else its folder through `xdg-open`.
/// - macOS: Finder, `open -R`.
/// - Windows: Explorer, `explorer.exe /select,`; a path Explorer would split
///   opens its folder instead.
///
/// Each command gets the path as an argument of its own, never through a
/// shell. Never throws: a file manager that can't be started is
/// [RevealResult.failed].
Future<RevealResult> revealInFileManager(String path) async {
  if (!canRevealInFileManager) return RevealResult.failed;
  if (!File(path).existsSync()) return RevealResult.missing;
  final folder = p.dirname(path);
  final shown = switch (defaultTargetPlatform) {
    TargetPlatform.linux =>
      await _run('dbus-send', [
            '--session',
            // Waits for the answer, so a desktop without the service fails
            // here and falls back, rather than exiting 0 unanswered.
            '--print-reply',
            '--dest=org.freedesktop.FileManager1',
            '--type=method_call',
            '/org/freedesktop/FileManager1',
            'org.freedesktop.FileManager1.ShowItems',
            // dbus-send splits an array's items at commas.
            'array:string:${Uri.file(path).toString().replaceAll(',', '%2C')}',
            // The startup notification id: none.
            'string:',
          ]) ||
          await _run('xdg-open', [folder]),
    TargetPlatform.macOS => await _run('open', ['-R', path]),
    // Explorer exits 1 even when it showed the file, so any exit counts.
    TargetPlatform.windows =>
      _explorerDelimiters.hasMatch(path)
          ? await _openFolder(folder)
          : await _run('explorer.exe', ['/select,', path], anyExit: true),
    _ => false,
  };
  return shown ? RevealResult.shown : RevealResult.failed;
}

/// Whether [executable] ran and, unless [anyExit], exited 0.
Future<bool> _run(
  String executable,
  List<String> arguments, {
  bool anyExit = false,
}) async {
  final ProcessRunner run = revealProcessRunner ?? Process.run;
  try {
    final result = await run(executable, arguments);
    return anyExit || result.exitCode == 0;
  } on IOException {
    // Not installed, or not allowed to start (a sandbox).
    return false;
  }
}

/// Opens [folder] in the system file manager; whether something opened it.
/// The fallback when [revealInFileManager] can't show a file. Never throws.
Future<bool> openFolderInFileManager(String folder) => _openFolder(folder);

Future<bool> _openFolder(String folder) async {
  final uri = Uri.directory(folder);
  try {
    final open = revealFolderLauncher;
    if (open != null) return await open(uri);
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    // A platform without a handler throws on some versions and returns false
    // on others; both mean nothing opened it.
    return false;
  }
}
