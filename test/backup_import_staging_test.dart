import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/backup_staging.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart';
import 'support/import_staging_matchers.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Keys implements SecureKeyStore {
  final values = <String, String>{};
  @override
  Future<void> write(String keyRef, String secret) async =>
      values[keyRef] = secret;
  @override
  Future<String?> read(String keyRef) async => values[keyRef];
  @override
  Future<bool> has(String keyRef) async => values.containsKey(keyRef);
  @override
  Future<void> delete(String keyRef) async => values.remove(keyRef);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late AppDatabase source;
  late AppDatabase target;
  late PathProviderPlatform previous;
  final keys = _Keys();
  ConfigService config(AppDatabase db) => ConfigService(
    ProviderRepo(db),
    SessionRepo(db),
    DrawingsRepo(db),
    AttachmentStore(db),
    SearchConfigRepo(SettingsRepo(db), keys),
    SettingsRepo(db),
    null,
    CallRepo(db),
    keys,
  );

  setUp(() async {
    root = await Directory.systemTemp.createTemp('backup-staging-');
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    source = AppDatabase(NativeDatabase.memory());
    target = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() async {
    await source.close();
    await target.close();
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });

  test('every import unpacks into the one fixed staging folder, emptying what '
      'an interrupted import left there first', () async {
    // What a crash mid-import leaves behind: decrypted entries in the
    // staging folder, including one from a different, older layout.
    final staging = importStagingDir(root);
    final leftover = await Directory(
      '${staging.path}/restore-old',
    ).create(recursive: true);
    await File('${leftover.path}/0').writeAsString('decrypted history');
    await File('${staging.path}/7').writeAsString('half-unpacked entry');

    final sessions = SessionRepo(source);
    await sessions.upsertSession(
      const SessionRow(id: 'chat', title: 'Chat', createdAt: 1, updatedAt: 2),
    );
    await sessions.insertMessage(
      const StoredMessage(
        id: 'message',
        sessionId: 'chat',
        createdAt: 2,
        message: Message(role: Role.user, parts: [TextPart('hello')]),
      ),
    );
    final file = File('${root.path}/backup.bbk');
    final plan = await config(
      source,
    ).prepareBackup(const BackupSelection(chatIds: {'chat'}));
    await config(
      source,
    ).exportBackup(file, plan, 'Tr0ubad0ur&3', iterations: 100000);

    final seen = <String>[];
    await config(target).importBackup(
      file,
      'Tr0ubad0ur&3',
      target,
      onProgress: (_) {
        if (seen.isEmpty && staging.existsSync()) {
          seen.addAll(staging.listSync(recursive: true).map((e) => e.path));
        }
      },
      resolveDestinations: approveBackupDestinations,
    );

    expect(seen, isNotEmpty, reason: 'the import unpacked into staging');
    expect(
      seen.where((p) => p.contains('restore-old') || p.endsWith('/7')),
      isEmpty,
      reason: 'the leftovers were removed before anything was unpacked',
    );
    expect(
      seen.every((p) => File(p).parent.path == staging.path),
      isTrue,
      reason: 'entries go straight into the fixed folder, not a new subfolder',
    );
    expect(importStagingClean(root.path), isTrue);
    expect(await SessionRepo(target).allSessions(), hasLength(1));
  });

  test('the next import removes files a crashed import moved into place '
      'but never committed, and keeps every committed file', () async {
    // A committed attachment the user already has.
    final keep = await AttachmentStore(
      target,
    ).save(bytes: Uint8List.fromList([4, 5, 6]), mime: 'image/png');
    final kept = (await target.select(target.attachments).get()).single;

    // What a crash between moving files and committing leaves: files named in
    // the install log with no row pointing at them, including a recording.
    final attachments = Directory('${root.path}/attachments')
      ..createSync(recursive: true);
    final audio = Directory('${root.path}/call_audio')
      ..createSync(recursive: true);
    File('${attachments.path}/crashed.bin').writeAsBytesSync([1]);
    File('${audio.path}/crashed.wav').writeAsBytesSync([2]);
    importInstallLog(root).writeAsStringSync(
      'attachments/crashed.bin\ncall_audio/crashed.wav\n'
      'attachments/${kept.path}\n../escape.bin\n',
    );
    File('${root.path}/escape.bin').writeAsBytesSync([3]);

    final file = File('${root.path}/backup.bbk');
    final plan = await config(source).prepareBackup(const BackupSelection());
    await config(
      source,
    ).exportBackup(file, plan, 'Tr0ubad0ur&3', iterations: 100000);
    await config(target).importBackup(
      file,
      'Tr0ubad0ur&3',
      target,
      resolveDestinations: approveBackupDestinations,
    );

    expect(File('${attachments.path}/crashed.bin').existsSync(), isFalse);
    expect(File('${audio.path}/crashed.wav').existsSync(), isFalse);
    expect(await AttachmentStore(target).bytesOf(keep), [
      4,
      5,
      6,
    ], reason: 'a file a committed row refers to is never swept');
    expect(
      File('${root.path}/escape.bin').existsSync(),
      isTrue,
      reason: 'only bare names inside the two install folders are swept',
    );
    expect(importInstallLog(root).existsSync(), isFalse);
  });
}
