import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../core/log.dart';

/// The one folder a backup import unpacks into, under the app-support
/// folder. Every import uses this same folder, so anything an interrupted
/// import left behind is found and removed by the next one.
Directory importStagingDir(Directory support) =>
    Directory('${support.path}/import_staging');

/// Lists, one per line, the attachment and recording files the import in
/// progress has moved out of staging into the app's folders. Beside the
/// staging folder, not in it, so emptying staging does not lose it. Deleted
/// once the import commits; if it is still there, the import before was
/// interrupted and its uncommitted files are swept.
File importInstallLog(Directory support) =>
    File('${support.path}/import_staging.installed');

/// Empties [importStagingDir] (creating it if needed) and returns it, ready
/// for a new import. Throws if the leftovers cannot be removed: unpacking on
/// top of them could mix two backups.
Future<Directory> resetImportStaging(Directory support) async {
  final staging = importStagingDir(support);
  if (await staging.exists()) await staging.delete(recursive: true);
  return staging.create(recursive: true);
}

/// Removes decrypted history an interrupted import left in
/// `import_staging`. Runs at startup, so it never throws: a folder that
/// cannot be removed now is retried next launch, and the next import empties
/// it before it starts.
Future<void> clearImportStaging({Directory? supportDirectory}) async {
  try {
    final support = supportDirectory ?? await getApplicationSupportDirectory();
    final staging = importStagingDir(support);
    if (await staging.exists()) await staging.delete(recursive: true);
  } on Object catch (error) {
    AppLog.logLazy('backup', () => 'import staging cleanup failed: $error');
  }
}

/// The start of the temporary folder a phone's export writes its backup into
/// before the share sheet hands it on.
const mobileBackupFolderPrefix = 'buddy-backup-';

/// Removes the folders phone exports left in the temporary directory when
/// Buddy was ended before the export page closed (a cancelled share, a
/// background kill). Runs at startup, before any export page can exist, and
/// on phones only: a desktop export writes where the user chose. Never throws.
Future<void> clearMobileBackupCopies({Directory? temporaryDirectory}) async {
  if (temporaryDirectory == null && !Platform.isAndroid && !Platform.isIOS) {
    return;
  }
  try {
    final temporary = temporaryDirectory ?? await getTemporaryDirectory();
    if (!await temporary.exists()) return;
    await for (final entry in temporary.list(followLinks: false)) {
      if (entry is! Directory ||
          !entry.uri.pathSegments
              .where((part) => part.isNotEmpty)
              .last
              .startsWith(mobileBackupFolderPrefix)) {
        continue;
      }
      try {
        await entry.delete(recursive: true);
      } on Object catch (error) {
        AppLog.logLazy('backup', () => 'backup copy cleanup failed: $error');
      }
    }
  } on Object catch (error) {
    AppLog.logLazy('backup', () => 'backup copy scan failed: $error');
  }
}
