import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException, PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;
import '../../l10n/app_localizations.dart';
import '../config/backup_v3_frames.dart' show backupV3Magic;
import '../notification/report.dart';
import '../settings/app_localizations_provider.dart';

final incomingStartupPaths = <String>[];
// Draining a native inbox transfers ownership to the process, not the provider
// scope: a successful backup import restarts that scope before the next file.
final Queue<String> _incomingQueued = Queue();
Future<void> Function()? _showPendingIncoming;
// The inbox copies Android's runner handed over that an importer took
// ([IncomingFileController.take]) and the user hasn't answered yet: the
// runner owes each until then ([answerIncomingFile]). Kept with the process,
// as the queue is: a restore's restart replaces the provider scope while
// its Restore page still shows.
final Set<String> _withImporter = {};

/// What Buddy opens a file as: a backup, or an agent, skill or MCP server.
/// A Buddy share file (`.bs`; owner, 2026-11-21) opens as an agent or
/// skill, whose import hands one holding a server to the servers' import;
/// Buddy's earlier names for these files are not read (it was never
/// released).
enum IncomingFileKind { backup, agentOrSkill }

/// A file offered to an importer: its [path] and what Buddy opens it as.
typedef IncomingFile = ({String path, IncomingFileKind kind});

/// What Buddy opens the file at [source] as, by its extension. A computer also
/// opens a file without one of these as a backup by its first bytes.
IncomingFileKind? incomingFileKind(String source) =>
    switch (path.extension(source).toLowerCase()) {
      '.bbk' => IncomingFileKind.backup,
      '.bs' ||
      '.json' ||
      '.md' ||
      '.markdown' ||
      '.txt' => IncomingFileKind.agentOrSkill,
      _ => null,
    };

/// "BDY", the start of every Buddy backup container. Any version counts, as on
/// Android and in the Linux MIME rule: Restore explains that versions before
/// BDY3 are no longer supported.
final _backupHeader = backupV3Magic.sublist(0, 3);

/// Whether the regular [file] starts like a Buddy backup. One Buddy can't read
/// doesn't.
Future<bool> _startsLikeBackup(File file) async {
  try {
    final opened = await file.open();
    try {
      return listEquals(await opened.read(_backupHeader.length), _backupHeader);
    } finally {
      await opened.close();
    }
  } on FileSystemException {
    return false;
  }
}

/// The warning for a file Buddy refuses, named by the extension of its [name]
/// in lowercase with its dot (`.pdf`). The sender chooses the name, so only
/// an extension of 1-10 letters or digits goes into the sentence; any other
/// (a long run, a right-to-left override, punctuation) gets the sentence of a
/// name without one, as do `README`, `.bashrc`, `notes.` and `report v1.5
/// final`.
String _refusal(AppLocalizations l10n, String? name) {
  final extension = path.extension(name ?? '').toLowerCase();
  return _namedExtension.hasMatch(extension)
      ? l10n.incomingFileRefused(extension)
      : l10n.incomingFileRefusedNoExtension;
}

final _namedExtension = RegExp(r'^\.[a-z0-9]{1,10}$');

/// Bridges the native `incoming_file` MethodChannel (iOS SceneDelegate /
/// Android MainActivity) into Dart. When another app opens a file "in Buddy"
/// (Files, iCloud Drive, share sheet, AirDrop), the native side copies it to a
/// local path. Dart pulls queued cold-start paths, while warm opens use
/// `openFile`. A file the native side refuses arrives as `fileRefused` with
/// its name, and one it can't read as `fileOpenFailed`. Desktop files stay in
/// place and remain owned by the user.
class IncomingFileController extends Notifier<IncomingFile?> {
  static const _channel = MethodChannel('incoming_file');
  bool _advancing = false;
  bool _pulling = false;
  bool _pullAgain = false;
  bool _taken = false;

  bool get _desktopInbox =>
      defaultTargetPlatform == TargetPlatform.linux ||
      defaultTargetPlatform == TargetPlatform.windows;

  /// Android and iOS, whose runners copy every handed-over file into an inbox.
  bool get _phone =>
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;

