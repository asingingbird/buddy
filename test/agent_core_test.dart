import 'dart:convert';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/services/agents/agent_checker.dart';
import 'package:buddy/services/agents/agent_composer.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

/// The agent core: the document format, the checker, the loader that is the
/// only writer, and the composer that builds what a turn sends (design §4.2,
/// §7.7). Asserted on what lands in the database and what the model would
/// read, not on internal state.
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

  Skill skill(
    String id,
    String name, {
    String instructions = 'Do the thing.',
  }) => Skill(id: id, name: name, instructions: instructions);

  group('composer', () {
    test('instructions, then every skill under its name, in added order', () {
      const agent = Agent(
        id: 'a',
        name: 'Tutor',
        surface: AgentSurface.chat,
        systemPrompt: 'Be patient.',
      );
      final text = AgentComposer.systemText(agent, [
        skill(
          's1',
          'Rubric',
          instructions: 'Score it.\n\n### Reference\nBand 7',
        ),
        skill('s2', 'Cite', instructions: 'Cite sources.'),
      ]);
      expect(
        text,
        'Be patient.\n\n# Skills\n\n## Rubric\nScore it.\n\n### Reference\n'
        'Band 7\n\n## Cite\nCite sources.',
      );
    });

    test('empty parts are left out, and user Markdown is kept as written', () {
      const agent = Agent(
        id: 'a',
        name: 'T',
        surface: AgentSurface.chat,
        systemPrompt: '# My rules\n- one',
      );
      expect(
        AgentComposer.systemText(agent, [
          skill('s', 'Empty', instructions: ''),
        ]),
        '# My rules\n- one',
      );
      const blank = Agent(id: 'b', name: 'B', surface: AgentSurface.chat);
      expect(AgentComposer.systemText(blank, const []), isEmpty);
    });

    test('a description is never sent', () {
      const agent = Agent(id: 'a', name: 'T', surface: AgentSurface.chat);
      final s = const Skill(
        id: 's',
        name: 'N',
        description: 'SECRET-LIBRARY-NOTE',
        instructions: 'x',
      );
      expect(AgentComposer.systemText(agent, [s]), isNot(contains('SECRET')));
    });

    test('nothing is shortened, however large', () {
      final big = 'x' * 500000;
      const agent = Agent(id: 'a', name: 'T', surface: AgentSurface.chat);
      final text = AgentComposer.systemText(agent, [
        skill('s', 'Big', instructions: big),
      ]);
      expect(text, contains(big));
    });
  });

  group('checker', () {
    const checker = AgentChecker();
    final ctx = CheckContext(
      agents: const {},
      skills: {'s1': skill('s1', 'Cite sources')},
      modelNames: const {'gpt-4o'},
    );

    Map<String, Object?> agentDoc(Map<String, Object?> body) => {
      'format': AgentSchema.agentFormat,
      'agent': {
        'identity': {'name': 'Tutor'},
        ...body,
      },
    };

    test("AGT-24 an agent's description limit counts graphemes; a skill's "
        'allows 65,536 (owner, 2026-11-15)', () {
      for (final count in [160, 161]) {
        final description = List.filled(count, '👩‍💻').join();
        final agent = checker.check(
          agentDoc({
            'identity': {'name': 'Tutor', 'description': description},
          }),
          ctx,
          CheckMode.editor,
        );
        expect(
          agent.errors.where((e) => e.path.endsWith('description')),
          count == 160 ? isEmpty : isNotEmpty,
        );
        final skill = checker.check(
          <String, Object?>{
            'format': AgentSchema.skillFormat,
            'name': 'New',
            'description': description,
          },
          ctx,
          CheckMode.editor,
        );
        expect(
          skill.errors.where((e) => e.path.endsWith('description')),
          isEmpty,
        );
      }
    });

    test('a valid document passes', () {
      final r = checker.check(
        agentDoc({
          'instructions': 'Be kind.',
          'settings': {
            'temperature': 0.3,
            'tools': ['web'],
          },
          'skills': [
            {'ref': 's1'},
            {
              'new': {'name': 'Rubric', 'instructions': 'Score.'},
            },
          ],
        }),
        ctx,
        CheckMode.workshop,
      );
      expect(r.errors, isEmpty);
    });

    test('invalid JSON, unknown format and a missing name are errors', () {
      expect(checker.checkJson('{', ctx, CheckMode.workshop).ok, isFalse);
      expect(
        checker
            .check({'format': 'x/9'}, ctx, CheckMode.workshop)
            .errors
            .single
            .path,
        'format',
      );
      final r = checker.check(
        {
          'format': AgentSchema.agentFormat,
          'agent': {'identity': <String, Object?>{}},
        },
        ctx,
        CheckMode.workshop,
      );
      expect(r.errors.map((e) => e.path), contains('agent.identity.name'));
    });

    test('a name with a line break is rejected', () {
      final r = checker.check(
        {'format': AgentSchema.skillFormat, 'name': 'Two\nlines'},
        ctx,
        CheckMode.workshop,
      );
      expect(r.errors.single.message, contains('line break'));
    });

    test('unknown settings keys and tools are rejected (safety)', () {
      final r = checker.check(
        agentDoc({
          'settings': {
            'agentEditing': true,
            'tools': ['browser', 'agents_list'],
          },
        }),
        ctx,
        CheckMode.workshop,
      );
      final paths = r.errors.map((e) => e.path).toList();
      expect(paths, contains('agent.settings.agentEditing'));
      expect(paths, contains('agent.settings.tools[0]'));
      expect(paths, contains('agent.settings.tools[1]'));
    });

    test('a ref to a missing skill is an error with its path', () {
      final r = checker.check(
        agentDoc({
          'skills': [
            {'ref': 'nope'},
          ],
        }),
        ctx,
        CheckMode.workshop,
      );
      expect(r.errors.single.path, 'agent.skills[0].ref');
    });

    test(
      'a new skill named like a library skill is an error, ignoring case',
      () {
        final r = checker.check(
          agentDoc({
            'skills': [
              {
                'new': {'name': 'CITE SOURCES', 'instructions': 'x'},
              },
            ],
          }),
          ctx,
          CheckMode.workshop,
        );
        expect(r.errors.single.path, 'agent.skills[0].new.name');
        // On import the user is asked instead.
        expect(
          checker
              .check(
                agentDoc({
                  'skills': [
                    {
                      'new': {'name': 'cite sources', 'instructions': 'x'},
                    },
                  ],
                }),
                ctx,
                CheckMode.import,
              )
              .errors,
          isEmpty,
        );
      },
    );

    test(
      'the model is checked only on import, and never from the Workshop',
      () {
        final doc = agentDoc({
          'model': {'name': 'gpt-9'},
        });
        expect(checker.check(doc, ctx, CheckMode.workshop).warnings, isEmpty);
        final imported = checker.check(doc, ctx, CheckMode.import);
        expect(imported.errors, isEmpty);
        expect(imported.warnings.single.path, 'agent.model');
      },
    );

    test('size is a warning that never blocks', () {
      final r = checker.check(
        agentDoc({'instructions': 'x' * 400000}),
        ctx,
        CheckMode.workshop,
      );
      expect(r.ok, isTrue);
      expect(r.warnings.single.message, contains('every message'));
    });
  });

  group('loader', () {
    test('a save keeps the previous version as a revision', () async {
      final a = await loader.saveAgent(
        const Agent(
          id: 'a1',
          name: 'Tutor',
          surface: AgentSurface.chat,
          systemPrompt: 'v1',
        ),
      );
      expect((await repo.revisionsFor('agent', 'a1')), isEmpty);
      await loader.saveAgent(a.copyWith(systemPrompt: 'v2'));
      final revs = await repo.revisionsFor('agent', 'a1');
      expect(revs, hasLength(1));
      expect(revs.single.source, 'manual');
      expect(revs.single.snapshot, contains('"v1"'));
    });

    test('restore round-trips and is itself undoable', () async {
      final a = await loader.saveAgent(
        const Agent(
          id: 'a1',
          name: 'Tutor',
          surface: AgentSurface.chat,
          systemPrompt: 'v1',
        ),
      );
      await loader.saveAgent(a.copyWith(systemPrompt: 'v2'));
      final rev = (await repo.revisionsFor('agent', 'a1')).single;
      await loader.restoreRevision(rev);
      expect((await repo.byId('a1'))!.systemPrompt, 'v1');
      final revs = await repo.revisionsFor('agent', 'a1');
      expect(revs.first.source, 'restore');
      expect(revs.first.snapshot, contains('"v2"'));
    });

    test("a Draw agent's prompt is kept in history and restored", () async {
      final a = await loader.saveAgent(
        const Agent(
          id: 'd1',
          name: 'Painter',
          surface: AgentSurface.draw,
          promptPrefix: 'watercolour',
        ),
      );
      await loader.saveAgent(a.copyWith(promptPrefix: 'oil paint'));
      final rev = (await repo.revisionsFor('agent', 'd1')).single;
      expect(rev.snapshot, contains('watercolour'));
      await loader.restoreRevision(rev);
      final restored = (await repo.byId('d1'))!;
      expect(restored.promptPrefix, 'watercolour');
      expect(restored.surface, AgentSurface.draw);
      expect(
        (await repo.revisionsFor('agent', 'd1')).first.snapshot,
        contains('oil paint'),
        reason: 'the restore itself is undoable',
      );
    });

    test('only the newest 20 revisions are kept', () async {
      var a = await loader.saveAgent(
        const Agent(id: 'a1', name: 'T', surface: AgentSurface.chat),
      );
      for (var i = 0; i < 25; i++) {
        a = await loader.saveAgent(a.copyWith(systemPrompt: 'v$i'));
      }
      // Each save keeps the version before it: the first, then v0 to v23.
      // The newest 20, newest first, are v23 down to v4.
      final kept = [
        for (final r in await repo.revisionsFor('agent', 'a1'))
          AgentSchema.parseAgent(AgentSchema.decode(r.snapshot)).instructions,
      ];
      expect(kept, [for (var i = 23; i >= 4; i--) 'v$i']);
    });

    test('a failed check writes nothing', () async {
      await expectLater(
        loader.saveAgent(
          const Agent(id: 'a1', name: '  ', surface: AgentSurface.chat),
        ),
        throwsA(isA<AgentLoadException>()),
      );
      expect(await repo.all(), isEmpty);
    });

    test(
      'applying a document creates its new skills and keeps their order',
      () async {
        await loader.saveSkill(skill('s1', 'Cite sources'));
        final agent = await loader.applyAgentDocument({
          'format': AgentSchema.agentFormat,
          'agent': {
            'identity': {'name': 'Researcher', 'avatar': '🔎'},
            'instructions': 'Research.',
            'settings': {
              'tools': {'web': true},
            },
            'skills': [
              {
                'new': {'name': 'Plain language', 'instructions': 'Be plain.'},
              },
              {'ref': 's1'},
            ],
          },
        }, source: RevisionSource.ai);
        expect(agent.name, 'Researcher');
        expect(agent.avatar, '🔎');
        expect(agent.settings.tools, {'web': true});
        final names = [
          for (final id in agent.skillIds) (await repo.skillById(id))!.name,
        ];
        expect(names, ['Plain language', 'Cite sources']);
      },
    );

    test('a document cannot redirect itself to another agent', () async {
      await loader.saveAgent(
        const Agent(id: 'victim', name: 'Keep me', surface: AgentSurface.chat),
      );
      await loader.saveAgent(
        const Agent(id: 'target', name: 'Edit me', surface: AgentSurface.chat),
      );
      await loader.applyAgentDocument(
        {
          'format': AgentSchema.agentFormat,
          'agent': {
            'id': 'victim',
            'identity': {'name': 'Changed'},
          },
        },
        source: RevisionSource.ai,
        targetId: 'target',
      );
      expect((await repo.byId('victim'))!.name, 'Keep me');
      expect((await repo.byId('target'))!.name, 'Changed');
    });

    test('a proposal never changes the pinned model', () async {
      final a = await loader.saveAgent(
        const Agent(
          id: 'a1',
          name: 'T',
          surface: AgentSurface.chat,
          modelRef: 'p/m',
        ),
      );
      await loader.applyAgentDocument(
        {
          'format': AgentSchema.agentFormat,
          'agent': {
            'identity': {'name': 'T'},
            'model': {'name': 'other'},
          },
        },
        source: RevisionSource.ai,
        targetId: a.id,
      );
      expect((await repo.byId('a1'))!.modelRef, 'p/m');
    });

    test('an import conflict blocks until the user chooses', () async {
      await loader.saveSkill(skill('s1', 'Cite', instructions: 'mine'));
      final doc = {
        'format': AgentSchema.agentFormat,
        'agent': {
          'identity': {'name': 'Imported'},
          'skills': [
            {
              'new': {'name': 'cite', 'instructions': 'theirs'},
            },
          ],
        },
      };
      await expectLater(
        loader.applyAgentDocument(
          doc,
          source: RevisionSource.import,
          mode: CheckMode.import,
        ),
        throwsA(isA<AgentLoadException>()),
      );
      expect(await repo.all(), isEmpty, reason: 'nothing written');
      expect((await repo.allSkills()).map((s) => (s.id, s.instructions)), [
        ('s1', 'mine'),
      ], reason: 'nothing written');

      final kept = await loader.applyAgentDocument(
        doc,
        source: RevisionSource.import,
        mode: CheckMode.import,
        conflicts: {'cite': SkillConflictChoice.keepMine},
      );
      expect(kept.skillIds, ['s1']);
      expect((await repo.skillById('s1'))!.instructions, 'mine');

      await loader.applyAgentDocument(
        doc,
        source: RevisionSource.import,
        mode: CheckMode.import,
        conflicts: {'cite': SkillConflictChoice.useImported},
      );
      expect((await repo.skillById('s1'))!.instructions, 'theirs');
      expect(
        (await repo.revisionsFor('skill', 's1')).first.snapshot,
        contains('"mine"'),
        reason: 'the overwritten skill can be brought back',
      );
    });

    // AGT-59 line 14: the whole change or nothing, for a refusal after the
    // loader's first write (its first new skill), not only before it.
    test('an import refused after its first new skill was written leaves '
        'nothing behind', () async {
      await loader.saveSkill(skill('mine', 'Cite', instructions: 'Mine.'));
      await expectLater(
        loader.applyAgentDocument(
          {
            'format': AgentSchema.agentFormat,
            'agent': {
              'identity': {'name': 'Researcher'},
              'skills': [
                {
                  'new': {'name': 'Fresh', 'instructions': 'New.'},
                },
                {
                  'new': {'name': 'cite', 'instructions': 'Theirs.'},
                },
              ],
            },
          },
          source: RevisionSource.import,
          mode: CheckMode.import,
        ),
        throwsA(isA<AgentLoadException>()),
      );
      expect((await repo.allSkills()).map((s) => s.name), ['Cite']);
      expect(await repo.all(), isEmpty);
    });

    test('same name and same content is reused silently', () async {
      await loader.saveSkill(skill('s1', 'Cite', instructions: 'same'));
      final a = await loader.applyAgentDocument(
        {
          'format': AgentSchema.agentFormat,
          'agent': {
            'identity': {'name': 'I'},
            'skills': [
              {
                'new': {
                  'name': 'Cite',
                  'avatar': '',
                  'description': '',
                  'instructions': 'same',
                },
              },
            ],
          },
        },
        source: RevisionSource.import,
        mode: CheckMode.import,
      );
      expect(a.skillIds, ['s1']);
      expect(await repo.allSkills(), hasLength(1));
    });

    test('deleting a skill removes it from every agent, undoably', () async {
      await loader.saveSkill(skill('s1', 'Cite'));
      await loader.saveAgent(
        const Agent(
          id: 'a1',
          name: 'T',
          surface: AgentSurface.chat,
          skillIds: ['s1'],
        ),
      );
      await loader.deleteSkill('s1');
      expect((await repo.byId('a1'))!.skillIds, isEmpty);
      expect(await repo.skillById('s1'), isNull);
      expect(
        (await repo.revisionsFor('agent', 'a1')).single.snapshot,
        contains('"ref"'),
      );
    });

    test(
      'restoring a skill revision leaves which agents have it alone',
      () async {
        final s = await loader.saveSkill(
          skill('s1', 'Cite', instructions: 'v1'),
        );
        await loader.saveAgent(
          const Agent(
            id: 'a1',
            name: 'T',
            surface: AgentSurface.chat,
            skillIds: ['s1'],
          ),
        );
        await loader.saveSkill(s.copyWith(instructions: 'v2'));
        await loader.saveAgent(
          (await repo.byId('a1'))!.copyWith(skillIds: const []),
        );
        final rev = (await repo.revisionsFor('skill', 's1')).single;
        await loader.restoreRevision(rev);
        expect((await repo.skillById('s1'))!.instructions, 'v1');
        expect((await repo.byId('a1'))!.skillIds, isEmpty);
      },
    );

    test('origin records who created an agent and never changes', () async {
      final a = await loader.applyAgentDocument(
        {
          'format': AgentSchema.agentFormat,
          'agent': {
            'identity': {'name': 'From AI'},
          },
        },
        source: RevisionSource.ai,
        origin: AgentOrigin.ai,
      );
      await loader.saveAgent(a.copyWith(name: 'Hand edited'));
      expect((await repo.byId(a.id))!.origin, AgentOrigin.ai);
    });
  });

  group('schema', () {
    test('emit → parse → emit is identical', () {
      const agent = Agent(
        id: 'a1',
        name: 'Tutor',
        surface: AgentSurface.chat,
        systemPrompt: 'Be kind.',
        avatar: '🧑‍🏫',
        description: 'Helps.',
        modelRef: 'p1/gpt-4o',
        settings: AgentSettings(
          temperature: 0.4,
          temperatureSet: true,
          reasoningEffort: ReasoningEffort.high,
          reasoningEffortSet: true,
          tools: {'web': true},
        ),
        skillIds: ['s1'],
      );
      final first = AgentSchema.emitAgent(agent);
      final parsed = AgentSchema.parseAgent(first);
      final again = AgentSchema.emitAgent(
        parsed.toAgent(id: 'a1', skillIds: ['s1'], modelRef: 'p1/gpt-4o'),
      );
      expect(jsonEncode(again), jsonEncode(first));
      // The provider id never leaves the device in a document.
      expect(jsonEncode(first), isNot(contains('p1/')));
    });
  });
}
