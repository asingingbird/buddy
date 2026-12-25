import 'dart:convert';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/services/agents/agent_backup.dart';
import 'package:buddy/services/agents/agent_checker.dart';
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
  tearDown(() => db.close());

  Map<String, Object?> document(Object? tools) => {
    'format': 'buddy.agent/1',
    'agent': {
      'identity': {'name': 'Legacy researcher'},
      'instructions': 'Cite sources.',
      'settings': {'tools': tools},
      'skills': [
        {
          'new': {
            'name': 'Legacy skill',
            'instructions': 'Cite.',
            'knowledge': 'References',
            'tools': ['web_fetch', 'web_search'],
          },
        },
      ],
    },
  };

  test('AGT-21 old map/list IDs merge without losing explicit Off', () {
    final cases = <(Object?, Map<String, bool>)>[
      ({'web_search': true, 'web_fetch': false}, {'web': true}),
      ({'web_search': false, 'web_fetch': true}, {'web': true}),
      ({'web_search': false, 'web_fetch': false}, {'web': false}),
      ({'web_fetch': false}, {'web': false}),
      ({'web_search': true}, {'web': true}),
      (['web_search', 'web_fetch'], {'web': true}),
      ({'web': false, 'web_search': true}, {'web': false}),
      ({'web': true, 'web_fetch': false}, {'web': true}),
      (<String, bool>{}, <String, bool>{}),
    ];
    for (final (raw, expected) in cases) {
      expect(AgentSettings.fromJson({'tools': raw}).tools, expected);
      expect(
        AgentSchema.parseAgent(document(raw)).parsedSettings.tools,
        expected,
      );
      final upgraded = AgentSchema.upgradeLegacy(document(raw));
      expect(AgentSchema.parseAgent(upgraded).skills.single.isValid, isTrue);
      expect(
        const AgentChecker()
            .check(
              upgraded,
              const CheckContext(agents: {}, skills: {}),
              CheckMode.import,
            )
            .ok,
        isTrue,
      );
      expect(
        const AgentChecker()
            .checkJson(
              jsonEncode(document(raw)),
              const CheckContext(agents: {}, skills: {}),
              CheckMode.import,
            )
            .ok,
        isTrue,
      );
    }
  });

  test('AGT-21 migration does not hide invalid/unknown capabilities', () {
    for (final raw in [
      {'web_search': 'true'},
      {'web': 'false', 'web_search': true},
      {'web_search': true, 'agent_edit': true},
      ['web_fetch', 7],
      ['web_fetch', 'agent_edit'],
    ]) {
      expect(
        const AgentChecker()
            .check(
              AgentSchema.upgradeLegacy(document(raw)),
              const CheckContext(agents: {}, skills: {}),
              CheckMode.import,
            )
            .ok,
        isFalse,
      );
    }
  });

  test(
    'AGT-21 startup rewrites library once without edits or revisions',
    () async {
      await repo.upsert(
        const Agent(id: 'a', name: 'Researcher', surface: AgentSurface.chat),
      );
      await repo.upsertSkill(const Skill(id: 's', name: 'Research'));
      await db.customStatement(
        "ALTER TABLE skills ADD COLUMN tools TEXT NOT NULL DEFAULT '[]'",
      );
      await db.customStatement(
        "ALTER TABLE skills ADD COLUMN knowledge TEXT NOT NULL DEFAULT ''",
      );
      await db.customStatement(
        'UPDATE agents SET settings = ?, updated_at = 123 WHERE id = ?',
        [
          jsonEncode({
            'tools': {'web_search': true, 'web_fetch': false},
            'futureSetting': 42,
          }),
          'a',
        ],
      );
      await db.customStatement(
        'UPDATE skills SET tools = ?, updated_at = 123 WHERE id = ?',
        [
          jsonEncode(['web_fetch', 'web_search']),
          's',
        ],
      );
      await db.upgradeSchema(db.createMigrator(), 1, 2);
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);
      final library = await container.read(agentRegistryProvider.future);
      expect(library.agent('a')!.settings.tools, {'web': true});
      expect(library.skill('s')!.instructions, isEmpty);
      final row = await db
          .customSelect('SELECT settings, updated_at FROM agents')
          .getSingle();
      expect(jsonDecode(row.read<String>('settings')), {
        'tools': {'web': true},
        'futureSetting': 42,
      });
      expect(row.read<int>('updated_at'), 123);
      expect((await repo.byId('a'))!.updatedAt!.millisecondsSinceEpoch, 123);
      expect(await repo.revisionsFor('agent', 'a'), isEmpty);
      expect(await repo.revisionsFor('skill', 's'), isEmpty);
      await loader.saveAgent(
        (await repo.byId('a'))!.copyWith(description: 'Edited'),
      );
      final copy = (await repo.byId('a'))!.copyWith(name: 'Duplicate');
      await loader.saveAgent(
        Agent(
          id: 'copy',
          name: copy.name,
          surface: copy.surface,
          settings: copy.settings,
        ),
      );
      expect((await repo.byId('copy'))!.settings.tools, {'web': true});
    },
  );

  test(
    'AGT-21 import and historical agent/skill restore canonicalize Web',
    () async {
      final imported = await loader.applyAgentDocument(
        document({'web_search': true, 'web_fetch': false}),
        source: RevisionSource.import,
        mode: CheckMode.import,
      );
      expect(imported.settings.tools, {'web': true});
      expect(
        (await repo.skillById(imported.skillIds.single))!.instructions,
        'Cite.\n\n### Reference\nReferences',
      );
      final legacy = document({'web_search': false, 'web_fetch': true});
      final body = legacy['agent']! as Map<String, Object?>;
      body['id'] = imported.id;
      body['skills'] = [
        for (final id in imported.skillIds) {'ref': id},
      ];
      await loader.saveAgent(imported.copyWith(systemPrompt: 'Changed'));
      await loader.restoreRevision(
        AgentRevision(
          id: 'old-agent',
          targetType: 'agent',
          targetId: imported.id,
          snapshot: jsonEncode(legacy),
          source: 'manual',
          createdAt: DateTime.now(),
        ),
      );
      expect((await repo.byId(imported.id))!.settings.tools, {'web': true});
      expect((await repo.byId(imported.id))!.systemPrompt, 'Cite sources.');
      await loader.restoreRevision(
        AgentRevision(
          id: 'old-skill',
          targetType: 'skill',
          targetId: imported.skillIds.single,
          snapshot: jsonEncode({
            'format': 'buddy.skill/1',
            'name': 'Legacy skill',
            'knowledge': 'Old reference',
            'tools': ['web_search', 'web_fetch'],
          }),
          source: 'manual',
          createdAt: DateTime.now(),
        ),
      );
      expect(
        (await repo.skillById(imported.skillIds.single))!.instructions,
        '### Reference\nOld reference',
      );
      final standalone = await loader.applySkillDocument(
        {
          'format': 'buddy.skill/1',
          'name': 'Standalone legacy',
          'knowledge': 'Imported reference',
          'tools': ['web_fetch'],
        },
        source: RevisionSource.import,
        mode: CheckMode.import,
      );
      expect(standalone.instructions, '### Reference\nImported reference');
    },
  );

  for (final replace in [false, true]) {
    test('AGT-21 backup restore migrates Web (replace=$replace)', () async {
      final backup = AgentBackup.parse({
        'agents': [
          {
            'id': 'backup-agent',
            'name': 'Backup researcher',
            'settings': {
              'tools': {'web_search': true, 'web_fetch': false},
            },
            'skillIds': ['backup-skill'],
          },
          {
            'id': 'off-agent',
            'name': 'Explicit Off',
            'settings': {
              'tools': {'web': false, 'web_fetch': true},
            },
          },
        ],
        'skills': [
          {
            'id': 'backup-skill',
            'name': 'Backup skill',
            'tools': ['web_fetch'],
          },
        ],
      })!;
      await backup.restoreMapped(repo, replace: replace);
      expect((await repo.byId('backup-agent'))!.settings.tools, {'web': true});
      expect((await repo.byId('off-agent'))!.settings.tools, {'web': false});
      expect((await repo.allSkills()).single.instructions, isEmpty);
      expect(
        jsonEncode(agentToBackupJson((await repo.byId('backup-agent'))!)),
        isNot(contains('web_search')),
      );
    });
  }
}