  @override
  IncomingFile? build() {
    final showNext = _showNext;
    _showPendingIncoming = showNext;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'openFile' && call.arguments is String) {
        await _accept(call.arguments as String);
      }
      if (call.method == 'pendingFilesAvailable') await _pullPending();
      if (call.method == 'fileRefused') {
        _warn((l10n) => _refusal(l10n, call.arguments as String?));
      }
      if (call.method == 'fileOpenFailed') {
        _warn((l10n) => l10n.incomingFileOpenFailed);
      }
      return null;
    });
    ref.onDispose(() {
      if (identical(_showPendingIncoming, showNext)) {
        _showPendingIncoming = null;
        _channel.setMethodCallHandler(null);
      }
    });
    // Phones hand files over only through the native inbox. Launch arguments
    // there come from whichever app started Buddy (Android's
    // `dart_entrypoint_args` extra), never from the user, so they are dropped
    // rather than opened and deleted as inbox copies.
    final startup = _phone ? const <String>[] : incomingStartupPaths.toList();
    incomingStartupPaths.clear();
    unawaited(
      Future.microtask(() async {
        _incomingQueued.addAll(startup);
        await _showPendingIncoming?.call();
        await _pullPending();
      }),
    );
    return null;
  }

  Future<void> _pullPending() async {
    if (_pulling) {
      _pullAgain = true;
      return;
    }
    _pulling = true;
    try {
      do {
        _pullAgain = false;
        final sources = _desktopInbox
            ? await _channel.invokeListMethod<String>('getPendingFiles') ??
                  const <String>[]
            : [
                if (await _channel.invokeMethod<String>('getPendingFile')
                    case final String source)
                  source,
              ];
        _incomingQueued.addAll(sources);
        await _showPendingIncoming?.call();
      } while (_pullAgain && ref.mounted);
    } on MissingPluginException {
      // A runner without an inbox can still receive command-line paths.
    } finally {
      _pulling = false;
    }
  }

  Future<void> _accept(String source) async {
    _incomingQueued.add(source);
    await _showPendingIncoming?.call();
  }

  /// A file Buddy refuses, or one the native side couldn't read, gets an
  /// unsaved warning, as Agents → Import gives a file it can't use.
  void _warn(String Function(AppLocalizations l10n) message) {
    if (!ref.mounted) return;
    Report.info(
      'incoming',
      message(ref.read(appLocalizationsProvider)),
      ref: ref,
      warning: true,
    );
  }

  /// A computer's file stays where it is, so it is checked here: one named as
  /// a Buddy file must be a regular file, and any other opens as a backup when
  /// its first bytes are a backup header, as Android's runner does. Null
  /// refuses it.
  static Future<IncomingFile?> _desktopFile(
    String source,
    IncomingFileKind? kind,
  ) async {
    final file = File(source).absolute;
    final regular =
        await FileSystemEntity.type(file.path, followLinks: false) ==
        FileSystemEntityType.file;
    if (kind == null) {
      return regular && await _startsLikeBackup(file)
          ? (path: file.path, kind: IncomingFileKind.backup)
          : null;
    }
    if (!regular) {
      throw FileSystemException(
        'Incoming file is not a regular file',
        file.path,
      );
    }
    return (path: file.path, kind: kind);
  }

  Future<void> _showNext() async {
    if (_advancing || !ref.mounted || state != null) return;
    _advancing = true;
    try {
      while (_incomingQueued.isNotEmpty && ref.mounted && state == null) {
        final source = _incomingQueued.first;
        final kind = incomingFileKind(source);
        // A phone path is the runner's own inbox copy, already checked there
        // and named by its kind.
        if (_phone && kind != null) {
          _taken = false;
          state = (path: source, kind: kind);
          return;
        }
        final IncomingFile? file;
        try {
          file = _phone ? null : await _desktopFile(source, kind);
        } on Object catch (error, stack) {
          if (ref.mounted) {
            _tellRunnerTaken(_incomingQueued.removeFirst());
            final l10n = ref.read(appLocalizationsProvider);
            Report.error(
              ref,
              'incoming',
              l10n.incomingFileOpenFailed,
              error: error,
              stack: stack,
            );
          }
          continue;
        }
        // A replacement provider scope offers it again.
        if (!ref.mounted) return;
        if (file == null) {
          _tellRunnerTaken(_incomingQueued.removeFirst());
          _warn((l10n) => _refusal(l10n, source));
          continue;
        }
        _taken = false;
        state = file;
      }
    } finally {
      _advancing = false;
    }
  }

  /// Transfers this queue head to an importer only after its operation gate.
  /// Until then a replacement provider scope must be able to offer it again.
  /// Android's runner still owes it until the user answers the importer's
  /// Import confirmation or Restore page ([answerIncomingFile]), so a file
  /// whose confirmation is open when Android ends Buddy is shown again
  /// (owner, 2026-11-29, SHARE-KILLED B).
  void take() {
    if (!ref.mounted || state == null || _taken) return;
    final source = _incomingQueued.removeFirst();
    if (defaultTargetPlatform == TargetPlatform.android) {
      _withImporter.add(source);
    }
    _taken = true;
  }

  /// Clears the pending file once its import UI has ended (imported,
  /// cancelled or closed), which answers it ([answerIncomingFile]).
  void consume() {
    if (!ref.mounted) return;
    final shown = state;
    take();
    if (shown != null) answerIncomingFile(shown.path);
    state = null;
    unawaited(_showNext());
    unawaited(_pullPending());
  }
}

