import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart'
    show AppDatabase, MessagesCompanion;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart';

const _passphrase = 'Tr0ubad0ur&3';

/// Round 87: the owner's Undo answers (2026-11-20, UNDO-AI A2, UNDO-AI.2 A).
/// Apply records keep only what Undo tells the helper; records an older
/// build wrote for Buddy's own revert still restore, their extra fields
/// unread; an Undo request's records follow a Merge's skill ids as a
/// proposal's do, and a deletion proposal keeps the id it names.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory root;
  late PathProviderPlatform previousPaths;
  final dbs = <AppDatabase>[];
  final containers = <ProviderContainer>[];

  setUp(() async {
    root = await Directory.systemTemp.createTemp('r87-data-');
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TempPaths(root.path);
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

  (ProviderContainer, AppDatabase) device() {
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    dbs.add(db);
    containers.add(c);
    return (c, db);
  }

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

  Future<File> backupOf(ProviderContainer c) async {
    final plan = await config(
      c,
    ).prepareBackup(const BackupSelection(chatIds: null));
    final backup = File('${root.path}/backup.bbk');
    await BackupV3.write(
      backup,
      passphrase: _passphrase,
      header: plan.header,
      entries: Stream.fromIterable(plan.entries),
      secrets: plan.secrets,
      iterations: 100000,
    );
    return backup;
  }

  Map<String, Object?> skillDoc(String id, String text) => {
    'format': AgentSchema.skillFormat,
    'id': id,
    'name': 'Cite sources',
    'instructions': text,
  };

  /// Session w1: a request, a reply whose proposal edited skill X and was
  /// applied, Undo's request for it, and the helper's reply proposing to
  /// delete X; the Apply record as an older build wrote it, with the
  /// fields of Buddy's own revert.
  Future<void> session(ProviderContainer c, AppDatabase db) async {
    final sessions = c.read(sessionRepoProvider);
    await sessions.upsertSession(
      const SessionRow(
        id: 'w1',
        title: 'Tune',
        createdAt: 1,
        updatedAt: 1,
        kind: SessionKind.workshop,
      ),
    );
    final applied = ProposalPart(
      id: 'p1',
      summary: 'Skill',
      state: ProposalState.applied,
      document: skillDoc('X', 'After'),
      applied: AppliedChange(
        targetType: 'skill',
        targetId: 'X',
        before: skillDoc('X', 'Before'),
        at: 1,
        savedContent: {'skill:X': skillDoc('X', 'After')},
      ),
    );
    final undo = jsonEncode([
      {
        'type': 'skill',
        'id': 'X',
        'name': 'Cite sources',
        'action': 'edited',
        'earlier': skillDoc('X', 'Before'),
        'changedSince': <String>[],
        'usedBy': <String>[],
      },
    ]);
    for (final (i, m) in [
      const Message(role: Role.user, parts: [TextPart('Tune it')]),
      Message(role: Role.assistant, parts: [const TextPart('Done.'), applied]),
      Message(
        role: Role.user,
        parts: [const TextPart(''), TextPart('$kWorkshopUndoMarker$undo')],
      ),
      const Message(
        role: Role.assistant,
        parts: [
          TextPart('Deleting.'),
          ProposalPart(
            id: 'p2',
            summary: 'Delete',
            document: {
              'format': ProposalPart.deletionFormat,
              'type': 'skill',
              'id': 'X',
              'name': 'Cite sources',
            },
          ),
        ],
      ),
    ].indexed) {
      await sessions.insertMessage(
        StoredMessage(id: 'm$i', sessionId: 'w1', createdAt: i, message: m),
      );
    }
    // As a build before 2026-11-20 stored the record.
    final row = await (db.select(
      db.messages,
    )..where((t) => t.id.equals('m1'))).getSingle();
    final parts = jsonDecode(row.parts) as List;
    for (final p in parts.cast<Map<String, dynamic>>()) {
      if (p['applied'] case final Map<String, dynamic> a) {
        a
          ..['targetBefore'] = '{"type":"skill","id":"X"}'
          ..['saved'] = 2
          ..['savedSkills'] = {'X': 2}
          ..['skillUsers'] = {
            'X': ['a'],
          }
          ..['beforeProposalId'] = 'p0'
          ..['beforeRoundUndone'] = true;
      }
    }
    await (db.update(db.messages)..where((t) => t.id.equals('m1'))).write(
      MessagesCompanion(parts: Value(jsonEncode(parts))),
    );
  }

  test('a record has only what Undo tells the helper', () {
    final change = AppliedChange.fromJson({
      'type': 'agent',
      'id': 'a',
      'at': 5,
      'before': {
        'format': AgentSchema.agentFormat,
        'agent': {'id': 'a'},
      },
      'createdSkills': ['s'],
      'savedContent': {
        'agent:a': {'x': 1},
      },
      'targetBefore': 't',
      'saved': 6,
      'savedSkills': {'s': 6},
      'skillUsers': {
        's': ['a'],
      },
      'beforeProposalId': 'p0',
      'beforeRoundUndone': true,
    })!;
    // The session's earlier target stays: it marks the page's own item.
    expect(change.toJson().keys.toSet(), {
      'type',
      'id',
      'before',
      'createdSkills',
      'targetBefore',
      'at',
      'skillUsers',
      'savedContent',
    });
  });

  for (final mode in [ImportMode.merge, ImportMode.replace]) {
    test('${mode.name}: an older record, Undo\'s request and a deletion '
        'restore, on the skill a Merge keeps', () async {
      final (source, sourceDb) = device();
      await source
          .read(agentRepoProvider)
          .upsertSkill(const Skill(id: 'X', name: 'Cite sources'));
      await session(source, sourceDb);
      final backup = await backupOf(source);
      final (dest, db) = device();
      await dest
          .read(agentRepoProvider)
          .upsertSkill(const Skill(id: 'Y', name: 'Cite sources'));
      await config(dest).importBackup(
        backup,
        _passphrase,
        db,
        mode: mode,
        resolveDestinations: approveBackupDestinations,
      );
      final id = (await dest.read(agentRepoProvider).allSkills()).single.id;
      final messages = await dest.read(sessionRepoProvider).messagesFor('w1');
      expect(messages, hasLength(4));
      final record = messages[1].message.parts
          .whereType<ProposalPart>()
          .single
          .applied!;
      expect(record.targetId, id);
      expect(record.before!['id'], id);
      expect(record.savedContent.keys, ['skill:$id']);
      final undo = messages[2].message.parts
          .whereType<TextPart>()
          .map((p) => p.text)
          .singleWhere((t) => t.startsWith(kWorkshopUndoMarker));
      final item =
          (jsonDecode(undo.substring(kWorkshopUndoMarker.length)) as List)
                  .single
              as Map;
      expect(item['id'], id);
      expect((item['earlier'] as Map)['id'], id);
      final deletion = messages[3].message.parts
          .whereType<ProposalPart>()
          .single;
      // A deletion keeps the id it names: a Merge never turns it on this
      // device's own skill (UNDO-AI.2 A).
      expect(deletion.deletion, (type: 'skill', id: 'X'));
    });
  }

  test('Merge: a deletion of a skill the round created keeps its id, never '
      'this device\'s own skill of that name', () async {
    final (source, _) = device();
    await source
        .read(agentRepoProvider)
        .upsertSkill(
          const Skill(id: 'S', name: 'Cards', instructions: 'Theirs.'),
        );
    final sessions = source.read(sessionRepoProvider);
    await sessions.upsertSession(
      const SessionRow(
        id: 'w1',
        title: 'Cards',
        createdAt: 1,
        updatedAt: 1,
        kind: SessionKind.workshop,
      ),
    );
    final doc = skillDoc('S', 'Theirs.')..['name'] = 'Cards';
    final undo = jsonEncode([
      {
        'type': 'skill',
        'id': 'S',
        'name': 'Cards',
        'action': 'created',
        'changedSince': <String>[],
        'usedBy': <String>[],
      },
    ]);
    for (final (i, m) in [
      const Message(role: Role.user, parts: [TextPart('Make cards')]),
      Message(
        role: Role.assistant,
        parts: [
          const TextPart('Made.'),
          ProposalPart(
            id: 'p1',
            summary: 'Cards',
            state: ProposalState.applied,
            document: doc,
            applied: AppliedChange(
              targetType: 'skill',
              targetId: 'S',
              at: 1,
              savedContent: {'skill:S': doc},
            ),
          ),
        ],
      ),
      Message(
        role: Role.user,
        parts: [const TextPart(''), TextPart('$kWorkshopUndoMarker$undo')],
      ),
      const Message(
        role: Role.assistant,
        parts: [
          TextPart('Deleting.'),
          ProposalPart(
            id: 'p2',
            summary: 'Delete',
            document: {
              'format': ProposalPart.deletionFormat,
              'type': 'skill',
              'id': 'S',
              'name': 'Cards',
            },
          ),
        ],
      ),
    ].indexed) {
      await sessions.insertMessage(
        StoredMessage(id: 'm$i', sessionId: 'w1', createdAt: i, message: m),
      );
    }
    final backup = await backupOf(source);
    final (dest, db) = device();
    await dest
        .read(agentRepoProvider)
        .upsertSkill(
          const Skill(id: 'Y', name: 'Cards', instructions: 'Mine.'),
        );
    await config(dest).importBackup(
      backup,
      _passphrase,
      db,
      mode: ImportMode.merge,
      resolveDestinations: approveBackupDestinations,
    );
    final messages = await dest.read(sessionRepoProvider).messagesFor('w1');
    final record = messages[1].message.parts
        .whereType<ProposalPart>()
        .single
        .applied!;
    expect(record.targetId, 'S');
    final deletion = messages[3].message.parts.whereType<ProposalPart>().single;
    expect(deletion.deletion, (type: 'skill', id: 'S'));
    final skills = await dest.read(agentRepoProvider).allSkills();
    expect([
      for (final s in skills) '${s.id}:${s.instructions}',
    ], contains('Y:Mine.'));
  });

  test('Merge: an Apply\'s skill users keep a skill it created and move a '
      'skill it linked to the one the Merge keeps', () async {
    final (source, _) = device();
    final repo = source.read(agentRepoProvider);
    await repo.upsertSkill(const Skill(id: 'C', name: 'Cards'));
    await repo.upsertSkill(const Skill(id: 'X', name: 'Cite sources'));
    final sessions = source.read(sessionRepoProvider);
    await sessions.upsertSession(
      const SessionRow(
        id: 'w1',
        title: 'Tutor',
        createdAt: 1,
        updatedAt: 1,
        kind: SessionKind.workshop,
      ),
    );
    final record = AppliedChange.fromJson({
      'type': 'agent',
      'id': 'a',
      'at': 1,
      'before': {
        'format': AgentSchema.agentFormat,
        'agent': {
          'id': 'a',
          'skills': [
            {'ref': 'X'},
          ],
        },
      },
      'createdSkills': ['C'],
      'skillUsers': {
        'C': ['a'],
        'X': ['a'],
      },
    })!;
    await sessions.insertMessage(
      const StoredMessage(
        id: 'm0',
        sessionId: 'w1',
        createdAt: 0,
        message: Message(role: Role.user, parts: [TextPart('Tutor')]),
      ),
    );
    await sessions.insertMessage(
      StoredMessage(
        id: 'm1',
        sessionId: 'w1',
        createdAt: 1,
        message: Message(
          role: Role.assistant,
          parts: [
            const TextPart('Done.'),
            ProposalPart(
              id: 'p1',
              summary: 'Tutor',
              state: ProposalState.applied,
              document: const {
                'format': AgentSchema.agentFormat,
                'agent': {'id': 'a'},
              },
              applied: record,
            ),
          ],
        ),
      ),
    );
    final backup = await backupOf(source);
    final (dest, db) = device();
    await dest
        .read(agentRepoProvider)
        .upsertSkill(const Skill(id: 'C2', name: 'Cards'));
    await dest
        .read(agentRepoProvider)
        .upsertSkill(const Skill(id: 'Y', name: 'Cite sources'));
    await config(dest).importBackup(
      backup,
      _passphrase,
      db,
      mode: ImportMode.merge,
      resolveDestinations: approveBackupDestinations,
    );
    final messages = await dest.read(sessionRepoProvider).messagesFor('w1');
    final restored = messages[1].message.parts
        .whereType<ProposalPart>()
        .single
        .applied!;
    expect(restored.createdSkillIds, ['C']);
    expect(restored.skillUsers, {
      'C': ['a'],
      'Y': ['a'],
    });
  });

  test('Merge: hand-made Undo records and deletion documents of the wrong '
      'shape restore without error', () async {
    final (source, _) = device();
    await source
        .read(agentRepoProvider)
        .upsertSkill(const Skill(id: 'X', name: 'Cite sources'));
    final sessions = source.read(sessionRepoProvider);
    await sessions.upsertSession(
      const SessionRow(
        id: 'w1',
        title: 'Bad',
        createdAt: 1,
        updatedAt: 1,
        kind: SessionKind.workshop,
      ),
    );
    final bad = [
      '$kWorkshopUndoMarker{not json',
      '$kWorkshopUndoMarker{"a":1}',
      '$kWorkshopUndoMarker[1,"x",null]',
      '$kWorkshopUndoMarker[{"type":"skill","id":5,"earlier":5,"afterApply":"x"}]',
      '$kWorkshopUndoMarker[{"type":"agent","id":"a","earlier":{"format":"buddy.agent/1","agent":{"settings":5,"skills":"x","deletedSkill":5}}}]',
      '$kWorkshopUndoMarker[{"type":"skill","id":"X","action":"edited","earlier":{"format":"buddy.agent/2","agent":{"skills":[5,{"ref":5},{"ref":"X"}]}}}]',
    ];
    var i = 0;
    for (final text in bad) {
      await sessions.insertMessage(
        StoredMessage(
          id: 'm${i++}',
          sessionId: 'w1',
          createdAt: i,
          message: Message(
            role: Role.user,
            parts: [const TextPart(''), TextPart(text)],
          ),
        ),
      );
      await sessions.insertMessage(
        StoredMessage(
          id: 'm${i++}',
          sessionId: 'w1',
          createdAt: i,
          message: const Message(
            role: Role.assistant,
            parts: [
              TextPart('Deleting.'),
              ProposalPart(
                id: 'pd',
                summary: 'Delete',
                document: {
                  'format': ProposalPart.deletionFormat,
                  'type': 'skill',
                  'id': 5,
                },
              ),
            ],
          ),
        ),
      );
    }
    final backup = await backupOf(source);
    final (dest, db) = device();
    await dest
        .read(agentRepoProvider)
        .upsertSkill(const Skill(id: 'Y', name: 'Cite sources'));
    await config(dest).importBackup(
      backup,
      _passphrase,
      db,
      mode: ImportMode.merge,
      resolveDestinations: approveBackupDestinations,
    );
    final messages = await dest.read(sessionRepoProvider).messagesFor('w1');
    expect(messages, hasLength(bad.length * 2));
  });
}

class _TempPaths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _TempPaths(this._dir);
  final String _dir;
  @override
  Future<String?> getApplicationSupportPath() async => _dir;
}
