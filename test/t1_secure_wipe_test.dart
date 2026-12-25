import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/services/settings/data_wipe.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'wipe enumerates orphaned app secrets without deleting unrelated slots',
    () async {
      FlutterSecureStorage.setMockInitialValues({
        'buddy.secret.orphan.key': 'provider-secret',
        'buddy.secret.search.deleted.8': 'search-secret',
        'another.secret': 'keep',
      });
      final dir = Directory.systemTemp.createTempSync('t1-wipe');
      final db = AppDatabase(NativeDatabase.memory());
      final keys = KeyringSecureKeyStore();
      final result = await DataWipe(
        db: db,
        keys: keys,
        supportDir: () async => dir,
        tempDir: () async => dir,
      ).run();
      expect(result, 0);
      expect(await const FlutterSecureStorage().readAll(), {
        'another.secret': 'keep',
      });
      await db.close();
      await dir.delete(recursive: true);
    },
  );
}
