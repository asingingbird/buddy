import 'dart:async';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/services/agents/agent_backup.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'support/backup_consent.dart';

/// Agents, skills and Workshop sessions travel in a backup (design §8): the
/// `agents` section with the settings, Workshop sessions with chat history.
/// A merge asks about skill name clashes; a replace asks nothing.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform previousPaths;
  const passphrase = 'Tr0ubad0ur&3';
  setUp(() async {
    root = await Directory.systemTemp.createTemp('agentbackup-');
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TempPaths(root.path);
  });
  tearDown(() async {
    PathProviderPlatform.instance = previousPaths;
    await root.delete(recursive: true);
  });

  ({AppDatabase db, AgentRepo agents, SessionRepo sessions, ConfigService c})
  make() {
    final db = AppDatabase(NativeDatabase.memory());
    final agents = AgentRepo(db);
    final sessions = SessionRepo(db);
    final c = ConfigService(
      ProviderRepo(db),
      sessions,
      DrawingsRepo(db),
      AttachmentStore(db),
      null,
      SettingsRepo(db),
      null,
      null,
      null,
      agents,
    );
    return (db: db, agents: agents, sessions: sessions, c: c);
  }

  Future<void> seed(AgentRepo repo) async {
    final loader = AgentLoader(repo);
    await loader.saveSkill(
      const Skill(id: 's1', name: 'Cite sources', instructions: 'Cite them.'),
    );
    await loader.saveAgent(
      const Agent(
        id: 'a1',
        name: 'Researcher',
        surface: AgentSurface.chat,
        systemPrompt: 'Research.',
        avatar: '🔎',
        settings: AgentSettings(tools: {'web': true}),
        skillIds: ['s1'],
      ),
    );
  }

  test('agents and skills round-trip; revisions do not travel', () async {
    final src = make();
    addTearDown(src.db.close);
    await seed(src.agents);
    await AgentLoader(src.agents).saveAgent(
      (await src.agents.byId('a1'))!.copyWith(systemPrompt: 'Research well.'),
    );
    final json = await src.c.exportConfig();
    expect(json, isNot(contains('agentRevisions')));

    final dst = make();
    addTearDown(dst.db.close);
    final r = await restoreFixture(
      dst.c,
      dst.db,
      json,
      resolveDestinations: approveBackupDestinations,
    );
    expect(r.agents, 1);
    expect(r.skills, 1);
    final a = (await dst.agents.byId('a1'))!;
    expect(a.name, 'Researcher');
    expect(a.avatar, '🔎');
    expect(a.systemPrompt, 'Research well.');
    expect(a.settings.tools, {'web': true});
    expect(a.skillIds, hasLength(1));
    expect(
      (await dst.agents.skillById(a.skillIds.single))!.name,
      'Cite sources',
    );
  });

  test(
    'skill changed during conflict consent is not silently overwritten',
    () async {
      final src = make();
      addTearDown(src.db.close);
      await seed(src.agents);
      final dst = make();
      addTearDown(dst.db.close);
      await AgentLoader(dst.agents).saveSkill(
        const Skill(id: 'mine', name: 'cite sources', instructions: 'Mine.'),
      );
      await expectLater(
        restoreFixture(
          dst.c,
          dst.db,
          await src.c.exportConfig(),
          resolveSkillConflicts: (conflicts) async {
            await AgentLoader(dst.agents).saveSkill(
              const Skill(
                id: 'mine',
                name: 'cite sources',
                instructions: 'Concurrent edit.',
              ),
            );
            return {conflicts.single.key: SkillConflictChoice.useImported};
          },
          resolveDestinations: approveBackupDestinations,
        ),
        throwsA(isA<StateError>()),
      );
      expect(
        (await dst.agents.skillById('mine'))!.instructions,
        'Concurrent edit.',
      );
      expect(await dst.agents.byId('a1'), isNull);
    },
  );

  test(
    'a merge asks once about a clashing skill and honours the answer',
    () async {
      final src = make();
      addTearDown(src.db.close);
      await seed(src.agents);
      final json = await src.c.exportConfig();

      final dst = make();
      addTearDown(dst.db.close);
      await AgentLoader(dst.agents).saveSkill(
        const Skill(id: 'mine', name: 'cite sources', instructions: 'Mine.'),
      );
      var asked = 0;
      final question = Completer<void>();
      // Registered outside the import's transaction zone.
      final unrelated = question.future.then(
        (_) => dst.db.customSelect('SELECT 1').get(),
      );
      await restoreFixture(
        dst.c,
        dst.db,
        json,
        resolveSkillConflicts: (conflicts) async {
          asked++;
          question.complete();
          expect(
            await unrelated.timeout(const Duration(seconds: 2)),
            hasLength(1),
          );
          expect(conflicts.single.mine.id, 'mine');
          return {conflicts.single.key: SkillConflictChoice.keepMine};
        },
        resolveDestinations: approveBackupDestinations,
      );
      expect(asked, 1);
      expect((await dst.agents.skillById('mine'))!.instructions, 'Mine.');
      expect((await dst.agents.byId('a1'))!.skillIds, ['mine']);
      expect(await dst.agents.allSkills(), hasLength(1));

      await restoreFixture(
        dst.c,
        dst.db,
        json,
        resolveSkillConflicts: (c) async => {
          c.single.key: SkillConflictChoice.useImported,
        },
        resolveDestinations: approveBackupDestinations,
      );
      expect((await dst.agents.skillById('mine'))!.instructions, 'Cite them.');
    },
  );

  test('a replace restores the backup as is and asks nothing', () async {
    final src = make();
    addTearDown(src.db.close);
    await seed(src.agents);
    final json = await src.c.exportConfig();

    final dst = make();
    addTearDown(dst.db.close);
    await AgentLoader(dst.agents).saveSkill(
      const Skill(id: 'mine', name: 'Cite sources', instructions: 'Mine.'),
    );
    await AgentLoader(dst.agents).saveAgent(
      const Agent(id: 'old', name: 'Old', surface: AgentSurface.chat),
    );
    await restoreFixture(
      dst.c,
      dst.db,
      json,
      mode: ImportMode.replace,
      resolveSkillConflicts: (_) async => fail('replace must not ask'),
      resolveDestinations: approveBackupDestinations,
    );
    expect((await dst.agents.all()).map((a) => a.id), ['a1']);
    final skills = await dst.agents.allSkills();
    expect(skills.single.instructions, 'Cite them.');
  });

  test('a restored proposal points at the skill the merge kept', () async {
    final src = make();
    addTearDown(src.db.close);
    await seed(src.agents);
    final now = DateTime.now().millisecondsSinceEpoch;
    await src.sessions.upsertSession(
      SessionRow(
        id: 'w1',
        title: 'Tune',
        createdAt: now,
        updatedAt: now,
        kind: SessionKind.workshop,
      ),
    );
    await src.sessions.insertMessage(
      StoredMessage(
        id: 'm1',
        sessionId: 'w1',
        createdAt: now,
        message: const Message(
          role: Role.assistant,
          parts: [
            ProposalPart(
              id: 'p1',
              summary: 'agent',
              document: {
                'format': 'buddy.agent/1',
                'agent': {
                  'identity': {'name': 'Researcher'},
                  'skills': [
                    {'ref': 's1'},
                  ],
                },
              },
              baseSnapshot: {
                'format': 'buddy.agent/1',
                'agent': {
                  'identity': {'name': 'Researcher'},
                  'skills': [
                    {'ref': 's1'},
                  ],
                },
              },
            ),
            ProposalPart(
              id: 'p2',
              summary: 'skill',
              document: {
                'format': 'buddy.skill/1',
                'id': 's1',
                'name': 'Cite sources',
                'instructions': 'Cite better.',
              },
              baseVersion: 'saved-version',
              baseSnapshot: {
                'format': 'buddy.skill/1',
                'id': 's1',
                'name': 'Cite sources',
                'instructions': 'Cite them.',
                'knowledge': 'Original reference',
                'tools': ['web_search'],
              },
            ),
          ],
        ),
      ),
    );
    final plan = await src.c.prepareBackup(
      const BackupSelection(providers: false, chatIds: null),
    );
    final file = File('${root.path}/proposal.bbk');
    await src.c.exportBackup(file, plan, passphrase, iterations: 100000);

    final dst = make();
    addTearDown(dst.db.close);
    await AgentLoader(dst.agents).saveSkill(
      const Skill(id: 'mine', name: 'cite sources', instructions: 'Mine.'),
    );
    await dst.c.importBackup(
      file,
      passphrase,
      dst.db,
      resolveSkillConflicts: (c) async => {
        c.single.key: SkillConflictChoice.keepMine,
      },
      resolveDestinations: approveBackupDestinations,
    );
    final parts = (await dst.sessions.messagesFor(
      'w1',
    )).single.message.parts.whereType<ProposalPart>().toList();
    final agentDoc = parts.firstWhere((p) => p.id == 'p1').document;
    expect(((agentDoc['agent']! as Map)['skills'] as List).single, {
      'ref': 'mine',
    });
    expect(parts.firstWhere((p) => p.id == 'p2').document['id'], 'mine');
    expect(agentDoc['format'], AgentSchema.agentFormat);
    final agentBase = parts.firstWhere((p) => p.id == 'p1').baseSnapshot!;
    expect(((agentBase['agent'] as Map)['skills'] as List).single, {
      'ref': 'mine',
    });
    final skillPart = parts.firstWhere((p) => p.id == 'p2');
    expect(skillPart.document['format'], AgentSchema.skillFormat);
    expect(skillPart.baseVersion, 'saved-version');
    expect(skillPart.baseSnapshot!['id'], 'mine');
    expect(
      skillPart.baseSnapshot!['instructions'],
      'Cite them.\n\n### Reference\nOriginal reference',
    );
    expect(skillPart.baseSnapshot!, isNot(contains('tools')));
  });

  // REG-267 line 18: what an Apply changed travels with its proposal, its
  // skill refs moved to the skill the merge kept, in every version, except
  // a skill the Apply created: that merged id is the user's own skill.
  test('a restored applied proposal takes back to the skill the merge kept, '
      'and never names the user\'s skill as one the Apply created', () async {
    final src = make();
    addTearDown(src.db.close);
    await seed(src.agents);
    final now = DateTime.now().millisecondsSinceEpoch;
    await src.sessions.upsertSession(
      SessionRow(
        id: 'w1',
        title: 'Tune',
        createdAt: now,
        updatedAt: now,
        kind: SessionKind.workshop,
      ),
    );
    ProposalPart applied(String id, AppliedChange change) => ProposalPart(
      id: id,
      summary: id,
      state: ProposalState.applied,
      document: const {
        'format': AgentSchema.agentFormat,
        'agent': {
          'id': 'a1',
          'identity': {'name': 'Researcher'},
        },
      },
      applied: change,
    );
    final edit = applied(
      'p1',
      const AppliedChange(
        targetType: 'agent',
        targetId: 'a1',
        before: {
          'format': AgentSchema.agentFormat,
          'agent': {
            'id': 'a1',
            'identity': {'name': 'Researcher'},
            'skills': [
              {'ref': 's1'},
            ],
          },
        },
        createdSkillIds: ['s1'],
        targetBefore: '{"type":"skill","id":"s1"}',
        at: 1,
      ),
    );
    final skillEdit = applied(
      'p2',
      const AppliedChange(
        targetType: 'skill',
        targetId: 's1',
        before: {
          'format': AgentSchema.skillFormat,
          'id': 's1',
          'name': 'Cite sources',
          'instructions': 'Cite them.',
        },
        at: 2,
      ),
    );
    final skillMade = applied(
      'p3',
      const AppliedChange(targetType: 'skill', targetId: 's1', at: 3),
    );
    await src.sessions.insertMessage(
      StoredMessage(
        id: 'm1',
        sessionId: 'w1',
        createdAt: now,
        versions: [
          StoredMessageVersion(text: 'one', proposals: [edit, skillEdit]),
          StoredMessageVersion(text: 'two', proposals: [skillMade]),
        ],
        selectedVersion: 1,
        message: Message(role: Role.assistant, parts: [skillMade]),
      ),
    );
    final plan = await src.c.prepareBackup(
      const BackupSelection(providers: false, chatIds: null),
    );
    final file = File('${root.path}/applied.bbk');
    await src.c.exportBackup(file, plan, passphrase, iterations: 100000);

    final dst = make();
    addTearDown(dst.db.close);
    await AgentLoader(dst.agents).saveSkill(
      const Skill(id: 'mine', name: 'cite sources', instructions: 'Mine.'),
    );
    await dst.c.importBackup(
      file,
      passphrase,
      dst.db,
      resolveSkillConflicts: (c) async => {
        c.single.key: SkillConflictChoice.keepMine,
      },
      resolveDestinations: approveBackupDestinations,
    );
    final stored = (await dst.sessions.messagesFor('w1')).single;
    final proposals = {
      for (final v in stored.versions!)
        for (final p in v.proposals) p.id: p.applied!,
    };
    final agent = proposals['p1']!;
    expect(((agent.before!['agent']! as Map)['skills'] as List).single, {
      'ref': 'mine',
    });
    expect(agent.createdSkillIds, ['s1']);
    expect(agent.targetBefore, '{"type":"skill","id":"mine"}');
    expect(
      (proposals['p2']!.targetId, proposals['p2']!.before!['id']),
      ('mine', 'mine'),
    );
    expect(proposals['p3']!.targetId, 's1', reason: 'created: not the user\'s');
    final shown = stored.message.parts.whereType<ProposalPart>().single;
    expect(shown.applied!.targetId, 's1');
  });

  // AGT-59 line 15: a backup from an older build may hold a skill whose
  // name the loader now refuses (a tab, AGT-49.2). The restore keeps it as
  // it is, with a revision of the library skill it replaces.
  test('a backup skill the loader refuses is restored as it is; the one it '
      'replaces is kept as a revision', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = AgentRepo(db);
    // As an older build saved it, before the rule.
    await repo.upsertSkill(
      const Skill(id: 'old', name: 'Old\tnotes', instructions: 'Mine.'),
    );
    Map<String, Object?> skill(String id, String name, String text) => {
      'id': id,
      'format': AgentSchema.skillFormat,
      'name': name,
      'description': '',
      'instructions': text,
    };
    final backup = AgentBackup.parse({
      'skills': [
        skill('tabbed', 'Tab\tname', 'New one.'),
        skill('old', 'Old\tnotes', 'Theirs.'),
      ],
    })!;
    await backup.restoreMapped(
      repo,
      replace: false,
      choices: {'old\tnotes': SkillConflictChoice.useImported},
    );
    final skills = {for (final s in await repo.allSkills()) s.name: s};
    expect(skills.keys.toSet(), {'Tab\tname', 'Old\tnotes'});
    expect(skills['Tab\tname']!.instructions, 'New one.');
    expect(skills['Old\tnotes']!.id, 'old');
    expect(skills['Old\tnotes']!.instructions, 'Theirs.');
    final revisions = await repo.revisionsFor('skill', 'old');
    expect(revisions, hasLength(1));
    expect(revisions.single.snapshot, contains('Mine.'));
  });

  test('Workshop sessions travel with history and stay Workshop', () async {
    final src = make();
    addTearDown(src.db.close);
    final now = DateTime.now().millisecondsSinceEpoch;
    await src.sessions.upsertSession(
      SessionRow(
        id: 'w1',
        title: 'Make a tutor',
        createdAt: now,
        updatedAt: now,
        kind: SessionKind.workshop,
        target: '{"type":"agent","id":"a1"}',
      ),
    );
    await src.sessions.upsertSession(
      SessionRow(id: 'c1', title: 'Chat', createdAt: now, updatedAt: now),
    );
    final plan = await src.c.prepareBackup(
      const BackupSelection(providers: false, chatIds: null),
    );
    expect(plan.entries.where((e) => e.kind == 'chat'), hasLength(2));
    final file = File('${root.path}/workshop.bbk');
    await src.c.exportBackup(file, plan, passphrase, iterations: 100000);

    final dst = make();
    addTearDown(dst.db.close);
    final result = await dst.c.importBackup(
      file,
      passphrase,
      dst.db,
      resolveDestinations: approveBackupDestinations,
    );
    expect(result.sessionsNew, 2);
    final workshop = await dst.sessions.allSessions(kind: SessionKind.workshop);
    expect(workshop.single.id, 'w1');
    expect(workshop.single.target, contains('a1'));
    final chats = await dst.sessions.allSessions();
    expect(chats.single.id, 'c1', reason: 'chat history never lists Workshop');
  });
}

class _TempPaths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _TempPaths(this._dir);
  final String _dir;
  @override
  Future<String?> getApplicationSupportPath() async => _dir;
}
