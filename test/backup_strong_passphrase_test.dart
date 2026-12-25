import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/backup_v3_frames.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/crypto/common_passwords.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('strong-backup-');
    await CommonPasswords.load();
  });
  tearDown(() async => root.delete(recursive: true));

  for (final passphrase in [
    'abcdefghij1!',
    'ABCDEFGHIJ1!',
    'Abcdefghij!',
    'Abcdefghi1',
    'Ab1!',
    'Password1!',
  ]) {
    test('every writer rejects weak keyless passphrase $passphrase', () async {
      final file = File('${root.path}/backup.bbk');
      await file.writeAsString('keep existing destination');
      final entry = BackupEntry.bytes(
        'section:settings',
        'settings',
        utf8.encode('{"settings":{}}'),
      );
      await expectLater(
        BackupV3.write(
          file,
          passphrase: passphrase,
          header: const {},
          entries: Stream.value(entry),
          iterations: 100000,
        ),
        throwsArgumentError,
      );
      expect(await file.readAsString(), 'keep existing destination');
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final config = ConfigService(
        ProviderRepo(db),
        SessionRepo(db),
        DrawingsRepo(db),
        AttachmentStore(db),
      );
      await expectLater(
        config.exportBackup(
          file,
          BackupPlan(
            [entry],
            {
              'sections': {'secrets': false},
            },
            const {},
          ),
          passphrase,
        ),
        throwsArgumentError,
      );
      expect(await file.readAsString(), 'keep existing destination');
    });
  }

  test(
    'an existing weak-passphrase BDY3 file still previews and imports',
    () async {
      // This primitive fixture models an already-created file. New export APIs
      // cannot produce it now; readers must not apply the new password policy.
      final file = File('${root.path}/existing.bbk');
      final output = await file.open(mode: FileMode.write);
      final frames = await BackupFrames.create(
        output,
        'correct horse',
        100000,
        useNativeCrypto: false,
      );
      try {
        final header = utf8.encode(
          jsonEncode({
            'format': 3,
            'exportVersion': 8,
            'sections': {
              'settings': false,
              'providers': false,
              'secrets': false,
            },
            'entries': <Map<String, dynamic>>[],
            'secretCount': 0,
            'chunkCount': 0,
            'bodyLength': 0,
            'index': <Map<String, dynamic>>[],
          }),
        );
        await frames.write(1, [
          ...backupInteger(1, 4),
          ...await frames.compress(header),
        ]);
      } finally {
        await frames.dispose();
        await output.close();
      }
      expect((await BackupV3.preview(file, 'correct horse'))['format'], 3);
      final staged = await BackupV3.stage(file, 'correct horse', root);
      expect(staged.entries, isEmpty);
      await staged.dispose();
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final config = ConfigService(
        ProviderRepo(db),
        SessionRepo(db),
        DrawingsRepo(db),
        AttachmentStore(db),
      );
      final result = await config.importBackup(
        file,
        'correct horse',
        db,
        supportDirectory: root,
      );
      expect(result.providers, 0);
      expect(result.secrets, 0);
    },
  );
}
