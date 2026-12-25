import 'dart:io';

/// Whether an import left nothing behind in `<support>/import_staging`: the
/// folder is either gone or empty. Imports delete it when they finish, and
/// the next import empties it before starting.
bool importStagingClean(String supportPath) {
  final staging = Directory('$supportPath/import_staging');
  return !staging.existsSync() || staging.listSync().isEmpty;
}
