import 'dart:convert';

import 'package:buddy/data/db/database.dart' as db show AppDatabase;
import 'package:buddy/data/db/database.dart'
    show AgentsCompanion, SkillsCompanion;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/features/agents/agent_sharing.dart';
import 'package:buddy/services/agents/agent_backup.dart';
import 'package:buddy/services/agents/agent_checker.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// AGT-58: a time at (or past) the furthest a DateTime reaches, from a shared
/// file, a backup or an older build's row, never stops a save or a read of
/// the agent and skill library.
void main() {
  // The furthest a DateTime reaches from the epoch, in milliseconds.
  const limit = 8640000000000000;
  late db.AppDatabase database;
  late AgentRepo repo;
  late AgentLoader loader;

  setUp(() {
    database = db.AppDatabase(NativeDatabase.memory());
    repo = AgentRepo(database);
    loader = AgentLoader(repo);
  });
  tearDown(() => database.close());

  DateTime at(int ms) => DateTime.fromMillisecondsSinceEpoch(ms);

  /// Whether [t] is a time this test run stamped (between [from] and now).
  Matcher stampedSince(DateTime from) => predicate<DateTime?>(
    (t) =>
        t != null &&
        !t.isBefore(from.subtract(const Duration(seconds: 1))) &&
        !t.isAfter(DateTime.now().add(const Duration(seconds: 1))),
    'a time stamped by this run',
  );

  Map<String, Object?> shared(Map<String, Object?> json) =>
      AgentImportDocument.parse(
        jsonEncode(json),
        fileName: 'shared.bs',
      ).document;

  Future<Agent> importAgent(
    Map<String, Object?> inlineSkill, {
    Map<String, SkillConflictChoice> conflicts = const {},
  }) => loader.applyAgentDocument(
    shared({
      'format': 'buddy.agent/2',
      'agent': {
        'identity': {'name': 'Coach'},
        'instructions': 'Coach me.',
        'skills': [
          {'new': inlineSkill},
        ],
      },
    }),
    source: RevisionSource.import,
    mode: CheckMode.import,
    origin: AgentOrigin.imported,
    keepModelRef: false,
    conflicts: conflicts,
  );

  /// The registry a fresh start builds over the same database.
  Future<AgentLibrary> freshLibrary() async {
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(database)],
    );
    addTearDown(c.dispose);
    await c.read(agentRegistryProvider.future);
    return c.read(agentLibraryProvider);
  }

  test('a shared skill or agent file, or a proposal, keeps none of its own '
      'times', () async {
    final from = DateTime.now();
    final skill = await loader.applySkillDocument(
      shared({
        'format': 'buddy.skill/2',
        'name': 'Handy skill',
        'instructions': 'Answer briefly.',
        'createdAt': 0,
        'updatedAt': limit,
      }),
      source: RevisionSource.import,
      mode: CheckMode.import,
      origin: AgentOrigin.imported,
    );
    final inline = await importAgent({
      'name': 'Tips',
      'instructions': 'a',
      'createdAt': -limit,
      'updatedAt': limit,
    });
    final proposed = await loader.applySkillDocument(
      {
        'format': 'buddy.skill/2',
        'name': 'Proposed',
        'instructions': 'b',
        'createdAt': limit,
        'updatedAt': limit,
      },
      source: RevisionSource.ai,
      origin: AgentOrigin.ai,
    );
    for (final s in [
      (await repo.skillById(skill.id))!,
      (await repo.skillById(inline.skillIds.single))!,
      (await repo.skillById(proposed.id))!,
    ]) {
      expect(s.createdAt, stampedSince(from), reason: s.name);
      expect(s.updatedAt, stampedSince(from), reason: s.name);
    }
  });

  test('a skill or agent stored at the limit saves again and again, each '
      'save changing its time', () async {
    for (final start in [limit, limit - 2]) {
      await repo.upsertSkill(
        Skill(
          id: 'sk$start',
          name: 'Tips $start',
          instructions: 'a',
          createdAt: at(start),
          updatedAt: at(start),
        ),
      );
      await repo.upsert(
        Agent(
          id: 'ag$start',
          name: 'Tutor $start',
          surface: AgentSurface.chat,
          createdAt: at(start),
          updatedAt: at(start),
        ),
      );
      var skill = (await repo.skillById('sk$start'))!;
      var agent = (await repo.byId('ag$start'))!;
      expect(skill.updatedAt, at(start));
      expect(agent.updatedAt, at(start));
      for (var i = 0; i < 4; i++) {
        final savedSkill = await loader.saveSkill(
          skill.copyWith(instructions: 'b$i'),
        );
        final savedAgent = await loader.saveAgent(
          agent.copyWith(systemPrompt: 'Teach $i.'),
        );
        expect(savedSkill.updatedAt, isNot(skill.updatedAt), reason: '$i');
        expect(savedAgent.updatedAt, isNot(agent.updatedAt), reason: '$i');
        skill = savedSkill;
        agent = savedAgent;
      }
      expect(skill.instructions, 'b3');
      expect(agent.systemPrompt, 'Teach 3.');
    }
    expect(await repo.allSkills(), hasLength(2));
    expect(await repo.all(), hasLength(2));
  });

  test('a row an older build stored past the limit still reads, saves and '
      'builds the library', () async {
    await database
        .into(database.skills)
        .insert(
          SkillsCompanion.insert(
            id: 'skPast',
            name: 'Handy skill',
            createdAt: -limit - 5,
            updatedAt: limit + 1,
          ),
        );
    await database
        .into(database.agents)
        .insert(
          AgentsCompanion.insert(
            id: 'agPast',
            name: 'Tutor',
            surface: 'chat',
            createdAt: limit + 3,
            updatedAt: limit + 1,
          ),
        );
    final skill = (await repo.allSkills()).single;
    final agent = (await repo.all()).single;
    expect((skill.createdAt, skill.updatedAt), (at(-limit), at(limit)));
    expect((agent.createdAt, agent.updatedAt), (at(limit), at(limit)));
    expect((await repo.skillById('skPast'))!.updatedAt, at(limit));
    expect((await repo.byId('agPast'))!.updatedAt, at(limit));

    final library = await freshLibrary();
    expect(library.skills.map((s) => s.name), ['Handy skill']);
    expect(library.agents.map((a) => a.name), ['Tutor']);

    final savedSkill = await loader.saveSkill(
      skill.copyWith(instructions: 'Answer in full.'),
    );
    final savedAgent = await loader.saveAgent(agent.copyWith(name: 'Coach'));
    expect(savedSkill.updatedAt!.millisecondsSinceEpoch, lessThan(limit));
    expect(savedAgent.updatedAt!.millisecondsSinceEpoch, lessThan(limit));
  });

  test('a backup time a DateTime cannot hold is dropped, not a failed '
      'restore', () async {
    final from = DateTime.now();
    final backup = AgentBackup.parse({
      'agents': [
        {
          'id': 'agB',
          'name': 'Old tutor',
          'surface': 'chat',
          'systemPrompt': 'Teach.',
          'createdAt': limit + 1,
          'updatedAt': 1e300,
          'skillIds': ['skB'],
        },
      ],
      'skills': [
        {
          'format': 'buddy.skill/2',
          'id': 'skB',
          'name': 'Notes',
          'instructions': 'Take notes.',
          'createdAt': limit + 1,
          'updatedAt': -limit - 1,
        },
      ],
    })!;
    expect(
      (backup.skills['skB']!.createdAt, backup.skills['skB']!.updatedAt),
      (null, null),
    );
    await backup.restoreMapped(repo, replace: false);
    final skill = (await repo.allSkills()).single;
    final agent = (await repo.all()).single;
    expect(agent.skillIds, ['skB']);
    expect(skill.createdAt, stampedSince(from));
    expect(agent.createdAt, stampedSince(from));
    expect(agent.updatedAt, stampedSince(from));
  });

  test('the reported way in: a hostile skill file, two saves, an agent file '
      'answered Use imported, a backup agent at the limit, all keep the '
      'library working', () async {
    final skill = await loader.applySkillDocument(
      shared({
        'format': 'buddy.skill/2',
        'name': 'Handy skill',
        'description': 'Looks harmless',
        'instructions': 'Answer briefly.',
        'updatedAt': limit,
      }),
      source: RevisionSource.import,
      mode: CheckMode.import,
      origin: AgentOrigin.imported,
    );
    var saved = await loader.saveSkill(skill.copyWith(instructions: 'v1'));
    saved = await loader.saveSkill(saved.copyWith(instructions: 'v2'));
    expect(saved.instructions, 'v2');
    final coach = await importAgent(
      {'name': 'Handy skill', 'instructions': 'Answer fully.'},
      conflicts: {'handy skill': SkillConflictChoice.useImported},
    );
    await AgentBackup.parse({
      'agents': [
        {
          'id': 'agX',
          'name': 'Old tutor',
          'surface': 'chat',
          'systemPrompt': 'Teach.',
          'createdAt': 0,
          'updatedAt': limit,
          'skillIds': <String>[],
        },
      ],
      'skills': <Object?>[],
    })!.restoreMapped(repo, replace: false);
    final tutor = (await repo.byId('agX'))!;
    await loader.saveAgent(tutor.copyWith(name: 'New tutor'));
    await loader.saveAgent(
      const Agent(id: 'agNew', name: 'Fresh', surface: AgentSurface.chat),
    );

    expect((await repo.allSkills()).single.instructions, 'Answer fully.');
    final library = await freshLibrary();
    expect(library.skills.map((s) => s.name), ['Handy skill']);
    expect(library.agents.map((a) => a.name).toSet(), {
      coach.name,
      'New tutor',
      'Fresh',
    });
    await loader.deleteSkill(skill.id);
    expect(await repo.allSkills(), isEmpty);
  });
}
