import 'dart:async';
import 'dart:convert';

import 'package:buddy/core/support_config.dart';
import 'package:buddy/services/config/backup_v3_frames.dart';
import 'package:crypto/crypto.dart';

/// Runs before every test file under test/.
///
/// Backup keys come from 100,000+ rounds of PBKDF2, about half a second each,
/// and backup tests derive a few per test. A hash of the same inputs stands
/// in, so a wrong passphrase, salt or round count still gives a wrong key and
/// every file still records and checks its real round count. A test that
/// needs the real derivation, such as one reading a checked-in backup, sets
/// `backupKeyDerivation = backupPbkdf2Key` itself.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  shippedBackupKeyDerivation = backupKeyDerivation;
  backupKeyDerivation = fastBackupKey;
  // The published endpoints are compiled in; tests keep an unconfigured build
  // unless they ask for one with SupportConfig.debugRunAs.
  SupportConfig.debugUseUnpublishedEndpoints();
  await testMain();
}

/// What `backupKeyDerivation` held before the stand-in replaced it: the one
/// real backups use, which backup_v3_test pins.
late final Future<List<int>> Function(
  String passphrase,
  List<int> salt,
  int rounds,
)
shippedBackupKeyDerivation;

Future<List<int>> fastBackupKey(
  String passphrase,
  List<int> salt,
  int rounds,
) async => sha256.convert([
  ...utf8.encode(passphrase),
  0,
  ...salt,
  ...utf8.encode('$rounds'),
]).bytes;
