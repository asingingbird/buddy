import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart';
import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor, Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

class _ScanProbe extends QueryInterceptor {
  bool armed = false;
  final pageRead = Completer<void>();
  final resume = Completer<void>();
  final statements = <String>[];
  final messagePages = <Map<String, Object?>>[];

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final rows = await super.runSelect(executor, statement, args);
    if (armed &&
        statement.contains('FROM messages') &&
        statement.contains('LIMIT 500')) {
      statements.add(statement);
      messagePages.addAll(rows);
      if (!pageRead.isCompleted) {
        pageRead.complete();
        await resume.future;
      }
    }
    return rows;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late AttachmentStore store;
  late Directory root;
  setUp(() {
    root = Directory.systemTemp.createTempSync('attachment-repair-');
    PathProviderPlatform.instance = _Paths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    store = AttachmentStore(db);
  });
  tearDown(() async {
    await db.close();
    await root.delete(recursive: true);
  });

  Future<String> image(int byte) =>
      store.save(bytes: Uint8List.fromList([byte]), mime: 'image/png');

  test(
    'recount repairs every persisted owner and reclaims killed incognito',
    () async {
      final shared = await image(1);
      final orphan = await image(2);
      await store.incRef(orphan);
      await db
          .into(db.messages)
          .insert(
            MessagesCompanion.insert(
              id: 'chat',
              sessionId: 'chat',
              role: 'user',
              createdAt: 1,
              parts: jsonEncode([
                {'t': 'image', 'fileId': shared},
              ]),
              versions: Value(
                jsonEncode([
                  {
                    'parts': [
                      {'t': 'file', 'fileId': shared},
                    ],
                  },
                ]),
              ),
            ),
          );
      await db
          .into(db.messages)
          .insert(
            MessagesCompanion.insert(
              id: 'workshop',
              sessionId: 'workshop',
              role: 'user',
              createdAt: 2,
              parts: jsonEncode([
                {'t': 'file', 'fileId': shared},
              ]),
            ),
          );
      await db
          .into(db.drawings)
          .insert(
            DrawingsCompanion.insert(
              id: 'draw',
              prompt: 'draw',
              modelRef: 'p/m',
              attachmentId: shared,
              createdAt: 3,
              request: Value(
                jsonEncode({
                  'referenceIds': [shared, shared],
                  'maskId': shared,
                }),
              ),
            ),
          );
      await db
          .into(db.appMeta)
          .insert(
            AppMetaCompanion.insert(
              key: 'translate.imageHistory',
              value: jsonEncode([
                {'att': shared},
              ]),
            ),
          );
      await db
          .into(db.agents)
          .insert(
            AgentsCompanion.insert(
              id: 'a',
              name: 'a',
              surface: 'chat',
              createdAt: 1,
              updatedAt: 1,
              avatar: Value('file:$shared'),
            ),
          );
      await db
          .into(db.skills)
          .insert(
            SkillsCompanion.insert(
              id: 's',
              name: 's',
              createdAt: 1,
              updatedAt: 1,
              avatar: Value('file:$shared'),
            ),
          );
      await db
          .into(db.agentRevisions)
          .insert(
            AgentRevisionsCompanion.insert(
              id: 'r',
              targetType: 'agent',
              targetId: 'a',
              source: 'manual',
              createdAt: 1,
              snapshot: jsonEncode({'avatar': 'file:$shared'}),
            ),
          );
      // A launch after the run above was killed (CHAT-34: this run's own
      // rows are its drafts and leases, not a killed run's leftovers).
      AttachmentStore.startNewRun();

      final removed = await store.recountReferences();

      expect(removed, 1);
      expect((await store.metadata(shared))?.refCount, 11);
      expect(await store.bytesOf(shared), [1]);
      expect(await store.metadata(orphan), isNull);
      expect(await store.recountReferences(), 0);
      expect((await store.metadata(shared))?.refCount, 11);
    },
  );

  test('same-clock saves retain distinct bytes and sortable ids', () async {
    store = AttachmentStore(
      db,
      clock: () => DateTime.fromMicrosecondsSinceEpoch(123),
    );
    final ids = await Future.wait([image(1), image(2), image(3)]);
    expect(ids.toSet(), hasLength(3));
    expect(ids, orderedEquals([...ids]..sort()));
    for (var index = 0; index < ids.length; index++) {
      expect(await store.bytesOf(ids[index]), [index + 1]);
    }
  });

  test('recount removes files left without a row after a crash', () async {
    final directory = Directory('${root.path}/attachments');
    await directory.create();
    await File('${directory.path}/abandoned.pending.png').writeAsBytes([1]);

    await store.recountReferences();

    expect(await directory.list().toList(), isEmpty);
  });

