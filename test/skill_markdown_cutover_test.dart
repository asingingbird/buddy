import 'dart:convert';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/features/agents/agent_sharing.dart';
import 'package:buddy/services/agents/agent_backup.dart';
import 'package:buddy/services/agents/agent_checker.dart';
import 'package:buddy/services/agents/agent_composer.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/agents/skill_markdown.dart';
import 'package:drift/native.dart';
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

  test('REG137 block scalar metadata remains ordinary text', () {
    final parsed = SkillMarkdown.parse(
      '---\nname: Safe\ndescription: |\n  &literal *text ? ${'[' * 40}\n---\nbody',
    );
    // Folded to one line (owner, 2026-11-15): the block's line break goes.
    expect(parsed.description, '&literal *text ? ${'[' * 40}');
    expect(parsed.body, 'body');
    expect(
      () => SkillMarkdown.parse(
        '---\n# description: |\nother: &alias [x]\n---\nbody',
      ),
      throwsFormatException,
    );
  });

  test('REG137 hostile YAML is rejected before parsing', () {
    final aliases = StringBuffer(
      '---\nname: probe\nl0: &l0 [x,x,x,x,x,x,x,x,x,x]\n',
    );
    for (var i = 1; i <= 8; i++) {
      aliases.writeln('l$i: &l$i [${List.filled(10, '*l${i - 1}').join(',')}]');
    }
    aliases.write('? *l8\n: bad\n---\nbody');
    for (final text in [
      aliases.toString(),
      '---\nname: probe\nother: ${'[' * 40000}${']' * 40000}\n---\nbody',
      '---\nother: ${'[' * 33}x${']' * 33}\n---\nbody',
    ]) {
      final watch = Stopwatch()..start();
      expect(
        () => AgentImportDocument.parse(text, fileName: 'probe.md'),
        throwsFormatException,
      );
      expect(watch.elapsedMilliseconds, lessThan(100));
    }
    expect(
      SkillMarkdown.parse(
        '---\nname: "quoted &anchor *alias ? [ ]"\n---\nbody',
      ).name,
      'quoted &anchor *alias ? [ ]',
    );
  });

  test(
    'REG146 Markdown round trip reuses avatar and changed import retains it',
    () async {
      const mine = Skill(
        id: 's',
        name: 'Rubric',
        avatar: '📝',
        instructions: 'Original',
      );
      await repo.upsertSkill(mine);
      final imported = AgentImportDocument.parse(
        SkillMarkdown.encode(mine),
        fileName: 'rubric.md',
      );
      final library = AgentLibrary(
        agents: const [],
        skills: await repo.allSkills(),
      );
      expect(importConflicts(imported.document, library), isEmpty);
      final changed = AgentImportDocument.parse(
        SkillMarkdown.encode(mine.copyWith(instructions: 'Changed')),
        fileName: 'rubric.md',
      );
      final conflicts = importConflicts(changed.document, library);
      expect(conflicts, hasLength(1));
      final saved = await loader.applySkillDocument(
        changed.document,
        source: RevisionSource.import,
        targetId: mine.id,
      );
      expect(saved.avatar, mine.avatar);
      expect(saved.instructions, 'Changed');
    },
  );

  test(
    'REG158 non-text skill origin reports a checker issue without throwing',
    () {
      const context = CheckContext(agents: {}, skills: {});
      for (final origin in <Object>[
        1,
        ['ai'],
      ]) {
        final doc = <String, Object?>{
          'format': AgentSchema.skillFormat,
          'name': 'Skill',
          'instructions': 'Body',
          'origin': origin,
        };
        expect(
          AgentSchema.parseSkill(doc).toSkill(id: '').origin,
          AgentOrigin.user,
        );
        final result = const AgentChecker().check(
          doc,
          context,
          CheckMode.import,
        );
        expect(result.errors.map((e) => e.path), contains('origin'));
        final inline = const AgentChecker().check(
          {
            'format': AgentSchema.agentFormat,
            'agent': {
              'identity': {'name': 'Agent'},
              'skills': [
                {'new': doc},
              ],
            },
          },
          context,
          CheckMode.import,
        );
        expect(
          inline.errors.map((e) => e.path),
          contains('agent.skills[0].new.origin'),
        );
      }
    },
  );

  test(
    'REG196 out-of-range timestamps and a non-text legacy surface never throw',
    () {
      const context = CheckContext(agents: {}, skills: {});
      for (final stamp in <num>[
        9000000000000000000,
        -8640000000000001,
        double.infinity,
        double.nan,
      ]) {
        final doc = <String, Object?>{
          'format': AgentSchema.skillFormat,
          'name': 'Skill',
          'instructions': 'Body',
          'createdAt': stamp,
          'updatedAt': stamp,
        };
        final skill = AgentSchema.parseSkill(doc).toSkill(id: '');
        expect((skill.createdAt, skill.updatedAt), (null, null));
        final inline = const AgentChecker().check(
          {
            'format': AgentSchema.agentFormat,
            'agent': {
              'identity': {'name': 'Agent'},
              'skills': [
                {'new': doc},
              ],
            },
          },
          context,
          CheckMode.import,
        );
        expect(inline.errors, isEmpty, reason: '$stamp');
      }
      expect(
        AgentSchema.parseSkill({
          'format': AgentSchema.skillFormat,
          'name': 'Skill',
          'createdAt': 1700000000000,
        }).toSkill(id: '').createdAt,
        DateTime.fromMillisecondsSinceEpoch(1700000000000),
      );
      final legacy = AgentImportDocument.parse(
        '{"format":"buddy.agent/1","agent":'
        '{"identity":{"name":"Agent"},"surface":1}}',
        fileName: 'Agent.bs',
      ).document;
      expect(
        AgentSchema.parseAgent(legacy).toAgent(id: '', skillIds: []).surface,
        AgentSurface.chat,
      );
      expect(
        const AgentChecker()
            .check(legacy, context, CheckMode.import)
            .errors
            .map((e) => e.path),
        contains('agent.surface'),
      );
    },
  );

  test('Skill Markdown share round-trips Unicode metadata and exact body', () {
    const skill = Skill(
      id: 'local-id',
      name: '中文: "Style"',
      description: '描述: "line one"',
      instructions: '\n# Markdown\n\n### Reference\n原文\n',
    );
    final shared = SkillMarkdown.encode(skill);
    expect(shared, startsWith('---\nname: '));
    expect(shared, contains('\n---\n\n'));
    expect(shared, isNot(contains('local-id')));
    final restored = SkillMarkdown.parse(utf8.decode(utf8.encode(shared)));
    expect(restored.name, skill.name);
    expect(restored.description, skill.description);
    // A description's line break comes back as a space (owner, 2026-11-15).
    expect(
      SkillMarkdown.parse(
        SkillMarkdown.encode(skill.copyWith(description: 'line one\nline two')),
      ).description,
      'line one line two',
    );
    expect(restored.body, skill.instructions);
    expect(restored.unknownKeys, isEmpty);
  });

  test('bare text and optional YAML fill only empty editor metadata', () {
    const bare = '# Rule\n- keep **Markdown**\n';
    expect(SkillMarkdown.parse(bare).body, bare);
    final parsed = SkillMarkdown.parse(
      '---\r\nname: Suggested\r\n'
      'description: "A description"\r\ntools: [web]\r\nother: 7\r\n'
      '---\r\n\r\n$bare',
    );
    expect(parsed.body, bare);
    expect(parsed.unknownKeys, ['tools', 'other']);
    final blank = parsed.applyTo(const Skill(id: 's', name: ''));
    expect((blank.name, blank.description), ('Suggested', 'A description'));
    final edited = parsed.applyTo(
      const Skill(
        id: 's',
        name: 'Mine',
        description: 'My description',
        instructions: 'old',
      ),
    );
    expect((edited.name, edited.description), ('Mine', 'My description'));
    expect(edited.instructions, bare);
  });

  test('Markdown import uses one body and reports ignored metadata', () {
    for (final ext in ['md', 'markdown', 'txt']) {
      final imported = AgentImportDocument.parse(
        '---\nname: Name\n'
        'description: Meta\nweb: true\n---\n\n# Instructions\n',
        fileName: 'fallback.$ext',
      );
      expect(imported.unknownKeys, ['web']);
      final skill = AgentSchema.parseSkill(imported.document).toSkill(id: 's');
      expect(
        (skill.name, skill.description, skill.instructions),
        ('Name', 'Meta', '# Instructions\n'),
      );
      expect(AgentSchema.emitSkill(skill), isNot(contains('tools')));
    }
    final bare = AgentImportDocument.parse('Just text', fileName: 'Bare.md');
    expect(AgentSchema.parseSkill(bare.document).nameText, 'Bare');
    expect(AgentSchema.parseSkill(bare.document).instructions, 'Just text');
  });

  test('AGT-31.2 a name taken from the file name is cut to fit; a front-matter '
      'name is checked as written', () {
    const context = CheckContext(agents: {}, skills: {});
    String nameOf(String fileName, [String text = 'Body']) =>
        AgentSchema.parseSkill(
          AgentImportDocument.parse(text, fileName: fileName).document,
        ).nameText;
    const long =
        'Interview coaching rubric for behavioural questions, second edition';
    expect(
      nameOf('/tmp/$long.md'),
      'Interview coaching rubric for behavioural questions, second edit',
    );
    // Whole characters: the family emoji ending at the limit is never split.
    final family = '${'a' * 63}👩‍👩‍👧 tail';
    expect(nameOf('$family.txt'), '${'a' * 63}👩‍👩‍👧');
    expect(nameOf('Two\r\nline\nname.markdown'), 'Two line name');
    for (final name in [
      nameOf('$long.md'),
      nameOf('$family.txt'),
      nameOf('Two\r\nline\nname.markdown'),
    ]) {
      final result = const AgentChecker().check(
        {'format': AgentSchema.skillFormat, 'name': name, 'instructions': 'B'},
        context,
        CheckMode.import,
      );
      expect(result.errors, isEmpty, reason: name);
    }
    // Nothing but spaces still has no name and stays blocked.
    expect(nameOf(' .md'), '');
    final written = AgentImportDocument.parse(
      '---\nname: ${'x' * 65}\n---\nBody',
      fileName: 'short.md',
    );
    expect(AgentSchema.parseSkill(written.document).nameText, 'x' * 65);
    expect(
      const AgentChecker()
          .check(written.document, context, CheckMode.import)
          .errors
          .map((e) => e.path),
      contains('name'),
    );
  });

  test('legacy standalone import warns tools dropped and upgrades once', () {
    final old = <String, Object?>{
      'format': 'buddy.skill/1',
      'id': 'old-id',
      'name': 'Old',
      'instructions': '**Do this**',
      'knowledge': 'Raw\ntext',
      'tools': ['web_search'],
    };
    final imported = AgentImportDocument.parse(
      jsonEncode(old),
      fileName: 'old.bs',
    );
    expect(imported.legacyToolsDropped, isTrue);
    expect(imported.document['format'], 'buddy.skill/2');
    expect(
      imported.document['instructions'],
      '**Do this**\n\n### Reference\nRaw\ntext',
    );
    expect(AgentSchema.upgradeLegacy(imported.document), imported.document);
    expect(imported.document, isNot(contains('tools')));
    expect(imported.document, isNot(contains('knowledge')));
    expect(
      AgentSchema.upgradeLegacySkillBody({
        'instructions': '',
        'knowledge': 'Only reference',
      })['instructions'],
      '### Reference\nOnly reference',
    );
  });

  test('current schemas never interpret obsolete knowledge or tool fields', () {
    const checker = AgentChecker();
    const context = CheckContext(agents: {}, skills: {});
    for (final field in ['knowledge', 'tools']) {
      final result = checker.check(
        {
          'format': AgentSchema.skillFormat,
          'name': 'Current',
          field: field == 'tools' ? ['web'] : 'text',
        },
        context,
        CheckMode.import,
      );
      expect(result.errors.map((e) => e.path), contains(field));
    }
    expect(
      checker
          .check(
            {'format': 'buddy.skill/1', 'name': 'Old'},
            context,
            CheckMode.workshop,
          )
          .ok,
      isFalse,
    );
    expect(
      checker
          .checkJson(
            '{"format":"buddy.skill/1","name":"Old"}',
            context,
            CheckMode.workshop,
          )
          .ok,
      isFalse,
    );
  });

  test('Draw defaults and three-state model pins survive schema emission', () {
    for (final pin in <String?>[null, '', 'provider/image']) {
      final agent = Agent(
        id: 'draw',
        name: 'Draw',
        surface: AgentSurface.draw,
        systemPrompt: 'Dormant Chat instructions',
        promptPrefix: 'Paint softly',
        modelRef: pin,
        settings: const AgentSettings(
          draw: {
            'aspectRatio': '16:9',
            'imageSize': null,
            'quality': 'high',
            'n': 2,
          },
        ),
      );
      final doc = AgentSchema.emitAgent(agent);
      final parsed = AgentSchema.parseAgent(doc);
      final restored = parsed.toAgent(
        id: agent.id,
        base: agent,
        skillIds: const [],
        modelRef: pin,
        keepModelRef: false,
      );
      expect(restored.modelRef, pin);
      expect(restored.settings, agent.settings);
      expect(restored.systemPrompt, agent.systemPrompt);
      expect(restored.promptPrefix, agent.promptPrefix);
      final body = doc['agent'] as Map;
      expect(body.containsKey('model'), pin != null);
      if (pin == '') expect(body['model'], isNull);
      expect(
        const AgentChecker()
            .check(
              doc,
              CheckContext(agents: {agent.id: agent}, skills: {}),
              CheckMode.editor,
            )
            .ok,
        isTrue,
      );
    }
  });

  test(
    'Draw and Chat compose live ordered Markdown, metadata excluded',
    () async {
      await loader.saveSkill(
        const Skill(
          id: 'one',
          name: 'First',
          description: 'PRIVATE METADATA',
          instructions: 'one',
        ),
      );
      final second = await loader.saveSkill(
        const Skill(id: 'two', name: 'Second', instructions: 'two'),
      );
      final draw = await loader.saveAgent(
        const Agent(
          id: 'a',
          name: 'Preset',
          surface: AgentSurface.draw,
          promptPrefix: 'prefix',
          systemPrompt: 'DORMANT',
          skillIds: ['two', 'one'],
        ),
      );
      Future<String> prompt() async => AgentComposer.systemText(
        draw,
        AgentComposer.skillsOf(draw, {
          for (final s in await repo.allSkills()) s.id: s,
        }),
      );
      expect(
        await prompt(),
        'prefix\n\n# Skills\n\n## Second\ntwo\n\n## First\none',
      );
      await loader.saveSkill(
        second.copyWith(instructions: '**updated**\n### Reference\nsource'),
      );
      expect(
        await prompt(),
        contains('## Second\n**updated**\n### Reference\nsource'),
      );
      expect(await prompt(), isNot(contains('PRIVATE')));
      expect(await prompt(), isNot(contains('DORMANT')));
    },
  );

  test('legacy whitespace-only text creates no empty Reference heading', () {
    expect(
      AgentSchema.upgradeLegacySkillBody({
        'instructions': 'Rules',
        'knowledge': ' \n\t',
      })['instructions'],
      'Rules',
    );
    expect(
      AgentSchema.upgradeLegacySkillBody({
        'instructions': ' \n',
        'knowledge': '  Source\n',
      })['instructions'],
      '### Reference\n  Source\n',
    );
  });

  test(
    'DB cutover preserves rows links timestamps and recovery snapshots',
    () async {
      final created = DateTime.fromMillisecondsSinceEpoch(11);
      final updated = DateTime.fromMillisecondsSinceEpoch(22);
      await repo.upsertSkill(
        Skill(
          id: 's',
          name: 'Legacy',
          instructions: 'Rules',
          origin: AgentOrigin.imported,
          createdAt: created,
          updatedAt: updated,
        ),
      );
      for (final (id, surface, settings) in [
        ('chat', AgentSurface.chat, AgentSettings.empty),
        ('off', AgentSurface.chat, const AgentSettings(tools: {'web': false})),
        ('draw', AgentSurface.draw, AgentSettings.empty),
      ]) {
        await repo.upsert(
          Agent(
            id: id,
            name: id,
            surface: surface,
            settings: settings,
            skillIds: ['s'],
            origin: AgentOrigin.ai,
            createdAt: created,
            updatedAt: updated,
          ),
        );
      }
      await db.customStatement(
        "ALTER TABLE skills ADD COLUMN knowledge TEXT NOT NULL DEFAULT ''",
      );
      await db.customStatement(
        "ALTER TABLE skills ADD COLUMN tools TEXT NOT NULL DEFAULT '[]'",
      );
      await db.customStatement('UPDATE skills SET knowledge = ?, tools = ?', [
        'Original source\n',
        '["web_fetch"]',
      ]);
      final oldDeleted = <String, Object?>{
        'format': 'buddy.skill/1',
        'id': 'deleted',
        'name': 'Saved deleted',
        'instructions': '',
        'knowledge': 'Saved reference',
        'tools': ['web'],
        'origin': 'imported',
        'createdAt': 7,
        'updatedAt': 8,
      };
      final oldSnapshot = <String, Object?>{
        'format': 'buddy.agent/1',
        'agent': {
          'id': 'chat',
          'identity': {'name': 'chat'},
          'instructions': 'Agent rules',
          'skills': [
            {'ref': 'deleted'},
          ],
          'deletedSkill': oldDeleted,
          'modelRef': '',
        },
      };
      await repo.addRevision(
        AgentRevision(
          id: 'revision',
          targetType: 'agent',
          targetId: 'chat',
          snapshot: jsonEncode(oldSnapshot),
          source: 'manual',
          createdAt: DateTime.fromMillisecondsSinceEpoch(33),
        ),
      );
      final linksBefore = await db
          .customSelect('SELECT * FROM agent_skills ORDER BY agent_id')
          .get();
      await db.transaction(() => db.upgradeSchema(db.createMigrator(), 1, 2));
      await db.upgradeSchema(db.createMigrator(), 2, 2);
      final skill = (await repo.skillById('s'))!;
      expect(skill.instructions, 'Rules\n\n### Reference\nOriginal source\n');
      expect(
        (skill.id, skill.origin, skill.createdAt, skill.updatedAt),
        ('s', AgentOrigin.imported, created, updated),
      );
      expect((await repo.byId('chat'))!.settings.tools, {'web': true});
      expect((await repo.byId('off'))!.settings.tools, {'web': false});
      expect((await repo.byId('draw'))!.settings.tools, isEmpty);
      for (final agent in await repo.all()) {
        expect(
          (agent.origin, agent.createdAt, agent.updatedAt),
          (AgentOrigin.ai, created, updated),
        );
      }
      final linksAfter = await db
          .customSelect('SELECT * FROM agent_skills ORDER BY agent_id')
          .get();
      expect(
        linksAfter.map((r) => r.data).toList(),
        linksBefore.map((r) => r.data).toList(),
      );
      final revision = (await repo.revisionsFor('agent', 'chat')).single;
      expect(
        (revision.id, revision.createdAt),
        ('revision', DateTime.fromMillisecondsSinceEpoch(33)),
      );
      final doc = AgentSchema.decode(revision.snapshot);
      final body = doc['agent'] as Map;
      expect(doc['format'], AgentSchema.agentFormat);
      expect((body['settings'] as Map)['tools'], {'web': true});
      expect(
        (body['deletedSkill'] as Map)['instructions'],
        '### Reference\nSaved reference',
      );
      await loader.restoreRevision(revision);
      final recovered = (await repo.skillById('deleted'))!;
      expect(
        (
          recovered.id,
          recovered.origin,
          recovered.createdAt,
          recovered.updatedAt,
        ),
        (
          'deleted',
          AgentOrigin.imported,
          DateTime.fromMillisecondsSinceEpoch(7),
          DateTime.fromMillisecondsSinceEpoch(8),
        ),
      );
      expect((await repo.byId('chat'))!.skillIds, ['deleted']);
      final columns = await db.customSelect('PRAGMA table_info(skills)').get();
      expect(
        columns.map((r) => r.read<String>('name')),
        isNot(contains('knowledge')),
      );
      expect(
        columns.map((r) => r.read<String>('name')),
        isNot(contains('tools')),
      );
    },
  );

  test(
    'old backup freezes inherited Web for Chat only and preserves identities',
    () async {
      final backup = AgentBackup.parse({
        'skills': [
          {
            'id': 's',
            'name': 'Old',
            'instructions': '',
            'knowledge': 'Reference',
            'tools': ['web_search'],
            'origin': 'imported',
            'createdAt': 10,
            'updatedAt': 20,
          },
        ],
        'agents': [
          {
            'id': 'chat',
            'name': 'Chat',
            'skillIds': ['s'],
            'modelRef': '',
            'createdAt': 10,
            'updatedAt': 20,
            'origin': 'ai',
          },
          {
            'id': 'off',
            'name': 'Off',
            'skillIds': ['s'],
            'settings': {
              'tools': {'web': false},
            },
          },
          {
            'id': 'draw',
            'name': 'Draw',
            'surface': 'draw',
            'skillIds': ['s'],
          },
        ],
      })!;
      await backup.restoreMapped(repo, replace: true);
      expect((await repo.byId('chat'))!.modelRef, '');
      expect((await repo.byId('chat'))!.settings.tools, {'web': true});
      expect((await repo.byId('off'))!.settings.tools, {'web': false});
      expect((await repo.byId('draw'))!.settings.tools, isEmpty);
      final skill = (await repo.skillById('s'))!;
      expect(skill.instructions, '### Reference\nReference');
      expect(skill.createdAt!.millisecondsSinceEpoch, 10);
      expect(skill.updatedAt!.millisecondsSinceEpoch, 20);
      expect(skill.origin, AgentOrigin.imported);
      final agent = (await repo.byId('chat'))!;
      expect(agentToBackupJson(agent)['modelRef'], '');
      expect(
        (
          agent.origin,
          agent.createdAt!.millisecondsSinceEpoch,
          agent.updatedAt!.millisecondsSinceEpoch,
        ),
        (AgentOrigin.ai, 10, 20),
      );
    },
  );

  test(
    'empty model default pins survive import revisions and backup',
    () async {
      final imported = await loader.applyAgentDocument(
        {
          'format': AgentSchema.agentFormat,
          'agent': {
            'surface': 'draw',
            'identity': {'name': 'Default'},
            'model': null,
            'settings': {
              'draw': {'n': null, 'size': '1024x1024'},
            },
          },
        },
        source: RevisionSource.import,
        mode: CheckMode.import,
        keepModelRef: false,
      );
      expect(imported.modelRef, '');
      expect(
        AgentLoader.revisionSnapshot(imported)['agent'],
        containsPair('modelRef', ''),
      );
      await loader.saveAgent(imported.copyWith(modelRef: 'p/m'));
      await loader.restoreRevision(
        (await repo.revisionsFor('agent', imported.id)).first,
      );
      expect((await repo.byId(imported.id))!.modelRef, '');
      expect((await repo.byId(imported.id))!.settings.draw, {
        'n': null,
        'size': '1024x1024',
      });
      final json = agentToBackupJson((await repo.byId(imported.id))!);
      expect(agentFromBackupJson(json, const []).modelRef, '');
      await loader.saveAgent(
        (await repo.byId(imported.id))!.copyWith(clearModelRef: true),
      );
      final noPin = (await repo.byId(imported.id))!;
      expect(
        (AgentLoader.revisionSnapshot(noPin)['agent'] as Map)['modelRef'],
        isNull,
      );
    },
  );
}
