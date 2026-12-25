import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/llm/message.dart' as llm;
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart';
import 'support/import_staging_matchers.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final Directory root;
  @override
  Future<String?> getApplicationSupportPath() async => root.path;
}

class _UnavailableKeys implements SecureKeyStore {
  @override
  Future<void> write(String keyRef, String secret) async =>
      throw const KeyringLockedException();
  @override
  Future<String?> read(String keyRef) async => null;
  @override
  Future<bool> has(String keyRef) async => false;
  @override
  Future<void> delete(String keyRef) async =>
      throw const KeyringLockedException();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late AppDatabase database;
  late ConfigService service;
  late PathProviderPlatform previous;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('backup-failure-');
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root);
    database = AppDatabase(NativeDatabase.memory());
    service = ConfigService(
      ProviderRepo(database),
      SessionRepo(database),
      DrawingsRepo(database),
      AttachmentStore(database),
      null,
      SettingsRepo(database),
      null,
      CallRepo(database),
      _UnavailableKeys(),
    );
  });
  tearDown(() async {
    await database.close();
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });

  test(
    'export scratch never persists plaintext keys and startup sweeps old residue',
    () async {
      const secret = 'sk-FIX3-PRIVATE-SENTINEL';
      var inspected = false;
      final file = File('${root.path}/scratch.bbk');
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: const {'exportVersion': 8},
        entries: const Stream.empty(),
        secrets: const {'weather.waqiToken': secret},
        iterations: 100000,
        temporaryDirectory: root,
        onProgress: (progress) {
          if (progress.phase != BackupPhase.exporting) return;
          for (final entry in root.listSync(
            recursive: true,
            followLinks: false,
          )) {
            if (entry is File && !entry.path.endsWith('.bbk')) {
              expect(
                latin1.decode(entry.readAsBytesSync()),
                isNot(contains(secret)),
              );
              inspected = true;
            }
          }
        },
      );
      expect(inspected, isTrue);
      final residue = Directory('${root.path}/backup-export-old');
      await residue.create();
      await File('${residue.path}/source-0').writeAsString(secret);
      final foreign = File('${root.path}/keep-me');
      await foreign.writeAsString('kept');
      await BackupV3.clearInterruptedExports(root);
      expect(await residue.exists(), isFalse);
      expect(await foreign.readAsString(), 'kept');
      final staged = await BackupV3.stage(file, 'Tr0ubad0ur&3', root);
      expect(staged.secrets['weather.waqiToken'], secret);
      await staged.dispose();
    },
  );

  test(
    'a locked export residue does not stop sweeping other scratch',
    () async {
      if (Platform.isWindows) return;
      final locked = Directory('${root.path}/backup-export-locked')
        ..createSync();
      File('${locked.path}/plaintext').writeAsStringSync('private');
      final removable = Directory('${root.path}/backup-export-removable')
        ..createSync();
      File('${removable.path}/plaintext').writeAsStringSync('private');
      final chmod = await Process.run('chmod', ['500', locked.path]);
      expect(chmod.exitCode, 0);
      try {
        await BackupV3.clearInterruptedExports(root);
        expect(await removable.exists(), isFalse);
      } finally {
        await Process.run('chmod', ['700', locked.path]);
      }
    },
  );

  test(
    'two imports never share staging while a consent question is open',
    () async {
      final firstQuestion = Completer<void>();
      final release = Completer<Set<String>>();
      final file = File('${root.path}/concurrent.bbk');
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: const {'exportVersion': 8},
        entries: Stream.value(
          BackupEntry.bytes(
            'providers',
            'providers',
            utf8.encode(
              jsonEncode({
                'providers': [
                  {
                    'id': 'new',
                    'name': 'New',
                    'kind': 'openAiCompatible',
                    'baseUrl': 'https://example.invalid',
                  },
                ],
              }),
            ),
          ),
        ),
        iterations: 100000,
      );
      var firstCompleted = false;
      final first = service.importBackup(
        file,
        'Tr0ubad0ur&3',
        database,
        onComplete: (_) => firstCompleted = true,
        resolveDestinations: (changes) {
          firstQuestion.complete();
          return release.future;
        },
      );
      await firstQuestion.future;
      final cancellation = BackupCancellation();
      final cancelled = service.importBackup(
        file,
        'Tr0ubad0ur&3',
        database,
        cancellation: cancellation,
        onProgress: (_) => fail('Cancelled waiter touched shared staging'),
      );
      final cancelledResult = expectLater(
        cancelled.timeout(const Duration(seconds: 5)),
        throwsA(isA<BackupCancelled>()),
      );
      cancellation.cancel();
      await cancelledResult;
      var secondEntered = false;
      final second = service.importBackup(
        file,
        'Tr0ubad0ur&3',
        database,
        onProgress: (_) => expect(firstCompleted, isTrue),
        resolveDestinations: (changes) async {
          secondEntered = true;
          return {};
        },
      );
      // The second file is already built; it must wait before touching staging.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(secondEntered, isFalse);
      release.complete({});
      await first;
      await second;
      expect(secondEntered, isTrue);
      expect((await database.select(database.providers).get()), isEmpty);
    },
  );

  test('an export waits while an import holds the backup lock', () async {
    final question = Completer<void>();
    final release = Completer<Set<String>>();
    final file = File('${root.path}/held.bbk');
    await BackupV3.write(
      file,
      passphrase: 'Tr0ubad0ur&3',
      header: const {'exportVersion': 8},
      entries: Stream.value(
        BackupEntry.bytes(
          'providers',
          'providers',
          utf8.encode(
            jsonEncode({
              'providers': [
                {
                  'id': 'new',
                  'name': 'New',
                  'kind': 'openAiCompatible',
                  'baseUrl': 'https://example.invalid',
                },
              ],
            }),
          ),
        ),
      ),
      iterations: 100000,
    );
    var imported = false;
    final import = service.importBackup(
      file,
      'Tr0ubad0ur&3',
      database,
      onComplete: (_) => imported = true,
      resolveDestinations: (changes) {
        question.complete();
        return release.future;
      },
    );
    await question.future;
    final plan = await service.prepareBackup(
      const BackupSelection(chatIds: null, drawIds: null, callIds: null),
    );
    var exportStarted = false;
    final export = service.exportBackup(
      File('${root.path}/out.bbk'),
      plan,
      'Tr0ubad0ur&3',
      iterations: 100000,
      onProgress: (_) {
        exportStarted = true;
        expect(imported, isTrue, reason: 'export read during the import');
      },
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(exportStarted, isFalse);
    release.complete({});
    await import;
    await export;
    expect(exportStarted, isTrue);
    expect(await File('${root.path}/out.bbk').exists(), isTrue);
  });

  Future<File> backup({Map<String, String> secrets = const {}}) async {
    final file = File('${root.path}/restore.bbk');
    await BackupV3.write(
      file,
      passphrase: 'Tr0ubad0ur&3',
      header: const {'exportVersion': 8},
      entries: Stream.fromIterable([
        BackupEntry.bytes(
          'settings',
          'settings',
          utf8.encode(
            jsonEncode({
              'settings': {
                'fixture': 'restored',
                'notifications.local': 'drop',
              },
            }),
          ),
        ),
        if (secrets.isNotEmpty)
          BackupEntry.bytes(
            'section:websearch',
            'websearch',
            utf8.encode('{"websearch":{"engineOrder":["exa"],"engines":{}}}'),
          ),
        BackupEntry.bytes('attachment', 'attachment', [1, 2, 3]),
      ]),
      secrets: secrets,
      iterations: 100000,
    );
    return file;
  }

  test('cancel during apply rolls back settings and installed files', () async {
    final file = await backup();
    await SettingsRepo(database).setString('fixture', 'original');
    final cancellation = BackupCancellation();
    var completed = false;

    await expectLater(
      service.importBackup(
        file,
        'Tr0ubad0ur&3',
        database,
        cancellation: cancellation,
        onProgress: (progress) {
          if (progress.phase == BackupPhase.restoring) cancellation.cancel();
        },
        onComplete: (_) => completed = true,
        resolveDestinations: approveBackupDestinations,
      ),
      throwsA(isA<BackupCancelled>()),
    );

    expect(completed, isFalse);
    expect(await SettingsRepo(database).getString('fixture'), 'original');
    expect(await database.select(database.attachments).get(), isEmpty);
    expect(Directory('${root.path}/attachments').listSync(), isEmpty);
    expect(importStagingClean(root.path), isTrue);
  });

  test(
    'merge preserves new versions even when the active text is unchanged',
    () async {
      final sessions = SessionRepo(database);
      await sessions.upsertSession(
        const SessionRow(id: 'chat', title: 'Chat', createdAt: 1, updatedAt: 2),
      );
      await sessions.insertMessage(
        const StoredMessage(
          id: 'message',
          sessionId: 'chat',
          createdAt: 1,
          message: llm.Message(
            role: llm.Role.assistant,
            parts: [llm.TextPart('same answer')],
          ),
        ),
      );
      final file = File('${root.path}/enriched.bbk');
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: const {'exportVersion': 8},
        entries: Stream.value(
          BackupEntry.bytes(
            'chat',
            'chat',
            utf8.encode(
              jsonEncode({
                'sessions': [
                  {
                    'id': 'chat',
                    'title': 'Chat',
                    'createdAt': 1,
                    'messages': [
                      {
                        'id': 'message',
                        'role': 'assistant',
                        'parts': [
                          {'t': 'text', 'text': 'same answer'},
                        ],
                        'reasoning': 'new reasoning',
                        'versions': [
                          {'text': 'same answer', 'reasoning': 'new reasoning'},
                        ],
                        'selectedVersion': 0,
                      },
                    ],
                  },
                ],
              }),
            ),
          ),
        ),
        iterations: 100000,
      );

      await service.importBackup(
        file,
        'Tr0ubad0ur&3',
        database,
        resolveDestinations: approveBackupDestinations,
      );

      final messages = [
        for (final session in await sessions.allSessions())
          ...await sessions.messagesFor(session.id),
      ];
      expect(
        messages.any((message) => message.reasoning == 'new reasoning'),
        isTrue,
      );
      expect(
        messages.any(
          (message) => message.versions?.single.reasoning == 'new reasoning',
        ),
        isTrue,
      );
    },
  );

  test(
    'unavailable keyring preserves restored data after staging cleanup',
    () async {
      final file = await backup(secrets: {'search.exa.0': 'key'});
      var completed = false;

      final result = await service.importBackup(
        file,
        'Tr0ubad0ur&3',
        database,
        onComplete: (_) {
          expect(importStagingClean(root.path), isTrue);
          completed = true;
        },
        resolveDestinations: approveBackupDestinations,
      );

      expect(completed, isTrue);
      expect(result.secrets, 0);
      expect(await SettingsRepo(database).getString('fixture'), 'restored');
      expect(
        await SettingsRepo(database).getString('notifications.local'),
        isNull,
      );
    },
  );
}