  test('identical owned references acquire one lease per caller', () async {
    final bytes = Uint8List.fromList([1, 2, 3]);
    final first = await store.saveReference(bytes: bytes, mime: 'image/png');

    final second = await store.saveReference(bytes: bytes, mime: 'image/png');

    expect(second, first);
    expect((await store.metadata(first))?.refCount, 2);
    expect(await db.select(db.attachments).get(), hasLength(1));
  });

  test(
    'REG-52 recount keyset pages allow reads and restart after concurrent owners',
    () async {
      await db.close();
      final probe = _ScanProbe();
      db = AppDatabase(NativeDatabase.memory().interceptWith(probe));
      store = AttachmentStore(db);
      final shared = await image(1);
      final late = await image(2);
      await db.batch((batch) {
        batch.insertAll(db.messages, [
          for (var i = 0; i < 1200; i++)
            MessagesCompanion.insert(
              id: 'm${i.toString().padLeft(5, '0')}',
              sessionId: 'chat',
              role: 'user',
              createdAt: i,
              parts: jsonEncode([
                {'t': 'image', 'fileId': shared},
              ]),
            ),
          for (var i = 0; i < 600; i++)
            MessagesCompanion.insert(
              id: 'a${i.toString().padLeft(5, '0')}',
              sessionId: 'chat',
              role: 'user',
              createdAt: i,
              parts: jsonEncode([
                {'t': 'text', 'text': 'Private text-only message'},
              ]),
              versions: Value(
                jsonEncode([
                  {
                    'parts': [
                      {'t': 'text', 'text': 'Old private text'},
                    ],
                  },
                ]),
              ),
            ),
        ]);
      });
      probe.armed = true;
      final recount = store.recountReferences();
      await probe.pageRead.future;
      try {
        // This must finish while the snapshot page is deliberately suspended.
        expect(
          await db
              .customSelect('SELECT COUNT(*) AS n FROM messages')
              .getSingle()
              .timeout(const Duration(seconds: 1)),
          isNotNull,
        );
        await store.incRef(late);
        await db
            .into(db.messages)
            .insert(
              MessagesCompanion.insert(
                id: 'late',
                sessionId: 'chat',
                role: 'user',
                createdAt: 1,
                parts: jsonEncode([
                  {'t': 'image', 'fileId': late},
                ]),
              ),
            );
      } finally {
        probe.resume.complete();
        await recount;
      }
      expect(probe.statements.every((s) => !s.contains('OFFSET')), isTrue);
      expect(probe.statements.length, greaterThanOrEqualTo(6));
      final textOnly = probe.messagePages.where(
        (r) => (r['cursor']! as String).startsWith('a'),
      );
      expect(textOnly.length, greaterThanOrEqualTo(600));
      expect(
        textOnly.every((r) => r['parts'] == null && r['versions'] == null),
        isTrue,
        reason: 'text-only bodies must not cross to the UI isolate',
      );
      expect((await store.metadata(shared))!.refCount, 1200);
      expect(
        (await store.metadata(late))!.refCount,
        1,
        reason:
            'concurrent owner must not be counted twice with its lease delta',
      );
    },
  );

  test('CHAT-34: a draft staged while the launch recount reads its snapshot, '
      'or just before it starts, keeps its file; an earlier run\'s is '
      'reclaimed', () async {
    await db.close();
    final probe = _ScanProbe();
    db = AppDatabase(NativeDatabase.memory().interceptWith(probe));
    store = AttachmentStore(db);
    // Staged by a run that ended before it was sent (an exit or a crash).
    final left = await image(1);
    AttachmentStore.startNewRun();
    // This run: one draft staged before the recount starts, one while it is
    // on its first page of messages, as Chat's attach does (refCount 0).
    final early = await image(2);
    await db.batch((batch) {
      batch.insertAll(db.messages, [
        for (var i = 0; i < 600; i++)
          MessagesCompanion.insert(
            id: 'm${i.toString().padLeft(5, '0')}',
            sessionId: 'chat',
            role: 'user',
            createdAt: i,
            parts: jsonEncode([
              {'t': 'text', 'text': 'Turn $i'},
            ]),
          ),
      ]);
    });
    probe.armed = true;
    final recount = store.recountReferences();
    await probe.pageRead.future;
    late String during;
    try {
      during = await image(3);
    } finally {
      probe.resume.complete();
    }
    expect(await recount, 1);
    expect(await store.bytesOf(left), isNull);
    expect(await store.bytesOf(early), [2]);
    expect(await store.bytesOf(during), [3]);
    // Send gives the draft its reference, as it does after the recount.
    await store.incRef(during);
    expect((await store.metadata(during))!.refCount, 1);
  });
}
