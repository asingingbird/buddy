import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../core/log.dart';
import '../../data/repos/repos_provider.dart';
import '../../data/repos/settings_repo.dart';

/// The setting holding the folder the last save went to.
///
/// One folder for every save dialog (owner, 2026-11-22): a picture saved, a
/// share file or a backup exported, a reply saved to a file. It is a path on
/// this device, so no backup carries it ([SettingsRepo.isBackedUp]).
const lastSaveFolderKey = 'files.lastSaveFolder';

/// [name], a name Buddy offers for every save of its kind, with the save's
/// local date and time to the second before its extension:
/// "buddy_ocr.txt" is offered as "buddy_ocr_20261124-153012.txt". Two saves
/// into one folder never share a name, so none replaces another without a
/// question (Linux's save dialog asks none), and the files sort by when
/// they were made (owner, 2026-11-24, TR-41 line 11 B). [at] is the save's
/// time, now by default.
String stampedFileName(String name, {DateTime? at}) {
  final t = at ?? DateTime.now();
  String two(int n) => n.toString().padLeft(2, '0');
  final stamp =
      '${t.year.toString().padLeft(4, '0')}${two(t.month)}${two(t.day)}'
      '-${two(t.hour)}${two(t.minute)}${two(t.second)}';
  final dot = name.lastIndexOf('.');
  return dot > 0
      ? '${name.substring(0, dot)}_$stamp${name.substring(dot)}'
      : '${name}_$stamp';
}

/// Asks where to save [suggestedName], opening in the folder the last save
/// went to, and remembers the folder chosen for the next one.
///
/// Without [settings] it asks as before and remembers nothing. A folder that
/// is gone since, or doesn't answer in time ([rememberedFolder]), opens the
/// dialog where the system would. Neither reading nor remembering the
/// folder can stop a save: a failure is only logged.
Future<FileSaveLocation?> chooseSaveLocation({
  required SettingsRepo? settings,
  required String suggestedName,
  List<XTypeGroup> acceptedTypeGroups = const [],
}) async {
  final location = await getSaveLocation(
    suggestedName: suggestedName,
    initialDirectory: await rememberedFolder(settings, lastSaveFolderKey),
    acceptedTypeGroups: acceptedTypeGroups,
  );
  if (location != null) {
    await rememberFolderOf(settings, lastSaveFolderKey, location.path);
  }
  return location;
}

/// How long a file dialog waits to learn whether the kept folder is there.
/// A folder on a network share that is gone (a laptop off the office
/// network, an NFS server that is down) can take the network's own time-out
/// to answer; the dialog then opens where the system would.
const rememberedFolderWait = Duration(seconds: 1);

/// The folder [key] of [settings] holds, for a file dialog to open in: null
/// without [settings], when none is kept yet, or when the folder is gone
/// since, can't be looked at or doesn't answer within
/// [rememberedFolderWait], so the dialog opens where the system would. It
/// is looked at off the UI thread, so Buddy keeps drawing meanwhile. A
/// failure to read it is only logged.
Future<String?> rememberedFolder(SettingsRepo? settings, String key) async {
  if (settings == null) return null;
  try {
    final folder = await settings.getString(key);
    if (folder == null) return null;
    final there = await Directory(folder).exists().timeout(
      rememberedFolderWait,
      onTimeout: () {
        AppLog.warn('files', '$key did not answer in time');
        return false;
      },
    );
    if (there) return folder;
  } on Object catch (e) {
    AppLog.warn('files', '$key unreadable (${e.runtimeType})');
  }
  return null;
}

/// Keeps the folder [path] is in under [key] of [settings], for the next
/// dialog to open in. A path that names no folder (a file handed over in
/// memory) keeps the last one. A failure to keep it is only logged: it never
/// stops the save or pick that chose [path].
Future<void> rememberFolderOf(
  SettingsRepo? settings,
  String key,
  String path,
) async {
  if (settings == null || !p.isAbsolute(path)) return;
  try {
    await settings.setString(key, p.dirname(path));
  } on Object catch (e) {
    AppLog.warn('files', '$key not kept (${e.runtimeType})');
  }
}

/// The settings of the app scope [context] is in; null outside one (a
/// widget shown on its own).
SettingsRepo? settingsIn(BuildContext context) => context
    .findAncestorWidgetOfExactType<UncontrolledProviderScope>()
    ?.container
    .read(settingsRepoProvider);
