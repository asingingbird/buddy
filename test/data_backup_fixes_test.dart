import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart'
    show AppDatabase, DatabaseTooNewException;
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/incoming/incoming_file_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'support/backup_consent.dart';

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
  late _Keys keys;
  ConfigService config(AppDatabase db) => ConfigService(
    ProviderRepo(db),
    SessionRepo(db),
    DrawingsRepo(db),
    AttachmentStore(db),
    null,
    SettingsRepo(db),
    null,
    CallRepo(db),
    keys,
  );
  setUp(() async {
    root = await Directory.systemTemp.createTemp('data-backup-fixes-');
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    source = AppDatabase(NativeDatabase.memory());
    target = AppDatabase(NativeDatabase.memory());
    keys = _Keys();
  });
  tearDown(() async {
    await source.close();
    await target.close();
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });

  Future<File> export(BackupSelection selection) async {
    final plan = await config(source).prepareBackup(selection);
    final file = File('${root.path}/backup.bbk');
    await BackupV3.write(
      file,
      passphrase: 'Tr0ubad0ur&3',
      header: plan.header,
      entries: Stream.fromIterable(plan.entries),
      secrets: plan.secrets,
      iterations: 100000,
    );
    return file;
  }

  for (final mode in ImportMode.values) {
    test(
      'backup.lastSuccess and the last save and open folders stay device-local during $mode settings backup and restore',
      () async {
        final sourceSettings = SettingsRepo(source);
        await sourceSettings.setString(
          'backup.lastSuccess',
          '{"at":1,"bytes":23}',
        );
        await sourceSettings.setString('files.lastSaveFolder', '/source');
        await sourceSettings.setString('files.lastOpenFolder', '/source-open');
        await sourceSettings.setString(
          'backup.lastSuccess.extra',
          'ordinary preference',
        );
        final envelope = jsonDecode(await config(source).exportConfig()) as Map;
        final settings = (envelope['payload'] as Map)['settings'] as Map;
        expect(settings.containsKey('backup.lastSuccess'), isFalse);
        expect(settings.containsKey('files.lastSaveFolder'), isFalse);
        expect(settings.containsKey('files.lastOpenFolder'), isFalse);
        expect(settings['backup.lastSuccess.extra'], 'ordinary preference');
        final targetSettings = SettingsRepo(target);
        await targetSettings.setString(
          'backup.lastSuccess',
          '{"at":456,"bytes":789}',
        );
        await targetSettings.setString('files.lastSaveFolder', '/target');
        await targetSettings.setString('files.lastOpenFolder', '/target-open');
        final file = File('${root.path}/device-local.bbk');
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
                    'backup.lastSuccess': '{"at":999,"bytes":999}',
                    'files.lastSaveFolder': '/elsewhere',
                    'files.lastOpenFolder': '/elsewhere-open',
                    'backup.lastSuccess.extra': 'restored preference',
                    'ui.theme': 'dark',
                  },
                }),
              ),
            ),
          ),
          iterations: 100000,
        );
        await config(
          target,
        ).importBackup(file, 'Tr0ubad0ur&3', target, mode: mode);
        expect(
          await targetSettings.getString('backup.lastSuccess'),
          '{"at":456,"bytes":789}',
        );
        expect(
          await targetSettings.getString('files.lastSaveFolder'),
          '/target',
        );
        expect(
          await targetSettings.getString('files.lastOpenFolder'),
          '/target-open',
        );
        expect(
          await targetSettings.getString('backup.lastSuccess.extra'),
          'restored preference',
        );
        expect(await targetSettings.getString('ui.theme'), 'dark');
      },
    );
  }

  test(
    'Merge keeps local tool histories and images after startup recount',
    () async {
      final localStore = AttachmentStore(target);
      final localImage = await localStore.save(
        bytes: Uint8List.fromList([1, 2]),
        mime: 'image/png',
      );
      await localStore.incRef(localImage);
      final incomingImage = await AttachmentStore(
        source,
      ).save(bytes: Uint8List.fromList([3, 4]), mime: 'image/png');
      // The OCR tool's history holds pictures too (owner, 2026-11-23).
      final localOcr = await localStore.save(
        bytes: Uint8List.fromList([5, 6]),
        mime: 'image/png',
      );
      await localStore.incRef(localOcr);
      final incomingOcr = await AttachmentStore(
        source,
      ).save(bytes: Uint8List.fromList([7, 8]), mime: 'image/png');
      final own = <String, List<Object>>{
        'translate.history': [
          {'id': 'local', 'src': 'local text'},
        ],
        'translate.imageHistory': [
          {'id': 'local-image', 'att': localImage},
        ],
        'ocr.history': [
          {
            'id': 'local-ocr',
            'att': localOcr,
            'blocks': [
              ['local words'],
            ],
          },
        ],
        'scribe.history': [
          {'id': 'local', 'input': 'my writing'},
        ],
        'weather.savedCities': [
          {'city': 'Paris', 'country': 'France', 'lat': 1},
        ],
        'weather.recentCities': [
          {'name': 'Paris', 'countryCode': 'FR', 'lat': 1, 'lon': 2},
        ],
        'dictionary.recentLookups': ['local'],
        'dictionary.dailySentence.history': ['local sentence'],
      };
      final incoming = <String, List<Object>>{
        'translate.history': [
          {'id': 'incoming', 'src': 'incoming text'},
        ],
        'translate.imageHistory': [
          {'id': 'incoming-image', 'att': incomingImage},
        ],
        'ocr.history': [
          {
            'id': 'incoming-ocr',
            'att': incomingOcr,
            'blocks': [
              ['backup words'],
            ],
          },
        ],
        'scribe.history': [
          {'id': 'incoming', 'input': 'backup writing'},
        ],
        'weather.savedCities': [
          {'city': 'Paris', 'country': 'France', 'lat': 9},
          {'city': 'London', 'country': 'UK'},
        ],
        'weather.recentCities': [
          {'name': 'PARIS', 'countryCode': 'FR', 'lat': 9, 'lon': 9},
          {'name': 'London', 'countryCode': 'GB', 'lat': 3, 'lon': 4},
        ],
        'dictionary.recentLookups': ['local', 'incoming'],
        'dictionary.dailySentence.history': [
          'local sentence',
          'incoming sentence',
        ],
      };
      for (final entry in own.entries) {
        await SettingsRepo(
          target,
        ).setString(entry.key, jsonEncode(entry.value));
        await SettingsRepo(
          source,
        ).setString(entry.key, jsonEncode(incoming[entry.key]));
      }
      final file = await export(
        const BackupSelection(providers: false, chatIds: {}),
      );
      await config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: approveBackupDestinations,
      );
      for (final key in own.keys) {
        final result =
            jsonDecode((await SettingsRepo(target).getString(key))!) as List;
        expect(result, hasLength(2), reason: key);
        expect(
          result.first,
          own[key]!.first,
          reason: 'local identity wins for $key',
        );
      }
      await localStore.recountReferences();
      expect(await localStore.bytesOf(localImage), [1, 2]);
      final restored =
          jsonDecode(
                (await SettingsRepo(
                  target,
                ).getString('translate.imageHistory'))!,
              )
              as List;
      expect(await localStore.bytesOf(restored.last['att'] as String), [3, 4]);
      expect(await localStore.bytesOf(localOcr), [5, 6]);
      final ocr =
          jsonDecode((await SettingsRepo(target).getString('ocr.history'))!)
              as List;
      expect(ocr.last['blocks'], [
        ['backup words'],
      ]);
      expect(await localStore.bytesOf(ocr.last['att'] as String), [7, 8]);
    },
  );

  test(
    'Merge image cap keeps all local entries before adding incoming images',
    () async {
      await SettingsRepo(target).setString(
        'translate.imageHistory',
        jsonEncode([
          for (var i = 0; i < 50; i++) {'id': 'own-$i'},
        ]),
      );
      await SettingsRepo(
        source,
      ).setString('translate.imageHistory', '[{"id":"extra"}]');
      final file = await export(
        const BackupSelection(providers: false, chatIds: {}),
      );
      await config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: approveBackupDestinations,
      );
      final history =
          jsonDecode(
                (await SettingsRepo(
                  target,
                ).getString('translate.imageHistory'))!,
              )
              as List;
      expect(history, hasLength(50));
      expect(history.first['id'], 'own-0');
      expect(history.last['id'], 'own-49');
    },
  );

  test('history-only Replace preserves providers tags and keys', () async {
    await ProviderRepo(target).upsertProvider(
      const Provider(
        id: 'own',
        name: 'My provider',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.com',
        keyRef: 'own.key',
      ),
    );
    await ProviderRepo(
      target,
    ).upsertTag(const Tag(id: 'own-tag', label: 'My tag', colorValue: 1));
    await keys.write('own.key', 'private-key');
    await SessionRepo(source).upsertSession(
      const SessionRow(
        id: 'history',
        title: 'Saved conversation',
        createdAt: 1,
        updatedAt: 1,
      ),
    );
    await SessionRepo(source).insertMessage(
      const StoredMessage(
        id: 'message',
        sessionId: 'history',
        createdAt: 1,
        message: Message(role: Role.user, parts: [TextPart('saved prompt')]),
      ),
    );
    final file = await export(
      const BackupSelection(providers: false, settings: false, chatIds: null),
    );
    await config(target).importBackup(
      file,
      'Tr0ubad0ur&3',
      target,
      mode: ImportMode.replace,
      resolveDestinations: approveBackupDestinations,
    );
    expect((await ProviderRepo(target).allProviders()).single.id, 'own');
    expect((await ProviderRepo(target).allTags()).single.id, 'own-tag');
    expect(await keys.read('own.key'), 'private-key');
    expect(
      (await SessionRepo(target).allSessions()).single.title,
      'Saved conversation',
    );
  });

  test(
    'newer database is refused without restamping or changing its schema',
    () async {
      final file = File('${root.path}/newer.sqlite');
      final raw = sqlite.sqlite3.open(file.path);
      raw.execute('CREATE TABLE future_history (text TEXT)');
      raw.execute("INSERT INTO future_history VALUES ('keep me')");
      final futureVersion = AppDatabase.currentSchemaVersion + 1;
      raw.userVersion = futureVersion;
      raw.close();
      final db = AppDatabase(NativeDatabase(file));
      await expectLater(
        db.customSelect('SELECT 1').get(),
        throwsA(isA<DatabaseTooNewException>()),
      );
      await db.close();
      final unchanged = sqlite.sqlite3.open(file.path);
      expect(unchanged.userVersion, futureVersion);
      expect(
        unchanged.select('SELECT text FROM future_history').single['text'],
        'keep me',
      );
      unchanged.close();
    },
  );

  test('desktop incoming cleanup never deletes the user original', () async {
    final file = File('${root.path}/original.bbk');
    await file.writeAsString('user original');
    await deleteIncomingCopy(file.path);
    expect(await file.readAsString(), 'user original');
  }, skip: Platform.isAndroid || Platform.isIOS);

  test(
    'recount releases the database while decoding and preserves new leases',
    () async {
      final store = _GatedRecountStore(target);
      final id = await store.save(
        bytes: Uint8List.fromList([7]),
        mime: 'image/png',
      );
      final recount = store.recountReferences();
      await store.started.future;
      expect(
        (await target.customSelect('SELECT 1 AS value').get()).single.read<int>(
          'value',
        ),
        1,
      );
      await AttachmentStore(target).incRef(id);
      store.release.complete();
      expect(await recount, 0);
      expect(await store.bytesOf(id), [7]);
      expect((await store.metadata(id))?.refCount, 1);
    },
  );

  test(
    'owned reference reuse never adopts an unowned Workshop image',
    () async {
      final store = AttachmentStore(target);
      final bytes = Uint8List.fromList([9, 8]);
      final staged = await store.save(bytes: bytes, mime: 'image/png');
      final drawing = await store.saveReference(
        bytes: bytes,
        mime: 'image/png',
      );
      expect(drawing, isNot(staged));
      await store.decRef(drawing);
      expect(await store.bytesOf(staged), bytes);
      expect((await store.metadata(staged))?.refCount, 0);
    },
  );

  test(
    'duplicate imported drawing references own one lease per occurrence',
    () async {
      final store = AttachmentStore(source);
      final shared = await store.saveReference(
        bytes: Uint8List.fromList([8]),
        mime: 'image/png',
      );
      for (final entry in {
        'a': [shared, shared],
        'b': [shared],
      }.entries) {
        final output = await store.save(
          bytes: Uint8List.fromList([1]),
          mime: 'image/png',
        );
        await DrawingsRepo(source).insert(
          Drawing(
            id: entry.key,
            sessionId: entry.key,
            prompt: 'prompt',
            modelRef: 'p/m',
            attachmentId: output,
            createdAt: 1,
            request: {'referenceIds': entry.value},
          ),
        );
      }
      final file = await export(
        const BackupSelection(
          providers: false,
          settings: false,
          chatIds: {},
          drawIds: null,
        ),
      );
      await config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: approveBackupDestinations,
      );
      final drawings = DrawingsRepo(target);
      final a = (await drawings.getById('a'))!;
      final id = (a.request['referenceIds'] as List).first as String;
      final imported = AttachmentStore(target);
      expect((await imported.metadata(id))?.refCount, 3);
      await drawings.transaction(() async {
        await drawings.delete('a');
        for (final reference in a.request['referenceIds'] as List) {
          await imported.decRef(reference as String);
        }
        await imported.decRef(a.attachmentId);
      });
      expect((await imported.metadata(id))?.refCount, 1);
      expect(await imported.bytesOf(id), [8]);
      expect(await drawings.getById('b'), isNotNull);
    },
  );

  test(
    'text-only call Merge keeps replay and newer review state and title',
    () async {
      const session = CallSessionRow(
        id: 'call',
        language: 'en',
        title: 'Old title',
        createdAt: 1,
        updatedAt: 1,
      );
      await CallRepo(source).upsertSessionRow(session);
      await CallRepo(source).upsertTurnRow(
        const CallTurnRow(
          id: 'turn',
          sessionId: 'call',
          role: 'user',
          content: 'hello',
          cancelled: false,
          seq: 0,
          createdAt: 1,
        ),
      );
      await CallRepo(target).upsertSessionRow(
        const CallSessionRow(
          id: 'call',
          language: 'en',
          title: 'My title',
          createdAt: 1,
          updatedAt: 9,
        ),
      );
      final directory = await Directory('${root.path}/call_audio').create();
      await File('${directory.path}/turn.wav').writeAsBytes([1, 2, 3]);
      await CallRepo(target).upsertTurnRow(
        const CallTurnRow(
          id: 'turn',
          sessionId: 'call',
          role: 'user',
          content: 'hello',
          cancelled: false,
          seq: 0,
          createdAt: 1,
          audioPath: 'turn.wav',
          grammarScore: 96,
          pronCritique: '{"word":"hello"}',
          grammarAlternatives: '{"reviewed":true,"attempts":1}',
        ),
      );
      final file = await export(
        const BackupSelection(
          providers: false,
          settings: false,
          chatIds: {},
          callIds: null,
          textOnly: {'call:call'},
        ),
      );
      await config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: approveBackupDestinations,
      );
      final turn = (await CallRepo(target).allTurnRows()).single;
      expect(turn.audioPath, 'turn.wav');
      expect(turn.grammarScore, 96);
      expect(turn.pronCritique, '{"word":"hello"}');
      expect(turn.grammarAlternatives, '{"reviewed":true,"attempts":1}');
      expect(await File('${directory.path}/turn.wav').readAsBytes(), [1, 2, 3]);
      final header = (await CallRepo(target).allSessionRows()).single;
      expect(header.title, 'My title');
      expect(header.updatedAt, 9);
    },
  );

  test(
    'text-only chat superset forks rather than erasing local media',
    () async {
      final image = await AttachmentStore(
        target,
      ).saveReference(bytes: Uint8List.fromList([3]), mime: 'image/png');
      for (final db in [source, target]) {
        await SessionRepo(db).upsertSession(
          const SessionRow(
            id: 'chat',
            title: 'Chat',
            createdAt: 1,
            updatedAt: 1,
          ),
        );
        await SessionRepo(db).insertMessage(
          StoredMessage(
            id: 'first',
            sessionId: 'chat',
            createdAt: 1,
            message: Message(
              role: Role.user,
              parts: [
                const TextPart('same prompt'),
                if (db == target) ImagePart(image),
              ],
            ),
          ),
        );
      }
      await SessionRepo(source).insertMessage(
        const StoredMessage(
          id: 'reply',
          sessionId: 'chat',
          createdAt: 2,
          message: Message(
            role: Role.assistant,
            parts: [TextPart('new reply')],
          ),
        ),
      );
      final file = await export(
        const BackupSelection(
          providers: false,
          settings: false,
          chatIds: null,
          textOnly: {'chat:chat'},
        ),
      );
      final result = await config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: approveBackupDestinations,
      );
      expect(result.sessionsForked, 1);
      expect(await SessionRepo(target).allSessions(), hasLength(2));
      expect(
        (await SessionRepo(target).messagesFor(
          'chat',
        )).single.message.parts.whereType<ImagePart>().single.fileId,
        image,
      );
      await AttachmentStore(target).recountReferences();
      expect(await AttachmentStore(target).bytesOf(image), [3]);
    },
  );

  test(
    'export stages privately and writes only the selected destination file',
    () async {
      final destination = await Directory('${root.path}/selected').create();
      final plan = await config(
        source,
      ).prepareBackup(const BackupSelection(chatIds: {}));
      var stagedPrivately = false;
      final file = File('${destination.path}/backup.bbk');
      await config(source).exportBackup(
        file,
        plan,
        'Tr0ubad0ur&3',
        iterations: 100000,
        onProgress: (progress) {
          if (progress.phase == BackupPhase.saving) {
            expect(
              file.existsSync(),
              isTrue,
              reason: 'Saving describes only the final destination copy',
            );
            expect(progress.completedBytes, progress.totalBytes);
            expect(progress.totalBytes, isNotNull);
          }
          stagedPrivately = root.listSync().whereType<Directory>().any(
            (dir) => dir.path.contains('backup-export-'),
          );
          if (progress.phase != BackupPhase.saving) {
            expect(destination.listSync(), isEmpty);
          } else {
            expect(destination.listSync().map((entry) => entry.path), [
              file.path,
            ]);
          }
        },
      );
      expect(stagedPrivately, isTrue);
      expect(destination.listSync().map((entry) => entry.path), [file.path]);
      expect(
        root.listSync().where((entry) => entry.path.contains('backup-export-')),
        isEmpty,
      );
      expect(
        (await BackupV3.preview(file, 'Tr0ubad0ur&3'))['exportVersion'],
        8,
      );
    },
  );

  for (final cancel in [true, false]) {
    test(
      'final destination copy ${cancel ? 'cancellation' : 'failure'} removes partial output',
      () async {
        final plan = await config(
          source,
        ).prepareBackup(const BackupSelection());
        final file = File('${root.path}/cancel-saving.bbk');
        final cancellation = BackupCancellation();
        var destinationReports = 0;
        await expectLater(
          config(source).exportBackup(
            file,
            plan,
            'Tr0ubad0ur&3',
            iterations: 100000,
            cancellation: cancellation,
            onProgress: (progress) {
              if (progress.fraction <= .9) return;
              destinationReports++;
              expect(progress.phase, BackupPhase.saving);
              expect(progress.fraction, lessThan(1));
              expect(file.existsSync(), isTrue);
              expect(file.lengthSync(), greaterThan(0));
              if (cancel) {
                cancellation.cancel();
              } else {
                throw StateError('destination copy observer failed');
              }
            },
          ),
          cancel ? throwsA(isA<BackupCancelled>()) : throwsStateError,
        );
        expect(destinationReports, 1);
        expect(await file.exists(), isFalse);
        expect(
          root.listSync().where(
            (entry) => entry.path.contains('backup-export-'),
          ),
          isEmpty,
        );
      },
    );
  }

  test(
    'post-commit cleanup or completion errors do not turn an applied import into failure',
    () async {
      await SettingsRepo(source).setString('restored', 'yes');
      final file = await export(
        const BackupSelection(providers: false, chatIds: {}),
      );
      final result = await config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        onComplete: (_) => throw StateError('observer failed'),
        resolveDestinations: approveBackupDestinations,
      );
      expect(result.providers, 0);
      expect(await SettingsRepo(target).getString('restored'), 'yes');
    },
  );

  test(
    'BDY3 preserves pinned agents and non-text chat parts and dedupes repeated imports',
    () async {
      final image = await AttachmentStore(
        source,
      ).saveReference(bytes: Uint8List.fromList([5]), mime: 'image/png');
      await SessionRepo(source).upsertSession(
        const SessionRow(
          id: 'rich',
          title: 'Rich chat',
          agentId: 'agent-42',
          pinned: true,
          defaultModelRef: 'p/m',
          createdAt: 1,
          updatedAt: 2,
        ),
      );
      await SessionRepo(source).insertMessage(
        StoredMessage(
          id: 'message',
          sessionId: 'rich',
          createdAt: 1,
          message: Message(
            role: Role.user,
            parts: [
              const TextPart('draw a cat'),
              ImagePart(image),
              const ToolCallPart('call', 'draw', {'prompt': 'cat'}),
            ],
          ),
        ),
      );
      final file = await export(
        const BackupSelection(providers: false, settings: false, chatIds: null),
      );
      final encrypted = String.fromCharCodes(await file.readAsBytes());
      expect(encrypted, isNot(contains('Rich chat')));
      expect(encrypted, isNot(contains('draw a cat')));
      expect(encrypted, isNot(contains('agent-42')));
      final first = await config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: approveBackupDestinations,
      );
      expect(first.sessionsNew, 1);
      final session = (await SessionRepo(target).allSessions()).single;
      expect(session.agentId, 'agent-42');
      expect(session.pinned, isTrue);
      expect(session.defaultModelRef, 'p/m');
      final parts = (await SessionRepo(
        target,
      ).messagesFor('rich')).single.message.parts;
      expect(parts.whereType<ToolCallPart>().single.args['prompt'], 'cat');
      final restored = parts.whereType<ImagePart>().single.fileId;
      expect(await AttachmentStore(target).bytesOf(restored), [5]);
      for (var i = 0; i < 2; i++) {
        expect(
          (await config(target).importBackup(
            file,
            'Tr0ubad0ur&3',
            target,
            resolveDestinations: approveBackupDestinations,
          )).sessionsSkipped,
          1,
        );
      }
      expect(await target.select(target.attachments).get(), hasLength(1));
      expect((await AttachmentStore(target).metadata(restored))?.refCount, 1);
    },
  );

  test(
    'BDY3 repairs missing drawing bytes and preserves newer local titles',
    () async {
      final sourceImage = await AttachmentStore(
        source,
      ).save(bytes: Uint8List.fromList([6, 7]), mime: 'image/png');
      final targetImage = await AttachmentStore(
        target,
      ).saveReference(bytes: Uint8List.fromList([9]), mime: 'image/png');
      for (final entry in {source: sourceImage, target: targetImage}.entries) {
        await DrawingsRepo(entry.key).insert(
          Drawing(
            id: 'drawing',
            sessionId: 'draw',
            prompt: 'cat',
            modelRef: 'p/m',
            attachmentId: entry.value,
            createdAt: 1,
            sessionTitle: entry.key == source ? 'Backup title' : 'My title',
          ),
        );
      }
      final file = await export(
        const BackupSelection(providers: false, settings: false, drawIds: null),
      );
      await config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: approveBackupDestinations,
      );
      expect(await DrawingsRepo(target).sessionTitle('draw'), 'My title');
      await AttachmentStore(target).deleteBackingPath(
        (await AttachmentStore(target).backingPath(targetImage))!,
      );
      await config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: approveBackupDestinations,
      );
      final repaired = (await DrawingsRepo(target).all()).single;
      expect(repaired.prompt, 'cat');
      expect(await AttachmentStore(target).bytesOf(repaired.attachmentId), [
        6,
        7,
      ]);
    },
  );

  test('BDY3 fills an empty local Draw title from the backup', () async {
    final image = await AttachmentStore(
      source,
    ).save(bytes: Uint8List.fromList([6]), mime: 'image/png');
    await DrawingsRepo(source).insert(
      Drawing(
        id: 'drawing',
        sessionId: 'draw',
        prompt: 'cat',
        modelRef: 'p/m',
        attachmentId: image,
        createdAt: 1,
        sessionTitle: 'Backup title',
      ),
    );
    final file = await export(
      const BackupSelection(providers: false, settings: false, drawIds: null),
    );
    await config(target).importBackup(
      file,
      'Tr0ubad0ur&3',
      target,
      resolveDestinations: approveBackupDestinations,
    );
    await target.customStatement(
      "UPDATE drawings SET session_title = '' WHERE session_id = 'draw'",
    );
    await config(target).importBackup(
      file,
      'Tr0ubad0ur&3',
      target,
      resolveDestinations: approveBackupDestinations,
    );
    expect(await DrawingsRepo(target).sessionTitle('draw'), 'Backup title');
  });

  for (final selected in <Set<String>?>[
    null,
    {'two'},
    {},
  ]) {
    test(
      'BDY3 selected history $selected includes only chosen entries and their media',
      () async {
        for (final id in ['one', 'two']) {
          await SessionRepo(source).upsertSession(
            SessionRow(id: id, title: id, createdAt: 1, updatedAt: 1),
          );
          await SessionRepo(source).insertMessage(
            StoredMessage(
              id: 'message-$id',
              sessionId: id,
              createdAt: 1,
              message: Message(role: Role.user, parts: [TextPart('hello $id')]),
            ),
          );
          final image = await AttachmentStore(
            source,
          ).save(bytes: Uint8List.fromList([1]), mime: 'image/png');
          await DrawingsRepo(source).insert(
            Drawing(
              id: 'drawing-$id',
              sessionId: id,
              prompt: id,
              modelRef: 'p/m',
              attachmentId: image,
              createdAt: 1,
            ),
          );
          await CallRepo(source).upsertSessionRow(
            CallSessionRow(
              id: id,
              title: id,
              language: 'en',
              createdAt: 1,
              updatedAt: 1,
            ),
          );
          await CallRepo(source).upsertTurnRow(
            CallTurnRow(
              id: 'turn-$id',
              sessionId: id,
              role: 'user',
              content: 'hello $id',
              cancelled: false,
              seq: 0,
              createdAt: 1,
            ),
          );
        }
        final file = await export(
          BackupSelection(
            providers: false,
            settings: false,
            chatIds: selected,
            drawIds: selected,
            callIds: selected,
          ),
        );
        await config(target).importBackup(
          file,
          'Tr0ubad0ur&3',
          target,
          resolveDestinations: approveBackupDestinations,
        );
        final expected = selected ?? {'one', 'two'};
        expect(
          (await SessionRepo(target).allSessions()).map((s) => s.id).toSet(),
          expected,
        );
        expect(
          (await DrawingsRepo(target).all()).map((d) => d.sessionId).toSet(),
          expected,
        );
        expect(
          (await CallRepo(target).allSessionRows()).map((s) => s.id).toSet(),
          expected,
        );
        expect(
          (await CallRepo(
            target,
          ).allTurnRows()).map((t) => t.sessionId).toSet(),
          expected,
        );
      },
    );
  }

  test(
    'restoring N existing chats scans local fingerprints once, not N times',
    () async {
      const count = 8;
      for (var i = 0; i < count; i++) {
        for (final db in [source, target]) {
          await SessionRepo(db).upsertSession(
            SessionRow(
              id: 's-$i',
              title: 'Chat $i',
              createdAt: 1,
              updatedAt: 1,
            ),
          );
          await SessionRepo(db).insertMessage(
            StoredMessage(
              id: 'first-$i',
              sessionId: 's-$i',
              createdAt: 1,
              message: Message(role: Role.user, parts: [TextPart('prompt $i')]),
            ),
          );
        }
        await SessionRepo(source).insertMessage(
          StoredMessage(
            id: 'reply-$i',
            sessionId: 's-$i',
            createdAt: 2,
            message: const Message(
              role: Role.assistant,
              parts: [TextPart('reply')],
            ),
          ),
        );
      }
      final file = await export(
        const BackupSelection(providers: false, settings: false, chatIds: null),
      );
      final sessions = _CountingSessions(target);
      final service = ConfigService(
        ProviderRepo(target),
        sessions,
        DrawingsRepo(target),
        AttachmentStore(target),
      );
      final result = await service.importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: approveBackupDestinations,
      );
      expect(result.sessionsUpdated, count);
      expect(sessions.reads, lessThanOrEqualTo(count * 3));
      expect((await sessions.messagesFor('s-7')), hasLength(2));
    },
  );

  test(
    'a failed postcommit audio scan still restores keys and returns committed success',
    () async {
      await ProviderRepo(source).upsertProvider(
        const Provider(
          id: 'p',
          name: 'Provider',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://example.com',
          keyRef: 'p.key',
        ),
      );
      await keys.write('p.key', 'restored-key');
      final file = await export(const BackupSelection(secrets: true));
      keys.values.clear();
      final service = ConfigService(
        ProviderRepo(target),
        SessionRepo(target),
        DrawingsRepo(target),
        AttachmentStore(target),
        null,
        SettingsRepo(target),
        null,
        _FailingAudioScan(target),
        keys,
      );
      final result = await service.importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: approveBackupDestinations,
      );
      expect(result.providers, 1);
      expect(result.secrets, 1);
      expect(await keys.read('p.key'), 'restored-key');
    },
  );
}

class _GatedRecountStore extends AttachmentStore {
  _GatedRecountStore(super.db);
  final started = Completer<void>();
  final release = Completer<void>();
  @override
  Future<Map<String, int>> countReferenceSnapshot(
    (List<String>, List<String>) snapshot,
  ) async {
    started.complete();
    await release.future;
    return super.countReferenceSnapshot(snapshot);
  }
}

class _CountingSessions extends SessionRepo {
  _CountingSessions(super.db);
  int reads = 0;
  @override
  Future<List<StoredMessage>> messagesFor(String sessionId) {
    reads++;
    return super.messagesFor(sessionId);
  }

  @override
  Stream<StoredMessage> streamMessagesFor(String sessionId) {
    reads++;
    return super.streamMessagesFor(sessionId);
  }
}

class _FailingAudioScan extends CallRepo {
  _FailingAudioScan(super.db);
  int reads = 0;
  @override
  Future<Set<String>> audioPaths() {
    if (++reads == 2) throw StateError('postcommit audio read failed');
    return super.audioPaths();
  }
}
