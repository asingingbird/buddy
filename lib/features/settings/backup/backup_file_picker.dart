import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../../data/repos/settings_repo.dart';
import '../../../l10n/app_localizations.dart';
import '../../../ui/file_type_groups.dart';
import '../../../ui/widgets/open_location.dart';
import '../backup_settings_screen.dart' show backupTypeGroup;

/// A backup file the user picked: its [path], and whether it is Buddy's own
/// inbox copy ([copy]), which the Restore page deletes when it closes.
typedef PickedBackup = ({String path, bool copy});

/// The Android runner's inbox channel, which also picks backups.
@visibleForTesting
const backupPickerChannel = MethodChannel('incoming_file');

/// Back up & restore's Choose backup file… and Change file…; null when the
/// user cancels. On Android, file_selector would read the whole file into
/// memory, which ends Buddy for a backup of a few dozen MiB, so the runner
/// opens the document picker and streams the file into its inbox, as Open
/// with does. The copy keeps the picked file's name. Other platforms pick
/// with file_selector, a computer's dialog opening in the folder the last
/// open dialog picked from ([chooseOpenFiles], with [settings]). Throws a
/// [PlatformException] when Android can't read the picked file.
Future<PickedBackup?> pickBackupFile(
  AppLocalizations l10n, {
  required SettingsRepo? settings,
}) async {
  if (defaultTargetPlatform == TargetPlatform.android) {
    final path = await backupPickerChannel.invokeMethod<String>('pickBackup');
    return path == null ? null : (path: path, copy: true);
  }
  final selected = (await chooseOpenFiles(
    settings: settings,
    acceptedTypeGroups: [
      FileTypeGroups.labeled(backupTypeGroup, l10n.fileFilterBackup),
    ],
    multiple: false,
  )).firstOrNull;
  return selected == null ? null : (path: selected.path, copy: false);
}
