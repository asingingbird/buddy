import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/features/providers/providers_controller.dart'
    show maskSecret;
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/crypto/common_passwords.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'support/backup_consent.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

String _backup(Map<String, dynamic> payload) => jsonEncode({
  'version': ConfigService.exportVersion,
  'encrypted': false,
  'payloadSha256': sha256.convert(utf8.encode(jsonEncode(payload))).toString(),
  'payload': payload,
});

const _provider = Provider(
  id: 'keep',
  name: 'Gateway',
  kind: ProviderKind.openAiCompatible,
  baseUrl: 'https://example.com',
  keyRef: 'keep.key',
  keyPreview: 'old-preview',
);
const _incoming = {
  'id': 'keep',
  'name': 'Imported',
  'kind': 'openAiCompatible',
  'baseUrl': 'https://example.com',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late ProviderRepo repo;
  late SessionRepo sessions;
  late AttachmentStore store;
  late KeyringSecureKeyStore keys;
  late ConfigService config;
  late Directory dir;
  late PathProviderPlatform oldPaths;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('t1-config');
    oldPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(dir.path);
    FlutterSecureStorage.setMockInitialValues({});
    db = AppDatabase(NativeDatabase.memory());
    repo = ProviderRepo(db);
    sessions = SessionRepo(db);
    store = AttachmentStore(db);
    keys = KeyringSecureKeyStore();
    config = ConfigService(
      repo,
      sessions,
      DrawingsRepo(db),
      store,
      null,
      null,
      null,
      null,
      keys,
    );
  });
  tearDown(() async {
    await db.close();
    PathProviderPlatform.instance = oldPaths;
    await dir.delete(recursive: true);
    CommonPasswords.debugClearForTesting();
  });

  test('merge keeps an existing preview when no key is restored', () async {
    await repo.upsertProvider(_provider);
    await restoreFixture(
      config,
      db,
      _backup({
        'providers': [_incoming],
      }),
      resolveDestinations: approveBackupDestinations,
    );
    expect((await repo.allProviders()).single.keyPreview, 'old-preview');
  });

  test('replace previews the key actually retained on the device', () async {
    await repo.upsertProvider(_provider);
    await keys.write('keep.key', 'retained-secret');
    await restoreFixture(
      config,
      db,
      _backup({
        'providers': [_incoming],
      }),
      mode: ImportMode.replace,
      resolveDestinations: approveBackupDestinations,
    );
    expect(
      (await repo.allProviders()).single.keyPreview,
      maskSecret('retained-secret'),
    );
  });

  test('restore previews the new secret after writing it', () async {
    final result = await restoreFixture(
      config,
      db,
      _backup({
        'providers': [_incoming],
        'secrets': {'keep.key': 'restored-secret'},
      }),
      resolveDestinations: approveBackupDestinations,
    );
    expect(result.secrets, 1);
    expect(
      (await repo.allProviders()).single.keyPreview,
      maskSecret('restored-secret'),
    );
  });

  test('replace deletes removed keys but keeps retained ids', () async {
    await repo.upsertProvider(_provider);
    await repo.upsertProvider(
      const Provider(
        id: 'removed',
        name: 'Removed',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.com',
        keyRef: 'removed.key',
      ),
    );
    await keys.write('keep.key', 'keep-secret');
    await keys.write('removed.key', 'remove-secret');
    await restoreFixture(
      config,
      db,
      _backup({
        'providers': [_incoming],
      }),
      mode: ImportMode.replace,
      resolveDestinations: approveBackupDestinations,
    );
    expect(await keys.read('removed.key'), isNull);
    expect(await keys.read('keep.key'), 'keep-secret');
  });

  test('failed replace keeps removed providers and their keys', () async {
    await repo.upsertProvider(_provider);
    await keys.write('keep.key', 'keep-secret');
    await db.customStatement(
      "CREATE TRIGGER reject_provider BEFORE INSERT ON providers BEGIN SELECT RAISE(ABORT, 'fail'); END",
    );
    await expectLater(
      restoreFixture(
        config,
        db,
        _backup({
          'providers': [_incoming],
        }),
        mode: ImportMode.replace,
        resolveDestinations: approveBackupDestinations,
      ),
      throwsA(anything),
    );
    expect(await keys.read('keep.key'), 'keep-secret');
    expect((await repo.allProviders()).single.name, 'Gateway');
  });

  for (final fail in [false, true]) {
    test(
      'session update ${fail ? 'rollback retains' : 'commit releases'} old attachments',
      () async {
        final id = await store.save(
          bytes: Uint8List.fromList([1, 2, 3]),
          mime: 'image/png',
        );
        await store.incRef(id);
        await sessions.upsertSession(
          const SessionRow(
            id: 'chat',
            title: 'Chat',
            createdAt: 1,
            updatedAt: 1,
          ),
        );
        await sessions.insertMessage(
          StoredMessage(
            id: 'm1',
            sessionId: 'chat',
            createdAt: 1,
            message: Message(
              role: Role.user,
              parts: [const TextPart('hello'), ImagePart(id)],
            ),
          ),
        );
        final chat = <String, dynamic>{
          'id': 'chat',
          'title': 'Chat',
          'createdAt': 1,
          'updatedAt': 1,
          'messages': [
            {
              'id': 'm1',
              'role': 'user',
              'createdAt': 1,
              'parts': sessions.partsToJson([
                const TextPart('hello'),
                ImagePart(id),
              ]),
            },
          ],
        };
        final payload = <String, dynamic>{
          'sessions': [chat],
        };
        (chat['messages'] as List).add({
          'id': 'm2',
          'role': 'assistant',
          'createdAt': 2,
          'parts': [
            {'t': 'text', 'text': 'reply'},
          ],
        });
        if (fail) {
          await db.customStatement(
            "CREATE TRIGGER reject_reply BEFORE INSERT ON messages WHEN new.id = 'm2' BEGIN SELECT RAISE(ABORT, 'fail'); END",
          );
          await expectLater(
            restoreFixture(
              config,
              db,
              _backup(payload),
              resolveDestinations: approveBackupDestinations,
            ),
            throwsA(anything),
          );
          expect(await store.bytesOf(id), [1, 2, 3]);
          expect((await store.metadata(id))?.refCount, 1);
        } else {
          final result = await restoreFixture(
            config,
            db,
            _backup(payload),
            resolveDestinations: approveBackupDestinations,
          );
          expect(result.sessionsUpdated, 1);
          expect(await store.bytesOf(id), [1, 2, 3]);
          expect((await store.metadata(id))?.refCount, 1);
          expect(await db.select(db.attachments).get(), hasLength(1));
        }
      },
    );
  }
}
