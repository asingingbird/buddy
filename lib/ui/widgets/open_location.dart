import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';

import '../../data/repos/settings_repo.dart';
import 'save_location.dart';

/// The setting holding the folder the last open dialog picked from.
///
/// One folder for every open dialog (owner, 2026-11-25): a picture or file
/// attached in Chat or the Workshop, a picture for OCR, Translate or a Draw
/// reference, an agent, skill, skill text or MCP server imported, and a
/// backup to restore or merge. It is not the save folder
/// ([lastSaveFolderKey]): saves open where the last save went, opens where
/// the last pick came from. It is a path on this device, so no backup
/// carries it ([SettingsRepo.isBackedUp]).
const lastOpenFolderKey = 'files.lastOpenFolder';

/// Opens the file dialog for [acceptedTypeGroups], picking several files
/// when [multiple] and at most one otherwise, in the folder the last open
/// dialog picked from, and remembers the folder of the files picked for the
/// next one; none when the user backs out, which keeps the folder.
///
/// Only a computer's dialog opens in a folder. The iPhone and iPad's Files
/// picker takes none and hands over copies in Buddy's temporary folder, so
/// there it opens as before and nothing is kept; Android picks through its
/// runner, and both phones choose pictures from the photo library, without
/// coming here. Without [settings] it opens as before and remembers nothing.
/// A folder gone since, or that doesn't answer in time ([rememberedFolder]),
/// opens the dialog where the system would. Neither reading nor remembering
/// the folder can stop a pick: a failure is only logged.
Future<List<XFile>> chooseOpenFiles({
  required SettingsRepo? settings,
  required List<XTypeGroup> acceptedTypeGroups,
  bool multiple = true,
}) async {
  final kept = _opensInFolder ? settings : null;
  final folder = await rememberedFolder(kept, lastOpenFolderKey);
  final files = multiple
      ? await openFiles(
          acceptedTypeGroups: acceptedTypeGroups,
          initialDirectory: folder,
        )
      : [
          ?await openFile(
            acceptedTypeGroups: acceptedTypeGroups,
            initialDirectory: folder,
          ),
        ];
  if (files.isNotEmpty) {
    await rememberFolderOf(kept, lastOpenFolderKey, files.first.path);
  }
  return files;
}

/// The platforms whose open dialogs start in a folder Buddy names.
bool get _opensInFolder => switch (defaultTargetPlatform) {
  TargetPlatform.linux ||
  TargetPlatform.macOS ||
  TargetPlatform.windows => true,
  _ => false,
};
