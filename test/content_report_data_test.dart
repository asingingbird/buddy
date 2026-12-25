import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/db/pre_migration_backup.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/features/call/call_turn.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_history_controller.dart';
import 'package:buddy/features/share/share_conversation.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'support/backup_consent.dart';

/// Where Report → Hide keeps its flag (PLAT-16): a reply's in the messages
/// table (schema v3), an image's in its stored request; backups carry both,
/// and hidden content stays out of Share and the Draw history thumbnail.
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

StoredMessage _reply(String id, {bool hidden = false}) => StoredMessage(
  id: id,
  sessionId: 's1',
  createdAt: 2,
  hidden: hidden,
  message: const Message(
    role: Role.assistant,
    parts: [TextPart('a reply')],
    modelRef: 'p1/m1',
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a v2 database upgrades past v3 with every reply shown, after a '
      'pre-upgrade copy', () async {
    final root = await Directory.systemTemp.createTemp('hidden-migration-');
    addTearDown(() => root.delete(recursive: true));
    final file = File('${root.path}/buddy.sqlite');
    var db = AppDatabase(NativeDatabase(file));
    final sessions = SessionRepo(db);
    await sessions.upsertSession(
      const SessionRow(id: 's1', title: 'a chat', createdAt: 1, updatedAt: 1),
    );
    await sessions.insertMessage(_reply('a1'));
    await db.close();
    // Make the file what a v2 build left: no `hidden` column, stamped 2.
    final raw = sqlite.sqlite3.open(file.path);
    raw.execute('ALTER TABLE messages DROP COLUMN hidden');
    raw.execute('PRAGMA user_version = 2');
    raw.close();

    db = AppDatabase(
      NativeDatabase.createBackgroundConnection(
        file,
        setup: (raw) => PreMigrationBackup.run(
          raw,
          targetVersion: AppDatabase.currentSchemaVersion,
        ),
      ),
    );
    try {
      final version = await db.customSelect('PRAGMA user_version').getSingle();
      expect(
        version.read<int>('user_version'),
        AppDatabase.currentSchemaVersion,
      );
      final stored = await SessionRepo(db).messagesFor('s1');
      expect(stored.single.hidden, isFalse);
      await SessionRepo(db).setMessageHidden('a1', true);
      expect((await SessionRepo(db).messagesFor('s1')).single.hidden, isTrue);
    } finally {
      await db.close();
    }
    final copy = sqlite.sqlite3.open('${file.path}.v2.bak');
    addTearDown(copy.close);
    expect(copy.userVersion, 2);
    expect(copy.select('SELECT id FROM messages').single['id'], 'a1');
  });

  test('a v3 database upgrades to v4 with every Call line shown, after a '
      'pre-upgrade copy', () async {
    final root = await Directory.systemTemp.createTemp(
      'call-hidden-migration-',
    );
    addTearDown(() => root.delete(recursive: true));
    final file = File('${root.path}/buddy.sqlite');
    var db = AppDatabase(NativeDatabase(file));
    await CallRepo(db).saveSession(
      sessionId: 'c1',
      language: 'en',
      turns: const [
        CallTurn(id: 'u1', role: Role.user, text: 'Hi'),
        CallTurn(id: 'a1', role: Role.assistant, text: 'Hello!'),
      ],
    );
    await db.close();
    // Make the file what a v3 build left: no model or Hide on Call lines.
    final raw = sqlite.sqlite3.open(file.path);
    raw.execute('ALTER TABLE call_turns DROP COLUMN model_ref');
    raw.execute('ALTER TABLE call_turns DROP COLUMN hidden');
    raw.execute('PRAGMA user_version = 3');
    raw.close();

    db = AppDatabase(
      NativeDatabase.createBackgroundConnection(
        file,
        setup: (raw) => PreMigrationBackup.run(
          raw,
          targetVersion: AppDatabase.currentSchemaVersion,
        ),
      ),
    );
    try {
      final version = await db.customSelect('PRAGMA user_version').getSingle();
      expect(
        version.read<int>('user_version'),
        AppDatabase.currentSchemaVersion,
      );
      final turns = await CallRepo(db).loadTurns('c1');
      expect([for (final t in turns) t.hidden], [false, false]);
      expect(turns.last.modelRef, isNull);
      await CallRepo(db).saveSession(
        sessionId: 'c1',
        language: 'en',
        turns: [turns.first, turns.last.copyWith(hidden: true)],
      );
      expect((await CallRepo(db).loadTurns('c1')).last.hidden, isTrue);
    } finally {
      await db.close();
    }
    final copy = sqlite.sqlite3.open('${file.path}.v3.bak');
    addTearDown(copy.close);
    expect(copy.userVersion, 3);
    expect(copy.select('SELECT id FROM call_turns'), hasLength(2));
  });

  test('saving a reply again never clears its hidden flag', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final sessions = SessionRepo(db);
    await sessions.upsertSession(
      const SessionRow(id: 's1', title: 'a chat', createdAt: 1, updatedAt: 1),
    );
    await sessions.insertAssistantMessage(_reply('a1'));
    await sessions.setMessageHidden('a1', true);
    await sessions.insertAssistantMessage(_reply('a1'));
    expect((await sessions.messagesFor('s1')).single.hidden, isTrue);
    await sessions.setMessageHidden('a1', false);
    expect((await sessions.messagesFor('s1')).single.hidden, isFalse);
  });

  group('backup', () {
    late Directory root;
    late AppDatabase source;
    late AppDatabase target;
    late _Keys keys;
    late PathProviderPlatform previous;
    ConfigService config(AppDatabase db) => ConfigService(
      ProviderRepo(db),
      SessionRepo(db),
      DrawingsRepo(db),
      AttachmentStore(db),
      SearchConfigRepo(SettingsRepo(db), keys),
      SettingsRepo(db),
      SavedWordsRepo(db),
      CallRepo(db),
      keys,
    );
    setUp(() async {
      root = await Directory.systemTemp.createTemp('hidden-backup-');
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

    /// Backs up every chat in [source] and merges the file into [target].
    Future<ImportResult> merge() async {
      final plan = await config(source).prepareBackup(
        const BackupSelection(
          providers: false,
          secrets: false,
          chatIds: null,
          drawIds: null,
          callIds: null,
        ),
      );
      final file = File('${root.path}/hidden.bbk');
      await config(
        source,
      ).exportBackup(file, plan, 'Tr0ubad0ur&3', iterations: 100000);
      return config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: approveBackupDestinations,
      );
    }

    /// Conversation s1 of [kind] in [db]: [rounds] prompts and replies u1,
    /// a1, u2, a2…, with the replies in [hidden] hidden.
    Future<void> seedChat(
      AppDatabase db,
      SessionKind kind, {
      required int rounds,
      Set<String> hidden = const {},
    }) async {
      final sessions = SessionRepo(db);
      await sessions.upsertSession(
        SessionRow(
          id: 's1',
          title: 'a chat',
          createdAt: 1,
          updatedAt: 1,
          kind: kind,
        ),
      );
      for (var i = 1; i <= rounds; i++) {
        await sessions.insertMessage(
          StoredMessage(
            id: 'u$i',
            sessionId: 's1',
            createdAt: 2 * i,
            message: Message(role: Role.user, parts: [TextPart('prompt $i')]),
          ),
        );
        await sessions.insertMessage(
          StoredMessage(
            id: 'a$i',
            sessionId: 's1',
            createdAt: 2 * i + 1,
            hidden: hidden.contains('a$i'),
            message: Message(
              role: Role.assistant,
              parts: [TextPart('reply $i')],
              modelRef: 'p1/m1',
            ),
          ),
        );
      }
    }

    /// Every message in [target], in any conversation, and whether it is
    /// hidden.
    Future<Map<String, bool>> targetHidden() async {
      final sessions = SessionRepo(target);
      return {
        for (final chat in await sessions.allSessions(kind: null))
          for (final m in await sessions.messagesFor(chat.id)) m.id: m.hidden,
      };
    }

    test('a hidden reply and a hidden image restore hidden', () async {
      final sessions = SessionRepo(source);
      await sessions.upsertSession(
        const SessionRow(id: 's1', title: 'a chat', createdAt: 1, updatedAt: 1),
      );
      await sessions.insertMessage(_reply('hidden', hidden: true));
      await sessions.insertMessage(_reply('shown'));
      final image = await AttachmentStore(
        source,
      ).save(bytes: Uint8List.fromList([1, 2]), mime: 'image/png');
      for (final id in ['a.0', 'b.0']) {
        await DrawingsRepo(source).insert(
          Drawing(
            id: id,
            sessionId: 'd1',
            prompt: 'a prompt',
            modelRef: 'p1/m2',
            attachmentId: image,
            createdAt: 1,
            request: const {'prompt': 'a prompt', 'n': 1},
          ),
        );
      }
      await DrawingsRepo(source).setHidden(['a.0'], true);

      await merge();

      final restored = {
        for (final m in await SessionRepo(target).messagesFor('s1'))
          m.id: m.hidden,
      };
      expect(restored, {'hidden': true, 'shown': false});
      expect((await DrawingsRepo(target).getById('a.0'))!.hidden, isTrue);
      expect((await DrawingsRepo(target).getById('b.0'))!.hidden, isFalse);
    });

    /// Draw session d1 in [db] with the images [ids]: `a.0` is card a's
    /// picture, a `v.` image a retry version on card a. Those in [hidden]
    /// are hidden, and those in [missing] have lost their file here.
    Future<void> seedDrawing(
      AppDatabase db,
      List<String> ids, {
      Set<String> hidden = const {},
      Set<String> missing = const {},
    }) async {
      final store = AttachmentStore(db);
      for (final (i, id) in ids.indexed) {
        final image = await store.save(
          bytes: Uint8List.fromList([1, 2, i]),
          mime: 'image/png',
        );
        if (missing.contains(id)) {
          await File((await store.backingPath(image))!).delete();
        }
        await DrawingsRepo(db).insert(
          Drawing(
            id: id,
            sessionId: 'd1',
            prompt: 'a prompt',
            modelRef: 'p1/m2',
            attachmentId: image,
            createdAt: i + 1,
            request: {
              'prompt': 'a prompt',
              'n': 1,
              if (hidden.contains(id)) Drawing.hiddenKey: true,
            },
            parentId: id.startsWith('v.') ? 'a' : null,
          ),
        );
      }
    }

    /// Every image of Draw session d1 in [target], and whether it is hidden.
    Future<Map<String, bool>> targetDrawings() async => {
      for (final d in await DrawingsRepo(target).forSession('d1'))
        d.id: d.hidden,
    };

    test('a backup that hides an image hides it here too', () async {
      await seedDrawing(source, ['a.0', 'b.0'], hidden: {'a.0'});
      await seedDrawing(target, ['a.0', 'b.0']);

      final result = await merge();

      expect(await targetDrawings(), {'a.0': true, 'b.0': false});
      expect(result.drawings, 1);
    });

    for (final missing in [false, true]) {
      test('a restore never shows an image hidden here '
          '(file ${missing ? 'missing' : 'kept'} here)', () async {
        await seedDrawing(source, ['a.0']);
        await seedDrawing(
          target,
          ['a.0'],
          hidden: {'a.0'},
          missing: {if (missing) 'a.0'},
        );

        await merge();

        expect(await targetDrawings(), {'a.0': true});
      });
    }

    for (final hiddenHere in [true, false]) {
      test('a card hidden ${hiddenHere ? 'here' : 'in the backup'} hides the '
          'retry version the other side added', () async {
        await seedDrawing(
          source,
          hiddenHere ? ['a.0', 'v.0'] : ['a.0'],
          hidden: {if (!hiddenHere) 'a.0'},
        );
        await seedDrawing(
          target,
          hiddenHere ? ['a.0'] : ['a.0', 'v.0'],
          hidden: {if (hiddenHere) 'a.0'},
        );

        await merge();

        expect(await targetDrawings(), {'a.0': true, 'v.0': true});
      });
    }

    for (final kind in SessionKind.values) {
      test('a longer backup of the ${kind.name} never shows a reply hidden '
          'here', () async {
        // The backup's copy is visible: made before Hide, or before the reply
        // was hidden.
        await seedChat(source, kind, rounds: 2);
        await seedChat(target, kind, rounds: 1, hidden: {'a1'});

        final result = await merge();

        expect(result.sessionsUpdated, 1);
        expect(await targetHidden(), {
          'u1': false,
          'a1': true,
          'u2': false,
          'a2': false,
        }, reason: 'updated in place, not kept as a copy');
      });

      for (final rounds in [1, 2]) {
        test('a backup that hides a reply hides it in the ${kind.name} here '
            'too, without a copy (local rounds: $rounds)', () async {
          await seedChat(source, kind, rounds: 1, hidden: {'a1'});
          await seedChat(target, kind, rounds: rounds);

          final result = await merge();

          expect(result.sessionsUpdated, 1);
          expect(result.sessionsSkipped, 0);
          expect(await targetHidden(), {
            'u1': false,
            'a1': true,
            if (rounds == 2) ...{'u2': false, 'a2': false},
          });
        });
      }
    }

    /// A Call line, a Scribe result and a Lookup answer saved with a word,
    /// GPT-4.1's, in [db]; hidden when [hidden].
    Future<void> seedTools(AppDatabase db, {required bool hidden}) async {
      await CallRepo(db).saveSession(
        sessionId: 'c1',
        language: 'en',
        turns: [
          const CallTurn(id: 'cu', role: Role.user, text: 'Hi'),
          CallTurn(
            id: 'ca',
            role: Role.assistant,
            text: 'Hello!',
            modelRef: 'p1/m1',
            hidden: hidden,
          ),
        ],
      );
      await SettingsRepo(db).setString(
        'scribe.history',
        jsonEncode([
          {
            'id': 'n1',
            'input': 'notes',
            'output': 'A summary.',
            'modelRef': 'p1/m1',
            if (hidden) 'hidden': true,
          },
        ]),
      );
      await SavedWordsRepo(db).upsert(
        SavedWord(
          'frob',
          'en2zh',
          DateTime.fromMillisecondsSinceEpoch(1),
          enrichment: SavedAiAnswer(
            markdown: 'An answer.',
            modelRef: 'p1/m1',
            hidden: hidden,
          ).encode(),
        ),
      );
    }

    for (final (where, here, backup) in [
      ('in the backup, restored onto an empty device', null, true),
      ('in the backup', false, true),
      ('here', true, false),
    ]) {
      test('a Call line, a Scribe result and a Lookup answer hidden $where '
          'stay hidden after a restore, with their model', () async {
        await seedTools(source, hidden: backup);
        if (here != null) await seedTools(target, hidden: here);

        await merge();

        final line = (await CallRepo(
          target,
        ).loadTurns('c1')).singleWhere((t) => t.id == 'ca');
        final scribe =
            (jsonDecode(
                      (await SettingsRepo(target).getString('scribe.history'))!,
                    )
                    as List)
                .single;
        final answer = (await SavedWordsRepo(target).all()).single.aiAnswer!;
        expect(
          [line.hidden, scribe['hidden'], answer.hidden],
          [true, true, true],
        );
        expect(
          [line.modelRef, scribe['modelRef'], answer.modelRef],
          ['p1/m1', 'p1/m1', 'p1/m1'],
        );
      });
    }
  });

  test('Share leaves out a hidden reply and a hidden card\'s pictures', () {
    final chat = chatShareTurns(
      const [
        ChatMessage(id: 'u1', role: Role.user, text: 'first prompt'),
        ChatMessage(
          id: 'a1',
          role: Role.assistant,
          text: 'hidden reply',
          hidden: true,
        ),
        ChatMessage(id: 'u2', role: Role.user, text: 'second prompt'),
        ChatMessage(id: 'a2', role: Role.assistant, text: 'shown reply'),
      ],
      modelName: (_) => 'GPT-4.1',
      errorText: (e) => e,
    );
    expect([for (final t in chat) t.reply], ['', 'shown reply']);
    expect(chat.first.prompt, 'first prompt');
    expect(chat.expand((t) => t.messageIds), isNot(contains('a1')));

    const request = ImageRequest(modelRef: 'p1/m2', prompt: 'a prompt');
    const candidate = DrawCandidate(fileId: 'f1', mime: 'image/png', index: 0);
    final draw = drawShareTurns(
      const [
        DrawAttempt(
          id: 'a',
          request: request,
          candidates: [candidate],
          hidden: true,
        ),
        DrawAttempt(id: 'b', request: request, candidates: [candidate]),
      ],
      isHiddenCopy: (_) => false,
      modelName: (_) => 'GPT Image 1',
      failure: (_) => null,
    );
    expect([for (final t in draw) t.pictures.length], [0, 1]);
    expect([for (final t in draw) t.prompt], ['a prompt', 'a prompt']);
  });

  test('History\'s thumbnail skips hidden pictures', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    const older = 'older';
    const newer = 'newer';
    for (final id in [older, newer]) {
      await db.customStatement(
        'INSERT INTO attachments (id, path, mime, bytes, created_at, '
        "ref_count) VALUES ('$id', '$id.png', 'image/png', 1, 0, 1)",
      );
    }
    final drawings = DrawingsRepo(db);
    for (final (id, file, at) in [('a.0', older, 1), ('b.0', newer, 2)]) {
      await drawings.insert(
        Drawing(
          id: id,
          sessionId: 'd1',
          prompt: 'a prompt',
          modelRef: 'p1/m2',
          attachmentId: file,
          createdAt: at,
          request: const {'n': 1},
        ),
      );
    }
    Future<String> thumbnail() async {
      container.invalidate(drawHistoryProvider);
      return (await container.read(
        drawHistoryProvider.future,
      )).single.thumbnailId;
    }

    expect(await thumbnail(), newer);
    await drawings.setHidden(['b.0'], true);
    expect(await thumbnail(), older);
    await drawings.setHidden(['a.0'], true);
    expect(await thumbnail(), '');
  });
}
