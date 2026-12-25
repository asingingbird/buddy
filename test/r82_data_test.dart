// Round 82: the nineteenth review's data bugs: the launch recount against
// this run's leases and staged files (REG-303 line 3), and Workshop Undo
// provenance of the wrong type in a backup (REG-303 line 4).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

/// Holds the recount between its snapshot and its apply.
class _HeldStore extends AttachmentStore {
  _HeldStore(super.db);
  final counted = Completer<void>();
  final release = Completer<void>();
  @override
  Future<Map<String, int>> countReferenceSnapshot(
    (List<String>, List<String>) snapshot,
  ) async {
    final counts = await super.countReferenceSnapshot(snapshot);
    counted.complete();
    await release.future;
    return counts;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory root;
  late PathProviderPlatform previousPaths;
  final dbs = <AppDatabase>[];
  final containers = <ProviderContainer>[];

  setUp(() async {
    root = await Directory.systemTemp.createTemp('r82-data-');
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
  });

  tearDown(() async {
    await pumpEventQueue();
    for (final c in containers) {
      c.dispose();
    }
    containers.clear();
    for (final db in dbs) {
      await db.close();
    }
    dbs.clear();
    PathProviderPlatform.instance = previousPaths;
    await root.delete(recursive: true);
  });

  AppDatabase database() {
    final db = AppDatabase(NativeDatabase.memory());
    dbs.add(db);
    return db;
  }

  group('REG-303 line 3: the launch recount', () {
    final photo = Uint8List.fromList([1, 2, 3]);

    /// A Workshop request holding [fileId], sent in an earlier run: its row
    /// pinned once, as Send pins it.
    Future<void> request(AppDatabase db, String fileId) => db
        .into(db.messages)
        .insert(
          MessagesCompanion.insert(
            id: 'u1',
            sessionId: 'w1',
            role: 'user',
            createdAt: 1,
            parts: jsonEncode([
              {'t': 'text', 'text': 'Tune'},
              {'t': 'image', 'fileId': fileId},
            ]),
          ),
        );

    /// The Workshop's Undo: the round's messages go, and the request's
    /// photo is staged again in the message box.
    Future<void> undo(AppDatabase db, AttachmentStore store, String id) async {
      await (db.delete(db.messages)..where((m) => m.id.equals('u1'))).go();
      await store.unpin(id);
    }

    test('W: a photo the Workshop\'s Undo stages while the recount runs '
        'keeps its row and file, and Send pins it again', () async {
      final db = database();
      final store = _HeldStore(db);
      final id = await store.save(bytes: photo, mime: 'image/png');
      await request(db, id);
      await store.incRef(id);
      AttachmentStore.startNewRun();
      final recount = store.recountReferences();
      await store.counted.future;
      try {
        await undo(db, store, id);
      } finally {
        store.release.complete();
      }
      expect(await recount, 0);
      expect(await store.metadata(id), isNotNull);
      expect(await store.bytesOf(id), photo);
      await store.incRef(id);
      expect((await store.metadata(id))!.refCount, 1);
    });

    test('W2: a photo the Workshop\'s Undo staged before the recount keeps '
        'its row and file', () async {
      final db = database();
      final store = AttachmentStore(db);
      final id = await store.save(bytes: photo, mime: 'image/png');
      await request(db, id);
      await store.incRef(id);
      AttachmentStore.startNewRun();
      await undo(db, store, id);
      expect(await store.recountReferences(), 0);
      expect(await store.bytesOf(id), photo);
      // Left unsent, a later run reclaims it.
      AttachmentStore.startNewRun();
      expect(await store.recountReferences(), 1);
      expect(await store.metadata(id), isNull);
    });

    test('D: a Draw generation\'s lease on a reference picture survives the '
        'recount, so the picture stays while a drawing uses it', () async {
      final db = database();
      final store = AttachmentStore(db);
      final reference = Uint8List.fromList([7, 7, 7]);
      // Two drawings of an earlier run use the picture as their reference.
      final picture = await store.saveReference(
        bytes: reference,
        mime: 'image/png',
      );
      await store.incRef(picture);
      for (final (i, d) in ['d1', 'd2'].indexed) {
        final output = await store.save(
          bytes: Uint8List.fromList([i + 10]),
          mime: 'image/png',
        );
        await store.incRef(output);
        await db
            .into(db.drawings)
            .insert(
              DrawingsCompanion.insert(
                id: d,
                prompt: 'Sketch',
                modelRef: 'p/m',
                attachmentId: output,
                createdAt: i,
                request: Value(
                  jsonEncode({
                    'referenceIds': [picture],
                  }),
                ),
              ),
            );
      }
      expect((await store.metadata(picture))!.refCount, 2);
      AttachmentStore.startNewRun();
      // Retry takes the generation's lease, and the recount runs under it.
      expect(
        await store.saveReference(bytes: reference, mime: 'image/png'),
        picture,
      );
      await store.recountReferences();
      await store.decRef(picture);
      expect((await store.metadata(picture))!.refCount, 2);
      // Deleting d1 gives back its reference; d2 still has the picture.
      await (db.delete(db.drawings)..where((d) => d.id.equals('d1'))).go();
      await store.decRef(picture);
      expect(await store.bytesOf(picture), reference);
    });

    test('an earlier run\'s row this run never touched is still reclaimed, '
        'and an over-count still lowered', () async {
      final db = database();
      final store = AttachmentStore(db);
      final orphan = await store.save(bytes: photo, mime: 'image/png');
      final owned = await store.save(
        bytes: Uint8List.fromList([4]),
        mime: 'image/png',
      );
      await request(db, owned);
      await store.incRef(owned);
      await store.incRef(owned);
      AttachmentStore.startNewRun();
      expect(await store.recountReferences(), 1);
      expect(await store.metadata(orphan), isNull);
      expect((await store.metadata(owned))!.refCount, 1);
    });
  });

  group('REG-303 line 4: Workshop Undo provenance of the wrong type', () {
    const valid = <String, Object?>{
      'type': 'agent',
      'id': 'a',
      'at': 5,
      'before': {
        'format': AgentSchema.agentFormat,
        'agent': {
          'id': 'a',
          'identity': {'name': 'Coach'},
          'instructions': 'Be kind.',
        },
      },
      'saved': 6,
    };
    const variants = <(String, Object?)>[
      ('beforeProposalId', 7),
      ('savedContent', ['x']),
      ('savedContent', {'agent:a': 'x'}),
      ('createdSkills', 'sk1'),
      ('savedSkills', ['x']),
      ('savedSkills', {'s': 'x'}),
      ('skillUsers', ['x']),
      ('skillUsers', {'s': 'x'}),
      (
        'skillUsers',
        {
          's': [1],
        },
      ),
    ];

    for (final (field, value) in variants) {
      test('$field: ${jsonEncode(value)} is dropped, the rest kept', () {
        final change = AppliedChange.fromJson({...valid, field: value});
        expect(change, isNotNull);
        final json = jsonDecode(jsonEncode(change!.toJson())) as Map;
        expect(json['type'], 'agent');
        expect(json['id'], 'a');
        expect(json['at'], 5);
        // The fields of Buddy's own revert are read past since the owner's
        // UNDO-AI A2 (2026-11-20), whatever their type.
        expect(json.containsKey('saved'), isFalse);
        expect(json['before'], valid['before']);
        expect(change.createdSkillIds, isEmpty);
        expect(change.savedContent, isEmpty);
      });
    }

    test('a well-formed record reads as written, the revert\'s fields '
        'read past', () {
      final change = AppliedChange.fromJson({
        ...valid,
        'createdSkills': ['sk1'],
        'savedSkills': {'sk1': 3},
        'skillUsers': {
          'sk1': ['a'],
        },
        'savedContent': {
          'agent:a': {'x': 1},
        },
        'beforeProposalId': 'p0',
        'beforeRoundUndone': true,
      })!;
      expect(change.createdSkillIds, ['sk1']);
      expect(change.skillUsers, {
        'sk1': ['a'],
      });
      expect(change.savedContent, {
        'agent:a': {'x': 1},
      });
      expect(
        change.toJson().keys,
        everyElement(
          isIn([
            'type',
            'id',
            'before',
            'createdSkills',
            'at',
            'skillUsers',
            'savedContent',
          ]),
        ),
      );
    });

    ConfigService config(ProviderContainer c) => ConfigService(
      c.read(providerRepoProvider),
      c.read(sessionRepoProvider),
      c.read(drawingsRepoProvider),
      c.read(attachmentStoreProvider),
      null,
      c.read(settingsRepoProvider),
      null,
      null,
      null,
      c.read(agentRepoProvider),
    );

    for (final mode in [ImportMode.merge, ImportMode.replace]) {
      for (final (field, value) in [
        ...variants,
        // Beside well-formed skill maps, which the restore moves to the
        // restored skills' ids by it.
        ('createdSkills+maps', 'sk1'),
      ]) {
        test('${mode.name}: a backup with $field ${jsonEncode(value)} '
            'restores its Workshop session', () async {
          final db = database();
          final c = ProviderContainer(
            overrides: [appDatabaseProvider.overrideWithValue(db)],
          );
          containers.add(c);
          final proposal = {
            't': 'proposal',
            'id': 'p1',
            'summary': 'Kinder',
            'state': 'applied',
            'document': {
              'format': AgentSchema.agentFormat,
              'agent': {
                'id': 'a',
                'identity': {'name': 'Coach'},
                'instructions': 'Be kinder.',
              },
            },
            'applied': {
              ...valid,
              if (field == 'createdSkills+maps') ...{
                'createdSkills': value,
                'savedSkills': {'s': 2},
                'skillUsers': {
                  's': ['a'],
                },
                'savedContent': {
                  'skill:s': {'name': 'Drills'},
                },
              } else
                field: value,
            },
          };
          final payload = {
            'sessions': [
              {
                'id': 'w1',
                'title': 'Tune',
                'createdAt': 1,
                'updatedAt': 1,
                'kind': 'workshop',
                'messages': [
                  {
                    'id': 'u1',
                    'role': 'user',
                    'createdAt': 1,
                    'parts': [
                      {'t': 'text', 'text': 'Make it kinder'},
                    ],
                  },
                  {
                    'id': 'r1',
                    'role': 'assistant',
                    'createdAt': 2,
                    'parts': [
                      {'t': 'text', 'text': 'Done.'},
                      proposal,
                    ],
                    'versions': [
                      {
                        'text': 'Done.',
                        'proposals': [proposal],
                      },
                    ],
                  },
                ],
              },
            ],
          };
          final result = await restoreFixture(
            config(c),
            db,
            jsonEncode({
              'version': ConfigService.exportVersion,
              'payload': payload,
            }),
            mode: mode,
            resolveDestinations: approveBackupDestinations,
          );
          expect(result.sessionsNew, 1);
          final reply =
              (await c.read(sessionRepoProvider).messagesFor('w1')).last;
          final proposals = [
            ...reply.message.parts.whereType<ProposalPart>(),
            ...reply.versions!.single.proposals,
          ];
          // The reply's and its version's: counted first, so a restore that
          // dropped them can't pass on an empty loop.
          expect(proposals, hasLength(2));
          for (final p in proposals) {
            expect(p.state, ProposalState.applied);
            expect(p.applied?.targetId, 'a');
            expect(p.applied?.created, isFalse);
            if (field == 'createdSkills+maps') {
              expect(p.applied?.createdSkillIds, isEmpty);
              expect(p.applied?.savedContent.keys, ['skill:s']);
            }
          }
        });
      }
    }

    // Dropped, a `before` would read as an Apply that created the agent, and
    // Undo would delete it with its versions: the record is refused instead.
    const befores = <Object?>[
      'x',
      5,
      true,
      ['y'],
      null,
    ];
    for (final value in befores) {
      test('before: ${jsonEncode(value)} refuses the whole record', () {
        expect(AppliedChange.fromJson({...valid, 'before': value}), isNull);
      });
    }

    test('a record with no before is an Apply that created the item', () {
      final change = AppliedChange.fromJson({...valid}..remove('before'));
      expect(change?.created, isTrue);
    });

    for (final mode in [ImportMode.merge, ImportMode.replace]) {
      test(
        '${mode.name}: a backup whose record has before: "x" restores the '
        'session with the record refused, so Undo has nothing to delete',
        () async {
          final db = database();
          final c = ProviderContainer(
            overrides: [appDatabaseProvider.overrideWithValue(db)],
          );
          containers.add(c);
          final proposal = {
            't': 'proposal',
            'id': 'p1',
            'summary': 'Kinder',
            'state': 'applied',
            'document': {
              'format': AgentSchema.agentFormat,
              'agent': {
                'id': 'a',
                'identity': {'name': 'Coach'},
                'instructions': 'Be kinder.',
              },
            },
            'applied': {...valid, 'before': 'x'},
          };
          final result = await restoreFixture(
            config(c),
            db,
            jsonEncode({
              'version': ConfigService.exportVersion,
              'payload': {
                'sessions': [
                  {
                    'id': 'w1',
                    'title': 'Tune',
                    'createdAt': 1,
                    'updatedAt': 1,
                    'kind': 'workshop',
                    'messages': [
                      {
                        'id': 'u1',
                        'role': 'user',
                        'createdAt': 1,
                        'parts': [
                          {'t': 'text', 'text': 'Make it kinder'},
                        ],
                      },
                      {
                        'id': 'r1',
                        'role': 'assistant',
                        'createdAt': 2,
                        'parts': [
                          {'t': 'text', 'text': 'Done.'},
                          proposal,
                        ],
                        'versions': [
                          {
                            'text': 'Done.',
                            'proposals': [proposal],
                          },
                        ],
                      },
                    ],
                  },
                ],
              },
            }),
            mode: mode,
            resolveDestinations: approveBackupDestinations,
          );
          expect(result.sessionsNew, 1);
          final reply =
              (await c.read(sessionRepoProvider).messagesFor('w1')).last;
          final proposals = [
            ...reply.message.parts.whereType<ProposalPart>(),
            ...reply.versions!.single.proposals,
          ];
          expect(proposals, hasLength(2));
          for (final p in proposals) {
            expect(p.state, ProposalState.applied);
            expect(p.applied, isNull);
          }
        },
      );
    }
  });
}
