import 'dart:convert';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late AgentRepo repo;
  late AgentLoader loader;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = AgentRepo(db);
    loader = AgentLoader(repo);
  });
  tearDown(() async => db.close());

  test(
    'REG-34 skill deletion retains surviving agent recovery and agent deletion stays unchanged',
    () async {
      final skill = await loader.saveSkill(
        const Skill(id: 's', name: 'Skill', instructions: 'original'),
      );
      await loader.saveSkill(skill.copyWith(instructions: 'latest'));
      await loader.saveAgent(
        const Agent(
          id: 'a',
          name: 'Agent',
          surface: AgentSurface.chat,
          skillIds: ['s'],
        ),
      );
      await loader.deleteSkill('s');
      expect(await repo.revisionsFor('skill', 's'), isEmpty);
      expect(await repo.skillById('s'), isNull);
      expect((await repo.byId('a'))!.skillIds, isEmpty);
      final history = await repo.revisionsFor('agent', 'a');
      expect(history, hasLength(1));
      await repo.purgeOrphanedSkillRevisions();
      expect(await repo.revisionsFor('agent', 'a'), hasLength(1));
      await loader.restoreRevision(history.single);
      expect((await repo.skillById('s'))!.instructions, 'latest');
      expect((await repo.byId('a'))!.skillIds, ['s']);
      await loader.deleteAgent('a');
      expect(await repo.byId('a'), isNull);
      expect(await repo.revisionsFor('agent', 'a'), isEmpty);
    },
  );

  test(
    'REG-34 repository deletion purges own history for Replace callers',
    () async {
      final skill = await loader.saveSkill(
        const Skill(id: 's', name: 'Skill', instructions: 'one'),
      );
      await loader.saveSkill(skill.copyWith(instructions: 'two'));
      expect(await repo.revisionsFor('skill', 's'), hasLength(1));
      await repo.deleteSkill('s');
      expect(await repo.revisionsFor('skill', 's'), isEmpty);
      expect(await repo.skillById('s'), isNull);
    },
  );

  test(
    'REG-34 registry startup removes only orphaned own-skill revisions',
    () async {
      await repo.upsertSkill(const Skill(id: 'live', name: 'Live'));
      for (final pair in [
        ('skill', 'missing'),
        ('skill', 'live'),
        ('agent', 'survivor'),
      ]) {
        await repo.addRevision(
          AgentRevision(
            id: '${pair.$1}-${pair.$2}',
            targetType: pair.$1,
            targetId: pair.$2,
            snapshot: jsonEncode(
              AgentSchema.emitSkill(
                const Skill(id: 'missing', name: 'Recovery'),
              ),
            ),
            source: 'manual',
            createdAt: DateTime(2026),
          ),
        );
      }
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      try {
        await c.read(agentRegistryProvider.future);
        expect(await repo.revisionsFor('skill', 'missing'), isEmpty);
        expect(await repo.revisionsFor('skill', 'live'), hasLength(1));
        expect(await repo.revisionsFor('agent', 'survivor'), hasLength(1));
        expect(await c.read(agentRepoProvider).allSkills(), hasLength(1));
      } finally {
        c.dispose();
      }
    },
  );
}