/// The user has answered the file an importer took from the inbox copy at
/// [source]: its Import confirmation or Restore page ended, imported,
/// cancelled or closed. Only then is Android's runner told it has the file
/// (owner, 2026-11-29, SHARE-KILLED B): until then it owes the file, and an
/// activity Android re-creates after ending Buddy in the background hands it
/// over again, so the same confirmation shows again; an answered file is
/// never handed over again (REG-237 line 6). Any other path (a picked copy,
/// a computer's file, one already answered) is left alone.
void answerIncomingFile(String source) {
  if (_withImporter.remove(source)) _tellRunnerTaken(source);
}

/// Tells Android's runner Dart no longer needs [source], answered or dropped
/// unshown: until then it owes it, and an activity Android re-creates hands
/// it over again, since Dart's queue goes with the engine (PLAT-25 line 1).
void _tellRunnerTaken(String source) {
  if (defaultTargetPlatform != TargetPlatform.android) return;
  unawaited(
    IncomingFileController._channel
        .invokeMethod<void>('fileTaken', source)
        .catchError(
          (Object _) {},
          test: (e) => e is MissingPluginException || e is PlatformException,
        ),
  );
}

/// Only mobile runners create an inbox copy. Never remove desktop originals.
Future<void> deleteIncomingCopy(String source) async {
  if (!Platform.isAndroid && !Platform.isIOS) return;
  await deleteInboxCopy(source);
}

/// Deletes the inbox copy at [source]: a file directly in the runner's
/// `incoming` folder or its `incoming/picked` folder (the files the user
/// picks, which Android copies apart from Open with's), or a copy that keeps
/// its name in a folder of its own there (`incoming/<random>/Tone.md`), which
/// goes with it. Any other path is left alone, whatever handed it over.
Future<void> deleteInboxCopy(String source) async {
  final file = File(path.normalize(path.absolute(source)));
  final folder = file.parent;
  final inOwnFolder = !_isInbox(folder) && _isInbox(folder.parent);
  if (!_isInbox(folder) && !inOwnFolder) return;
  if (await file.exists()) await file.delete();
  if (!inOwnFolder) return;
  try {
    await folder.delete();
  } on FileSystemException {
    // Already gone, or not empty: never remove anything but the copy.
  }
}

/// Whether [folder] is the runner's inbox: `incoming`, or its `picked`.
bool _isInbox(Directory folder) => switch (path.basename(folder.path)) {
  'incoming' => true,
  'picked' => path.basename(folder.parent.path) == 'incoming',
  _ => false,
};

final incomingFileProvider =
    NotifierProvider<IncomingFileController, IncomingFile?>(
      IncomingFileController.new,
    );
