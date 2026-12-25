import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late Directory root;
  late PathProviderPlatform previous;
  ConfigService config() => ConfigService(
    ProviderRepo(db),
    SessionRepo(db),
    DrawingsRepo(db),
    AttachmentStore(db),
    null,
    SettingsRepo(db),
  );
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    root = await Directory.systemTemp.createTemp('summary-backup-');
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
  });
  tearDown(() async {
    PathProviderPlatform.instance = previous;
    await db.close();
    await root.delete(recursive: true);
  });

  test(
    'settings export never includes summary checkpoint chat content',
    () async {
      final settings = SettingsRepo(db);
      await settings.setString(
        'chat.summaryRecovery.source',
        '{"partial":"private chat text"}',
      );
      await settings.setString('ui.theme', 'dark');
      final envelope =
          jsonDecode(await config().exportConfig(includeProviders: false))
              as Map<String, dynamic>;
      final payload = envelope['payload'] as Map<String, dynamic>;
      final exported = payload['settings'] as Map<String, dynamic>;
      expect(
        exported.keys.any((key) => key.startsWith('chat.summaryRecovery.')),
        isFalse,
      );
      expect(exported['ui.theme'], 'dark');
    },
  );

  for (final mode in ImportMode.values) {
    test(
      'authenticated $mode restore never imports recovery checkpoints',
      () async {
        final file = File('${root.path}/checkpoint.bbk');
        await BackupV3.write(
          file,
          passphrase: 'Tr0ubad0ur&3',
          header: const {'exportVersion': 8},
          entries: Stream.value(
            BackupEntry.bytes(
              'section:settings',
              'settings',
              utf8.encode(
                jsonEncode({
                  'settings': {
                    'chat.summaryRecovery.source':
                        '{"partial":"private imported chat text"}',
                    'ui.theme': 'dark',
                  },
                }),
              ),
            ),
          ),
          iterations: 100000,
        );
        await config().importBackup(file, 'Tr0ubad0ur&3', db, mode: mode);
        final restored = await SettingsRepo(db).allEntries();
        expect(
          restored.keys.any((key) => key.startsWith('chat.summaryRecovery.')),
          isFalse,
        );
        expect(restored['ui.theme'], 'dark');
      },
    );
  }
}
