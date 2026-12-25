import 'dart:io';

import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart';

const _passphrase = 'Tr0ubad0ur&3';

/// Round 78: REG-280. A Merge keeps a Workshop session as it is when only
/// its retried reply's proposals differ (their state, or skill refs a
/// restore moved to this device's own skill): they are Workshop state, not
/// a different conversation.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory root;
  late PathProviderPlatform previousPaths;
  final dbs = <AppDatabase>[];
  final containers = <ProviderContainer>[];

  setUp(() async {
    root = await Directory.systemTemp.createTemp('r78-data-');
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

  /// A Buddy with its own database.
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

  Future<void> merge(ProviderContainer c, AppDatabase db, File backup) =>
      config(c).importBackup(
        backup,
        _passphrase,
        db,
        mode: ImportMode.merge,
        resolveDestinations: approveBackupDestinations,
      );

  /// A new agent with skill [skillId], proposed in [state].
  ProposalPart proposal(ProposalState state, String skillId) => ProposalPart(
    id: 'p1',
    summary: 'Tutor',
    state: state,
    document: {
      'format': AgentSchema.agentFormat,
      'agent': {
        'identity': {'name': 'Tutor'},
        'skills': [
          {'ref': skillId},
        ],
      },
    },
  );

  /// Workshop session w1: a request and a retried reply whose two versions
  /// propose [p], stored as the Workshop stores them (every version's
  /// proposals in its version, the shown one's in the parts too).
  Future<void> saveSession(ProviderContainer c, ProposalPart p) async {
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
    await sessions.insertMessage(
      const StoredMessage(
        id: 'u1',
        sessionId: 'w1',
        createdAt: 1,
        message: Message(role: Role.user, parts: [TextPart('Make a tutor')]),
      ),
    );
    await sessions.insertMessage(
      StoredMessage(
        id: 'a1',
        sessionId: 'w1',
        createdAt: 2,
        selectedVersion: 1,
        versions: [
          StoredMessageVersion(text: 'First.', proposals: [p]),
          StoredMessageVersion(text: 'Second.', proposals: [p]),
        ],
        message: Message(
          role: Role.assistant,
          parts: [const TextPart('Second.'), p],
        ),
      ),
    );
  }

  Future<List<String>> workshopTitles(ProviderContainer c) async => [
    for (final s
        in await c
            .read(sessionRepoProvider)
            .allSessions(kind: SessionKind.workshop))
      s.title,
  ];

  for (final mode in [ImportMode.merge, ImportMode.replace]) {
    test('R79 changed-skill metadata backup ${mode.name}', () async {
      final (source, _) = device();
      await source
          .read(agentRepoProvider)
          .upsertSkill(const Skill(id: 'X', name: 'Cite sources'));
      final change = AppliedChange.fromJson({
        'type': 'skill',
        'id': 'X',
        'at': 1,
        'before': {
          'format': AgentSchema.skillFormat,
          'id': 'X',
          'name': 'Cite sources',
          'instructions': 'Before',
        },
        'saved': 2,
        'savedSkills': {'X': 2},
        'skillUsers': {
          'X': ['a'],
        },
      })!;
      await saveSession(
        source,
        ProposalPart(
          id: 'p1',
          summary: 'Skill',
          state: ProposalState.applied,
          document: {
            'format': AgentSchema.skillFormat,
            'id': 'X',
            'name': 'Cite sources',
            'instructions': 'After',
          },
          applied: change,
        ),
      );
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
      final skills = await dest.read(agentRepoProvider).allSkills();
      final id = skills.single.id;
      final messages = await dest.read(sessionRepoProvider).messagesFor('w1');
      final restored = messages.last.versions!.first.proposals.single.applied!
          .toJson();
      expect(restored['id'], id);
      // Its timestamps served Buddy's own revert, gone with the owner's
      // UNDO-AI A2 (2026-11-20): read past, not kept. Its skill links stay:
      // a skill linked since is a change Undo names (UNDO-AI.2 A).
      expect(restored.keys, isNot(contains('saved')));
      expect(restored.keys, isNot(contains('savedSkills')));
      expect(restored['skillUsers'], {
        id: ['a'],
      });
      expect((restored['before'] as Map)['id'], id);
    });
  }
  for (final state in [ProposalState.discarded, ProposalState.applied]) {
    test('same device: a proposal ${state.name} after the backup leaves one '
        'session', () async {
      final (c, db) = device();
      await c
          .read(agentRepoProvider)
          .upsertSkill(const Skill(id: 'X', name: 'Cite sources'));
      await saveSession(c, proposal(ProposalState.open, 'X'));
      final backup = await backupOf(c);
      await saveSession(c, proposal(state, 'X'));

      await merge(c, db, backup);
      expect(await workshopTitles(c), ['Tune']);
    });
  }

  test('another device with its own skill of that name: each repeat restore '
      'leaves one session', () async {
    final (a, _) = device();
    await a
        .read(agentRepoProvider)
        .upsertSkill(const Skill(id: 'X', name: 'Cite sources'));
    await saveSession(a, proposal(ProposalState.open, 'X'));
    final backup = await backupOf(a);

    final (b, dbB) = device();
    await b
        .read(agentRepoProvider)
        .upsertSkill(const Skill(id: 'mine', name: 'Cite sources'));
    for (var i = 0; i < 3; i++) {
      await merge(b, dbB, backup);
      expect(await workshopTitles(b), ['Tune'], reason: 'restore ${i + 1}');
    }
  });

  test('a different conversation in the versions still forks', () async {
    final (c, db) = device();
    await saveSession(c, proposal(ProposalState.open, 'X'));
    final backup = await backupOf(c);
    final sessions = c.read(sessionRepoProvider);
    final p = proposal(ProposalState.open, 'X');
    await sessions.insertMessage(
      StoredMessage(
        id: 'a1',
        sessionId: 'w1',
        createdAt: 2,
        selectedVersion: 1,
        versions: [
          StoredMessageVersion(text: 'First, edited here.', proposals: [p]),
          StoredMessageVersion(text: 'Second.', proposals: [p]),
        ],
        message: Message(
          role: Role.assistant,
          parts: [const TextPart('Second.'), p],
        ),
      ),
    );

    await merge(c, db, backup);
    expect(
      await workshopTitles(c),
      unorderedEquals(['Tune', 'Tune (imported)']),
    );
  });
}

class _TempPaths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _TempPaths(this._dir);
  final String _dir;
  @override
  Future<String?> getApplicationSupportPath() async => _dir;
}
