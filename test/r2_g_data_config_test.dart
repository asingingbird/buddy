import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/crypto/common_passwords.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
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

class _Keys implements SecureKeyStore {
  final values = <String, String>{};
  @override
  Future<void> delete(String keyRef) async =>
      throw const FileSystemException('locked');
  @override
  Future<String?> read(String keyRef) async => values[keyRef];
  @override
  Future<bool> has(String keyRef) async => values.containsKey(keyRef);
  @override
  Future<void> write(String keyRef, String secret) async {
    values[keyRef] = secret;
  }
}

class _FailingAttachmentStore extends AttachmentStore {
  _FailingAttachmentStore(super.db);
  @override
  Future<void> decRef(String id) async =>
      throw const FileSystemException('locked attachment');
}

String _backup(Map<String, dynamic> payload) => jsonEncode({
  'version': ConfigService.exportVersion,
  'encrypted': false,
  'payloadSha256': sha256.convert(utf8.encode(jsonEncode(payload))).toString(),
  'payload': payload,
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late AppDatabase db;
  late ProviderRepo providers;
  late SessionRepo sessions;
  late AttachmentStore attachments;
  late ConfigService config;
  late _Keys keys;
  late PathProviderPlatform previous;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('r2-config');
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(dir.path);
    db = AppDatabase(NativeDatabase.memory());
    providers = ProviderRepo(db);
    sessions = SessionRepo(db);
    attachments = AttachmentStore(db);
    keys = _Keys();
    config = ConfigService(
      providers,
      sessions,
      DrawingsRepo(db),
      attachments,
      null,
      null,
      null,
      null,
      keys,
    );
    CommonPasswords.debugClearForTesting();
  });
  tearDown(() async {
    await db.close();
    PathProviderPlatform.instance = previous;
    await dir.delete(recursive: true);
    CommonPasswords.debugClearForTesting();
  });

  test(
    'committed import restores keys despite obsolete key cleanup failure',
    () async {
      await providers.upsertProvider(
        const Provider(
          id: 'old',
          name: 'Old',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://example.com',
          keyRef: 'old.key',
        ),
      );
      final result = await restoreFixture(
        config,
        db,
        _backup({
          'providers': [
            {
              'id': 'new',
              'name': 'New',
              'kind': 'openAiCompatible',
              'baseUrl': 'https://example.com',
            },
          ],
          'secrets': {'new.key': 'restored-secret'},
        }),
        mode: ImportMode.replace,
        resolveDestinations: approveBackupDestinations,
      );
      expect(result.secrets, 1);
      expect(keys.values['new.key'], 'restored-secret');
      expect((await providers.allProviders()).single.keyPreview, '••••cret');
    },
  );

  test(
    'merge retains a referenced local attachment when backup bytes are absent',
    () async {
      final id = await attachments.save(
        bytes: Uint8List.fromList([1, 2, 3]),
        mime: 'image/png',
      );
      await attachments.incRef(id);
      await sessions.upsertSession(
        const SessionRow(id: 's', title: 'Chat', createdAt: 1, updatedAt: 1),
      );
      await sessions.insertMessage(
        StoredMessage(
          id: 'm',
          sessionId: 's',
          createdAt: 1,
          message: Message(
            role: Role.user,
            parts: [const TextPart('hello'), ImagePart(id)],
          ),
        ),
      );
      final result = await restoreFixture(
        config,
        db,
        _backup({
          'sessions': [
            {
              'id': 's',
              'title': 'Chat',
              'createdAt': 1,
              'updatedAt': 2,
              'messages': [
                {
                  'id': 'm',
                  'role': 'user',
                  'createdAt': 1,
                  'parts': [
                    {'t': 'text', 'text': 'hello'},
                    {'t': 'image', 'fileId': id},
                  ],
                },
                {
                  'id': 'reply',
                  'role': 'assistant',
                  'createdAt': 2,
                  'parts': [
                    {'t': 'text', 'text': 'reply'},
                  ],
                },
              ],
            },
          ],
        }),
        resolveDestinations: approveBackupDestinations,
      );
      expect(result.sessionsUpdated, 1);
      expect(await attachments.bytesOf(id), [1, 2, 3]);
      expect((await attachments.metadata(id))?.refCount, 1);
    },
  );

  test(
    'committed merge restores keys despite attachment cleanup failure',
    () async {
      await sessions.upsertSession(
        const SessionRow(id: 's', title: 'Chat', createdAt: 1, updatedAt: 1),
      );
      await sessions.insertMessage(
        StoredMessage(
          id: 'm',
          sessionId: 's',
          createdAt: 1,
          message: Message(
            role: Role.user,
            parts: [const TextPart('hello'), const ImagePart('old-file')],
          ),
        ),
      );
      final service = ConfigService(
        providers,
        sessions,
        DrawingsRepo(db),
        _FailingAttachmentStore(db),
        null,
        null,
        null,
        null,
        keys,
      );
      final result = await restoreFixture(
        service,
        db,
        _backup({
          'providers': [
            {
              'id': 'new',
              'name': 'New',
              'kind': 'openAiCompatible',
              'baseUrl': 'https://example.com',
            },
          ],
          'secrets': {'new.key': 'restored-secret'},
          'sessions': [
            {
              'id': 's',
              'messages': [
                {
                  'id': 'm',
                  'role': 'user',
                  'parts': [
                    {'t': 'text', 'text': 'hello'},
                    {'t': 'image', 'fileId': 'old-file'},
                  ],
                },
                {
                  'id': 'r',
                  'role': 'assistant',
                  'parts': [
                    {'t': 'text', 'text': 'reply'},
                  ],
                },
              ],
            },
          ],
        }),
        resolveDestinations: approveBackupDestinations,
      );
      expect(result.sessionsUpdated, 1);
      expect(result.secrets, 1);
      expect(keys.values['new.key'], 'restored-secret');
      expect(
        (await sessions.messagesFor(
          's',
        )).first.message.parts.whereType<ImagePart>().single.fileId,
        'old-file',
      );
    },
  );
}
