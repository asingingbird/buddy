import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/chat/chat_controller.dart' show DocAttachment;
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/services/mcp/buddy_agents_server.dart';
import 'package:buddy/services/mcp/mcp_server.dart';
import 'package:buddy/services/settings/title_model_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _WorkshopPaths extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _WorkshopPaths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

/// The Workshop (design §7): the internal `buddy.agents` MCP server, the
/// built-in helper's turn with its tools always on, proposals that never save
/// on their own, Apply through the loader, and sessions kept apart from chat.
void main() {
  group('buddy.agents server', () {
    late List<ProposalDraft> proposed;
    late BuddyAgentsServer server;

    setUp(() {
      proposed = [];
      server = BuddyAgentsServer(
        library: () => const AgentLibrary(
          agents: [
            Agent(
              id: 'a1',
              name: 'Tutor',
              surface: AgentSurface.chat,
              modelRef: 'secret-provider/gpt-x',
              skillIds: ['s1'],
            ),
            Agent(
              id: 'd1',
              name: 'Painter',
              surface: AgentSurface.draw,
              systemPrompt: 'Preserved hidden chat rules.',
              promptPrefix: 'Paint in ink.',
              modelRef: 'secret-provider/image-x',
              settings: AgentSettings(draw: {'quality': null, 'n': 2}),
              skillIds: ['s1'],
            ),
          ],
          skills: [
            Skill(
              id: 's1',
              name: 'Cite',
              description: 'Library metadata.',
              instructions:
                  'Cite.\n\n### Reference\nKeep [sources](https://example.com).',
            ),
          ],
        ),
        onPropose: (d) {
          proposed.add(d);
          return d.id;
        },
      );
    });

    test('lists exactly the documented tools, with no save tool', () {
      expect(server.listTools().map((t) => t['name']), [
        'agents_list',
        'agent_get',
        'skills_list',
        'skill_get',
        'tools_list',
        // Requests 32/35: the user's added servers, by id, for an agent.
        'mcp_servers_list',
        'schema_get',
        'document_check',
        'document_propose',
        // UNDO-AI.2 A (owner, 2026-11-20): a deletion the user applies; it
        // deletes nothing itself.
        'item_delete_propose',
        // Request 35: a server card the user sets up in Settings; it adds
        // nothing itself.
        'mcp_server_propose',
      ]);
    });

    test('reads Chat and Draw agents without private model details', () async {
      final list = await server.callTool('agents_list', {});
      final names = [
        for (final a in (list.structured! as Map)['agents'] as List)
          (a as Map)['name'],
      ];
      expect(names, ['Tutor', 'Painter']);
      final doc = await server.callTool('agent_get', {'id': 'a1'});
      expect(doc.asText, isNot(contains('secret-provider')));
      expect(doc.asText, isNot(contains('gpt-x')));
      final draw = await server.callTool('agent_get', {'id': 'd1'});
      expect(draw.isError, isFalse);
      // The format as the helper reads it, without the app's name (owner,
      // 2026-11-26).
      expect((draw.structured! as Map)['format'], AgentSchema.modelAgentFormat);
      expect(((draw.structured! as Map)['agent'] as Map)['surface'], 'draw');
    });

    test('inputs are checked against their schemas', () async {
      expect((await server.callTool('agent_get', {})).isError, isTrue);
      expect((await server.callTool('agent_get', {'id': 7})).isError, isTrue);
      expect(
        (await server.callTool('schema_get', {'kind': 'bogus'})).isError,
        isTrue,
      );
    });

    test(
      'a failing document is returned with problems, never proposed',
      () async {
        final r = await server.callTool('document_propose', {
          'document': {
            'format': 'buddy.agent/2',
            'agent': {'identity': <String, Object?>{}},
          },
          'summary': 'x',
        });
        expect(r.isError, isTrue);
        expect(proposed, isEmpty);
      },
    );

    test('a valid document is handed over, not saved', () async {
      final r = await server.callTool('document_propose', {
        'document': {
          'format': 'buddy.agent/2',
          'agent': {
            'identity': {'name': 'Coach'},
          },
        },
        'summary': 'A coach.',
      });
      expect(r.isError, isFalse);
      expect(proposed.single.summary, 'A coach.');
    });

    test(
      'current schemas expose one Markdown body and Draw defaults',
      () async {
        final skill =
            (await server.callTool('schema_get', {'kind': 'skill'})).structured!
                as Map;
        expect(skill['title'], AgentSchema.modelSkillFormat);
        expect(
          (skill['properties'] as Map).keys,
          unorderedEquals([
            'format',
            'id',
            'name',
            'avatar',
            'description',
            'instructions',
          ]),
        );
        expect(skill['additionalProperties'], isFalse);
        final agent =
            (await server.callTool('schema_get', {'kind': 'agent'})).structured!
                as Map;
        expect(agent['title'], AgentSchema.modelAgentFormat);
        final body =
            ((agent['properties'] as Map)['agent'] as Map)['properties'] as Map;
        expect(((body['surface'] as Map)['enum'] as List), ['chat', 'draw']);
        expect(body.containsKey('model'), isFalse);
        final settings = (body['settings'] as Map)['properties'] as Map;
        expect((settings['reasoningEffort'] as Map)['enum'], [
          for (final effort in ReasoningEffort.values) effort.name,
          null,
        ]);
        final draw = (settings['draw'] as Map)['properties'] as Map;
        expect(
          draw.keys,
          unorderedEquals(['size', 'aspectRatio', 'imageSize', 'quality', 'n']),
        );
        for (final key in ['size', 'aspectRatio', 'imageSize', 'quality']) {
          expect((draw[key] as Map)['type'], ['string', 'null']);
        }
        expect((draw['n'] as Map)['enum'], [1, 2, 3, 4, null]);
        final items = (body['skills'] as Map)['items'] as Map;
        final inline =
            (((items['oneOf'] as List)[1] as Map)['properties'] as Map)['new']
                as Map;
        expect(inline['required'], ['name']);
        expect((inline['properties'] as Map).containsKey('knowledge'), isFalse);
        expect((inline['properties'] as Map).containsKey('tools'), isFalse);
      },
    );

    test('skill reads return intact Markdown without hidden grants', () async {
      final skill =
          (await server.callTool('skill_get', {'id': 's1'})).structured! as Map;
      expect(skill['format'], AgentSchema.modelSkillFormat);
      expect(
        skill['instructions'],
        'Cite.\n\n### Reference\nKeep [sources](https://example.com).',
      );
      expect(skill.containsKey('knowledge'), isFalse);
      expect(skill.containsKey('tools'), isFalse);
      expect(skill['version'], isA<String>());
      final listed =
          (await server.callTool('skills_list', {})).structured! as Map;
      expect(
        ((listed['skills'] as List).single as Map).containsKey('tools'),
        isFalse,
      );
      final draw =
          (await server.callTool('agent_get', {'id': 'd1'})).structured! as Map;
      final body = draw['agent'] as Map;
      expect(body['instructions'], 'Paint in ink.');
      expect(body['settings'], {
        'draw': {'quality': null, 'n': 2},
      });
      expect(body.containsKey('model'), isFalse);
      expect(jsonEncode(draw), isNot(contains('Preserved hidden chat rules.')));
      expect(jsonEncode(draw), isNot(contains('secret-provider')));
    });

    test(
      'check and propose accept only the current Markdown skill shape',
      () async {
        final document = <String, Object?>{
          'format': AgentSchema.skillFormat,
          'name': 'New Markdown',
          'instructions':
              '# Rules\n\nUse **Markdown**.\n\n### Reference\nFacts.',
        };
        final checked = await server.callTool('document_check', {
          'document': document,
        });
        expect((checked.structured! as Map)['ok'], isTrue);
        final result = await server.callTool('document_propose', {
          'document': document,
          'summary': 'Keep all source text together.',
        });
        expect(result.isError, isFalse);
        expect(proposed.single.document, document);
        for (final obsolete in <Map<String, Object?>>[
          {'knowledge': 'Second body'},
          {
            'tools': ['web'],
          },
          {'format': 'buddy.skill/1'},
        ]) {
          final invalid = {...document, ...obsolete};
          final check = await server.callTool('document_check', {
            'document': invalid,
          });
          expect((check.structured! as Map)['ok'], isFalse);
          expect(
            (await server.callTool('document_propose', {
              'document': invalid,
              'summary': 'Must not propose.',
            })).isError,
            isTrue,
          );
        }
        expect(proposed, hasLength(1));
        final inline = await server.callTool('document_check', {
          'document': {
            'format': AgentSchema.agentFormat,
            'agent': {
              'identity': {'name': 'No hidden grants'},
              'skills': [
                {
                  'new': {
                    'name': 'Invalid inline',
                    'tools': ['web'],
                  },
                },
              ],
            },
          },
        });
        expect((inline.structured! as Map)['ok'], isFalse);
      },
    );

    test('Draw proposals validate defaults without Chat tool grants', () async {
      final read =
          (await server.callTool('agent_get', {'id': 'd1'})).structured! as Map;
      final document = <String, Object?>{
        'format': AgentSchema.agentFormat,
        'agent': {
          'id': 'd1',
          'surface': 'draw',
          'identity': {'name': 'Painter'},
          'instructions': 'Paint a forest.',
          'settings': {
            'draw': {
              'aspectRatio': '16:9',
              'imageSize': null,
              'quality': 'high',
              'n': 4,
            },
          },
          'skills': [
            {'ref': 's1'},
          ],
        },
      };
      final check = await server.callTool('document_check', {
        'document': document,
      });
      expect((check.structured! as Map)['ok'], isTrue);
      final proposal = await server.callTool('document_propose', {
        'document': document,
        'baseVersion': read['version'],
        'summary': 'Landscape defaults and Markdown style.',
      });
      expect(proposal.isError, isFalse);
      // What the helper read, its format in full again.
      expect(
        proposed.single.baseSnapshot,
        AgentSchema.fromModel({...read}..remove('version')),
      );
      final body = document['agent']! as Map<String, Object?>;
      for (final settings in <Map<String, Object?>>[
        {
          'draw': {'n': '2'},
        },
        {
          'draw': {'n': 5},
        },
        {
          'draw': {'quality': true},
        },
        {
          'draw': {'unknown': null},
        },
        {'draw': null},
        {
          'tools': {'web': true},
        },
        {'temperature': 0.5},
        {'reasoningEffort': 'high'},
      ]) {
        final invalid = {
          ...document,
          'agent': {...body, 'settings': settings},
        };
        final result = await server.callTool('document_check', {
          'document': invalid,
        });
        expect((result.structured! as Map)['ok'], isFalse, reason: '$settings');
      }
      for (final n in <int?>[null, 1, 2, 3, 4]) {
        final result = await server.callTool('document_check', {
          'document': {
            ...document,
            'agent': {
              ...body,
              'settings': {
                'draw': {'size': null, 'n': n},
              },
            },
          },
        });
        expect((result.structured! as Map)['ok'], isTrue, reason: 'n=$n');
      }
    });

    test('skill edits require a remembered current version', () async {
      var skill = Skill(
        id: 'versioned',
        name: 'Versioned',
        instructions: 'Original Markdown.',
        updatedAt: DateTime.fromMillisecondsSinceEpoch(100),
      );
      final drafts = <ProposalDraft>[];
      final versioned = BuddyAgentsServer(
        library: () => AgentLibrary(agents: const [], skills: [skill]),
        onPropose: (draft) {
          drafts.add(draft);
          return draft.id;
        },
      );
      final document = {
        ...AgentSchema.emitSkill(skill),
        'instructions': 'Updated Markdown.',
      };
      final arguments = <String, Object?>{
        'document': document,
        'summary': 'Update',
      };
      expect(
        (await versioned.callTool('document_propose', arguments)).isError,
        isTrue,
      );
      final read =
          (await versioned.callTool('skill_get', {'id': skill.id})).structured!
              as Map;
      skill = Skill(
        id: skill.id,
        name: skill.name,
        instructions: 'Changed outside Workshop.',
        updatedAt: DateTime.fromMillisecondsSinceEpoch(101),
      );
      expect(
        (await versioned.callTool('document_propose', {
          ...arguments,
          'baseVersion': read['version'],
        })).isError,
        isTrue,
      );
      expect(drafts, isEmpty);
      final fresh =
          (await versioned.callTool('skill_get', {'id': skill.id})).structured!
              as Map;
      versioned.rememberRead({
        'format': 'buddy.skill/1',
        'id': skill.id,
        'name': skill.name,
        'instructions': skill.instructions,
        'knowledge': '',
        'tools': ['web_search'],
      }, fresh['version'] as String);
      expect(
        (await versioned.callTool('document_propose', {
          ...arguments,
          'baseVersion': fresh['version'],
        })).isError,
        isFalse,
      );
      expect(drafts.single.baseVersion, fresh['version']);
      expect(drafts.single.baseSnapshot!['instructions'], skill.instructions);
      expect(drafts.single.baseSnapshot!['format'], AgentSchema.skillFormat);
      expect(drafts.single.baseSnapshot!.containsKey('knowledge'), isFalse);
      expect(drafts.single.baseSnapshot!.containsKey('tools'), isFalse);
    });

    test(
      'composed size counts the complete Markdown for Chat and Draw',
      () async {
        final markdown = '### Reference\n${List.filled(128001, 'x').join()}';
        for (final surface in ['chat', 'draw']) {
          final result = await server.callTool('document_check', {
            'document': {
              'format': AgentSchema.agentFormat,
              'agent': {
                'surface': surface,
                'identity': {'name': 'Large $surface'},
                'skills': [
                  {
                    'new': {'name': 'Full reference', 'instructions': markdown},
                  },
                ],
              },
            },
          });
          final checked = result.structured! as Map;
          expect(checked['ok'], isTrue);
          expect(
            (checked['warnings'] as List).map((w) => (w as Map)['path']),
            contains('agent'),
          );
        }
      },
    );

    test('tool names are namespaced for the model', () {
      expect(
        server.asBuddyTools().map((t) => t.name),
        everyElement(startsWith('workshop__')),
      );
    });

    test('schema validation helper', () {
      expect(
        McpServer.validateArgs(
          {
            'type': 'object',
            'properties': {
              'xs': {
                'type': 'array',
                'items': {'type': 'string'},
              },
            },
          },
          {
            'xs': ['a', 1],
          },
        ),
        contains('xs[1]'),
      );
    });
  });

  group('Workshop session', () {
    late AppDatabase db;
    late ProviderContainer c;
    late _ScriptedLlm llm;
    late _GatedSessionRepo gatedSessions;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      llm = _ScriptedLlm();
      gatedSessions = _GatedSessionRepo(db);
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(llm),
          sessionRepoProvider.overrideWithValue(gatedSessions),
          agentRepoProvider.overrideWithValue(_GatedAgentRepo(db)),
        ],
      );
      final repo = c.read(providerRepoProvider);
      await repo.upsertProvider(
        const ent.Provider(
          id: 'p1',
          name: 'P',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://example.com',
          keyRef: 'k',
        ),
      );
      await repo.upsertModel(
        const ent.Model(
          id: 'm1',
          providerId: 'p1',
          apiName: 'm1',
          displayName: 'M1',
          caps: ent.ModelCapabilities(tools: true),
        ),
      );
      await repo.upsertModel(
        const ent.Model(
          id: 'm2',
          providerId: 'p1',
          apiName: 'm2',
          displayName: 'No tools',
        ),
      );
      await c.read(providersControllerProvider.future);
      await c.read(agentRegistryProvider.future);
    });

    tearDown(() async {
      await pumpEventQueue();
      c.dispose();
      await db.close();
    });

    WorkshopController ctl() => c.read(workshopControllerProvider.notifier);
    WorkshopState st() => c.read(workshopControllerProvider);

    test(
      'helper current drafts carry /2 Markdown and Draw instructions',
      () async {
        c.listen(workshopControllerProvider, (_, _) {});
        const markdown =
            '# Rules\n\nKeep [links](https://example.com).\n\n### Reference\nFacts.';
        ctl().start(
          draftSkill: const Skill(
            id: 'unsaved',
            name: 'Markdown',
            description: 'Metadata',
            instructions: markdown,
          ),
        );
        llm.script = (_) => [const TextDelta('Ready.')];
        await ctl().send('Improve this source');
        Map<String, Object?> currentDocument() {
          final system = llm.requests
              .lastWhere((r) => r.extraTools.isNotEmpty)
              .messages
              .first
              .text;
          return AgentSchema.decode(
            system.substring(system.lastIndexOf('\n{') + 1),
          );
        }

        final skill = currentDocument();
        // As the helper reads it (owner, 2026-11-26: no app name).
        expect(skill['format'], AgentSchema.modelSkillFormat);
        expect(skill['instructions'], markdown);
        expect(skill.containsKey('knowledge'), isFalse);
        expect(skill.containsKey('tools'), isFalse);
        ctl().start(
          draftAgent: const Agent(
            id: 'unsaved-draw',
            name: 'Drawing',
            surface: AgentSurface.draw,
            systemPrompt: 'Preserved chat content.',
            promptPrefix: 'Draw with charcoal.',
            modelRef: 'private/image-model',
            settings: AgentSettings(draw: {'quality': null, 'n': 2}),
          ),
        );
        await ctl().send('Improve this drawing preset');
        final draw = currentDocument();
        expect(draw['format'], AgentSchema.modelAgentFormat);
        final body = draw['agent'] as Map;
        expect(body['surface'], 'draw');
        expect(body['instructions'], 'Draw with charcoal.');
        expect(body['settings'], {
          'draw': {'quality': null, 'n': 2},
        });
        expect(body.containsKey('model'), isFalse);
        expect(jsonEncode(draw), isNot(contains('Preserved chat content.')));
      },
    );

    test(
      'Markdown conflicts untick one body and preserve concurrent metadata',
      () async {
        c.listen(workshopControllerProvider, (_, _) {});
        final loader = c.read(agentLoaderProvider);
        final base = await loader.saveSkill(
          const Skill(
            id: 'markdown-edit',
            name: 'Editable',
            instructions: 'Original\n\n### Reference\nFacts.',
          ),
        );
        await c.read(agentRegistryProvider.notifier).refresh();
        ctl().start(target: WorkshopTarget('skill', base.id));
        llm.script = (_) => [
          _call('workshop__document_propose', {
            'document': {
              'format': AgentSchema.skillFormat,
              'id': base.id,
              'name': base.name,
              'instructions': 'Revised\n\n### Reference\nFacts.',
            },
            'summary': 'Revise the Markdown rules.',
          }),
        ];
        await ctl().send('Revise the rules');
        final proposal = st().openProposal!;
        expect(ctl().sectionsOf(proposal), [ProposalSection.instructions]);
        await loader.saveSkill(
          base.copyWith(description: 'Changed elsewhere.'),
        );
        await c.read(agentRegistryProvider.notifier).refresh();
        expect(ctl().conflictsOf(proposal), isEmpty);
        final candidate = ctl().mergedDocument(proposal, {
          ProposalSection.instructions,
        });
        expect(candidate['description'], 'Changed elsewhere.');
        expect(candidate['instructions'], 'Revised\n\n### Reference\nFacts.');
        await loader.saveSkill(
          base.copyWith(
            description: 'Changed elsewhere.',
            instructions: 'Competing Markdown.',
          ),
        );
        await c.read(agentRegistryProvider.notifier).refresh();
        expect(ctl().conflictsOf(proposal), {ProposalSection.instructions});
        expect(ctl().checkedSections(proposal), isEmpty);
        final unchecked = ctl().mergedDocument(proposal, const {});
        expect(unchecked['instructions'], 'Competing Markdown.');
        expect(unchecked.containsKey('knowledge'), isFalse);
        expect(unchecked.containsKey('tools'), isFalse);
        ctl().setSectionChecked(proposal, ProposalSection.instructions, true);
        expect(
          await ctl().apply(proposal, ctl().checkedSections(proposal)),
          isTrue,
        );
        final saved = (await c.read(agentRepoProvider).skillById(base.id))!;
        expect(saved.description, 'Changed elsewhere.');
        expect(saved.instructions, 'Revised\n\n### Reference\nFacts.');
        final revision =
            (await c.read(agentRepoProvider).revisionsFor('skill', base.id))
                .first;
        final history = AgentSchema.decode(revision.snapshot);
        expect(revision.source, 'ai');
        expect(history['format'], AgentSchema.skillFormat);
        expect(history['instructions'], 'Competing Markdown.');
        expect(history.containsKey('knowledge'), isFalse);
        expect(history.containsKey('tools'), isFalse);
      },
    );

    test(
      'Draw omitted keys keep overrides, empty map clears, null means default',
      () async {
        c.listen(workshopControllerProvider, (_, _) {});
        final loader = c.read(agentLoaderProvider);
        final base = await loader.saveAgent(
          const Agent(
            id: 'draw-clear',
            name: 'Clear defaults',
            surface: AgentSurface.draw,
            promptPrefix: 'Draw.',
            settings: AgentSettings(draw: {'quality': 'low', 'n': 2}),
          ),
        );
        await c.read(agentRegistryProvider.notifier).refresh();
        ProposalPart proposal(Map<String, Object?> draw) => ProposalPart(
          id: 'draw-clear-proposal',
          summary: 'Change Draw defaults.',
          baseVersion: BuddyAgentsServer.versionOf(base.updatedAt),
          baseSnapshot: AgentSchema.emitAgent(base, includeModel: false),
          document: {
            'format': AgentSchema.agentFormat,
            'agent': {
              'id': base.id,
              'identity': {'name': base.name},
              'settings': {'draw': draw},
            },
          },
        );
        Map<String, Object?> drawOf(Map<String, Object?> document) =>
            Map<String, Object?>.from(
              ((document['agent'] as Map)['settings'] as Map)['draw'] as Map,
            );
        final defaultQuality = proposal({'quality': null});
        expect(
          drawOf(
            ctl().mergedDocument(defaultQuality, {ProposalSection.settings}),
          ),
          {'quality': null, 'n': 2},
        );
        final clear = proposal({});
        expect(drawOf(ctl().mergedDocument(clear, const {})), {
          'quality': 'low',
          'n': 2,
        });
        expect(
          drawOf(ctl().mergedDocument(clear, {ProposalSection.settings})),
          isEmpty,
        );
        await loader.saveAgent(
          base.copyWith(
            settings: const AgentSettings(draw: {'quality': null, 'n': 2}),
          ),
        );
        await c.read(agentRegistryProvider.notifier).refresh();
        expect(ctl().conflictsOf(defaultQuality), isEmpty);
        expect(ctl().conflictsOf(clear), {ProposalSection.settings});
        expect(await ctl().apply(clear, {ProposalSection.settings}), isTrue);
        expect(
          (await c.read(agentRepoProvider).byId(base.id))!.settings.draw,
          isEmpty,
        );
      },
    );

    for (final modelRef in <String?>[null, '', 'private/image-model']) {
      test(
        'Draw checked merges preserve model $modelRef and unrelated defaults',
        () async {
          c.listen(workshopControllerProvider, (_, _) {});
          final loader = c.read(agentLoaderProvider);
          final linked = await loader.saveSkill(
            const Skill(
              id: 'draw-style',
              name: 'Style',
              instructions: 'Use an ink wash.',
            ),
          );
          final base = await loader.saveAgent(
            Agent(
              id: 'draw-edit',
              name: 'Painter',
              surface: AgentSurface.draw,
              systemPrompt: 'Hidden chat rules stay intact.',
              promptPrefix: 'Original drawing rules.',
              modelRef: modelRef,
              settings: const AgentSettings(
                draw: {
                  'aspectRatio': '1:1',
                  'imageSize': '1K',
                  'quality': 'low',
                  'n': 1,
                },
              ),
            ),
          );
          await c.read(agentRegistryProvider.notifier).refresh();
          ctl().start(target: WorkshopTarget('agent', base.id));
          llm.script = (_) => [
            _call('workshop__document_propose', {
              'document': {
                'format': AgentSchema.agentFormat,
                'agent': {
                  'id': base.id,
                  'identity': {'name': base.name},
                  'instructions': 'Revised drawing rules.',
                  'model': {'name': 'must-not-apply'},
                  'settings': {
                    'draw': {'quality': null, 'n': 2},
                  },
                  'skills': [
                    {'ref': linked.id},
                  ],
                },
              },
              'summary': 'Drawing defaults and linked style.',
            }),
          ];
          await ctl().send('Revise the preset');
          final proposal = st().openProposal!;
          expect(ctl().sectionsOf(proposal), [
            ProposalSection.instructions,
            ProposalSection.settings,
            ProposalSection.skill(0),
          ]);
          await loader.saveAgent(
            base.copyWith(
              settings: const AgentSettings(
                draw: {
                  'aspectRatio': '1:1',
                  'imageSize': '2K',
                  'quality': 'low',
                  'n': 1,
                },
              ),
            ),
          );
          await c.read(agentRegistryProvider.notifier).refresh();
          expect(ctl().conflictsOf(proposal), isEmpty);
          final candidate = ctl().mergedDocument(proposal, {
            ProposalSection.settings,
          });
          final body = candidate['agent'] as Map;
          expect(body['surface'], 'draw');
          expect(body['instructions'], 'Original drawing rules.');
          expect(body['settings'], {
            'draw': {
              'aspectRatio': '1:1',
              'imageSize': '2K',
              'quality': null,
              'n': 2,
            },
          });
          expect(body['skills'], isEmpty);
          expect(body.containsKey('model'), isFalse);
          final draft =
              ctl().editorDraft(proposal, {
                    ProposalSection.instructions,
                    ProposalSection.skill(0),
                  })
                  as Agent;
          expect(draft.promptPrefix, 'Revised drawing rules.');
          expect(draft.systemPrompt, base.systemPrompt);
          expect(draft.skillIds, [linked.id]);
          expect(draft.modelRef, modelRef);
          await loader.saveAgent(
            base.copyWith(
              settings: const AgentSettings(
                draw: {
                  'aspectRatio': '1:1',
                  'imageSize': '2K',
                  'quality': 'low',
                  'n': 4,
                },
              ),
            ),
          );
          await c.read(agentRegistryProvider.notifier).refresh();
          expect(ctl().conflictsOf(proposal), {ProposalSection.settings});
          expect(
            ctl().checkedSections(proposal),
            isNot(contains(ProposalSection.settings)),
          );
          ctl().setSectionChecked(proposal, ProposalSection.settings, true);
          expect(
            await ctl().apply(proposal, {ProposalSection.settings}),
            isTrue,
          );
          final saved = (await c.read(agentRepoProvider).byId(base.id))!;
          expect(saved.surface, AgentSurface.draw);
          expect(saved.modelRef, modelRef);
          expect(saved.promptPrefix, base.promptPrefix);
          expect(saved.systemPrompt, base.systemPrompt);
          expect(saved.settings.draw, {
            'aspectRatio': '1:1',
            'imageSize': '2K',
            'quality': null,
            'n': 2,
          });
          expect(saved.skillIds, isEmpty);
        },
      );
    }

    test(
      'new Draw proposals apply instructions and selected live skills',
      () async {
        c.listen(workshopControllerProvider, (_, _) {});
        final style = await c
            .read(agentLoaderProvider)
            .saveSkill(
              const Skill(
                id: 'new-draw-style',
                name: 'New style',
                instructions: 'Use clean lines.',
              ),
            );
        await c.read(agentRegistryProvider.notifier).refresh();
        ctl().start();
        llm.script = (_) => [
          _call('workshop__document_propose', {
            'document': {
              'format': AgentSchema.agentFormat,
              'agent': {
                'surface': 'draw',
                'identity': {'name': 'New painter'},
                'instructions': 'Draw a study.',
                'settings': {
                  'draw': {'size': null, 'quality': null, 'n': 2},
                },
                'skills': [
                  {'ref': style.id},
                ],
              },
            },
            'summary': 'A reusable image preset.',
          }),
        ];
        await ctl().send('Create a drawing preset');
        final proposal = st().openProposal!;
        expect(
          await ctl().apply(proposal, ctl().sectionsOf(proposal).toSet()),
          isTrue,
        );
        final saved = (await c.read(agentRepoProvider).all()).single;
        expect(saved.surface, AgentSurface.draw);
        expect(saved.promptPrefix, 'Draw a study.');
        expect(saved.systemPrompt, isEmpty);
        expect(saved.skillIds, [style.id]);
        expect(saved.settings.draw, {'size': null, 'quality': null, 'n': 2});
        expect(saved.settings.tools, isEmpty);
      },
    );

    test(
      'saved /1 skill proposals upgrade once and retain their edit base',
      () async {
        c.listen(workshopControllerProvider, (_, _) {});
        final base = await c
            .read(agentLoaderProvider)
            .saveSkill(
              const Skill(
                id: 'legacy-skill',
                name: 'Legacy source',
                instructions: 'Rules.\n\n### Reference\nOriginal facts.',
              ),
            );
        await c.read(agentRegistryProvider.notifier).refresh();
        final version = BuddyAgentsServer.versionOf(base.updatedAt);
        final legacy = ProposalPart(
          id: 'legacy-proposal',
          summary: 'Update references.',
          baseVersion: version,
          document: {
            'format': 'buddy.skill/1',
            'id': base.id,
            'name': base.name,
            'instructions': 'Rules.',
            'knowledge': 'New facts.',
            'tools': ['web_search'],
          },
          baseSnapshot: {
            'format': 'buddy.skill/1',
            'id': base.id,
            'name': base.name,
            'instructions': 'Rules.',
            'knowledge': 'Original facts.',
            'tools': ['web_search'],
          },
        );
        final sessions = c.read(sessionRepoProvider);
        await sessions.upsertSession(
          SessionRow(
            id: 'legacy-workshop',
            title: 'Legacy',
            defaultModelRef: 'p1/m1',
            kind: SessionKind.workshop,
            target: WorkshopTarget('skill', base.id).encode(),
            createdAt: 1,
            updatedAt: 1,
          ),
        );
        await sessions.insertMessage(
          StoredMessage(
            id: 'legacy-message',
            sessionId: 'legacy-workshop',
            createdAt: 1,
            message: Message(role: Role.assistant, parts: [legacy]),
          ),
        );
        await ctl().open('legacy-workshop');
        final proposal = st().openProposal!;
        expect(proposal.id, legacy.id);
        expect(proposal.summary, legacy.summary);
        expect(proposal.state, ProposalState.open);
        expect(proposal.baseVersion, version);
        expect(proposal.document['format'], AgentSchema.skillFormat);
        expect(
          proposal.document['instructions'],
          'Rules.\n\n### Reference\nNew facts.',
        );
        expect(proposal.baseSnapshot!['instructions'], base.instructions);
        expect(proposal.document.containsKey('knowledge'), isFalse);
        expect(proposal.document.containsKey('tools'), isFalse);
        expect(ctl().sectionsOf(proposal), [ProposalSection.instructions]);
        expect(ctl().conflictsOf(proposal), isEmpty);
        llm.script = (_) => [const TextDelta('Ready.')];
        await ctl().send('Review the updated references');
        final system = llm.requests
            .lastWhere((r) => r.extraTools.isNotEmpty)
            .messages
            .first
            .text;
        final current = AgentSchema.decode(
          system.substring(system.lastIndexOf('\n{') + 1),
        );
        expect(current['format'], AgentSchema.modelSkillFormat);
        expect(current['instructions'], proposal.document['instructions']);
        expect(
          await ctl().apply(proposal, {ProposalSection.instructions}),
          isTrue,
        );
        final saved = (await c.read(agentRepoProvider).skillById(base.id))!;
        expect(saved.instructions, proposal.document['instructions']);
        await pumpEventQueue();
        final stored = (await sessions.messagesFor(
          'legacy-workshop',
        )).first.message.parts.whereType<ProposalPart>().single;
        expect(stored.state, ProposalState.applied);
        expect(stored.document['format'], AgentSchema.skillFormat);
        expect(stored.baseVersion, version);
        ctl().start();
        await ctl().open('legacy-workshop');
        final reopened = st().messages.first.proposals.single;
        expect(reopened.document, stored.document);
        expect(reopened.baseSnapshot, proposal.baseSnapshot);
        expect(
          reopened.document['instructions'],
          'Rules.\n\n### Reference\nNew facts.',
        );
      },
    );

    test(
      'saved /1 agent inline skills and read bases upgrade together',
      () async {
        c.listen(workshopControllerProvider, (_, _) {});
        final sessions = c.read(sessionRepoProvider);
        final legacyDocument = <String, Object?>{
          'format': 'buddy.agent/1',
          'agent': {
            'identity': {'name': 'Legacy inline'},
            'instructions': 'Use the source.',
            'skills': [
              {
                'new': {
                  'name': 'Legacy source',
                  'instructions': '',
                  'knowledge': '# Facts\nEvidence.',
                  'tools': ['web_fetch'],
                },
              },
            ],
          },
        };
        await sessions.upsertSession(
          const SessionRow(
            id: 'legacy-inline',
            title: 'Inline',
            defaultModelRef: 'p1/m1',
            kind: SessionKind.workshop,
            createdAt: 1,
            updatedAt: 1,
          ),
        );
        await sessions.insertMessage(
          StoredMessage(
            id: 'inline-message',
            sessionId: 'legacy-inline',
            createdAt: 1,
            message: Message(
              role: Role.assistant,
              parts: [
                ProposalPart(
                  id: 'inline-proposal',
                  document: legacyDocument,
                  summary: 'Historical inline skill.',
                  baseVersion: 'historical-version',
                  baseSnapshot: legacyDocument,
                  state: ProposalState.discarded,
                ),
              ],
            ),
          ),
        );
        await ctl().open('legacy-inline');
        final proposal = st().messages.single.proposals.single;
        expect(proposal.state, ProposalState.discarded);
        expect(proposal.baseVersion, 'historical-version');
        expect(proposal.document['format'], AgentSchema.agentFormat);
        final body = proposal.document['agent'] as Map;
        final skill = ((body['skills'] as List).single as Map)['new'] as Map;
        expect(skill['instructions'], '### Reference\n# Facts\nEvidence.');
        expect(skill.containsKey('knowledge'), isFalse);
        expect(skill.containsKey('tools'), isFalse);
        expect(body['settings'], {
          'tools': {'web': true},
        });
        expect(proposal.baseSnapshot, proposal.document);
        ctl().start();
        await ctl().open('legacy-inline');
        expect(
          st().messages.single.proposals.single.document,
          proposal.document,
        );
      },
    );

    test('AGT-21 Workshop applies to a legacy Web library agent', () async {
      final repo = c.read(agentRepoProvider);
      await repo.upsert(
        const Agent(
          id: 'legacy',
          name: 'Legacy',
          surface: AgentSurface.chat,
          systemPrompt: 'Old instructions',
        ),
      );
      await db.customStatement('UPDATE agents SET settings = ? WHERE id = ?', [
        '{"tools":{"web_search":true,"web_fetch":false}}',
        'legacy',
      ]);
      c.invalidate(agentRegistryProvider);
      await c.read(agentRegistryProvider.future);
      c.listen(workshopControllerProvider, (_, _) {});
      ctl().start(target: const WorkshopTarget('agent', 'legacy'));
      llm.script = (_) => [
        _call('workshop__document_propose', {
          'document': {
            'format': 'buddy.agent/2',
            'agent': {
              'id': 'legacy',
              'identity': {'name': 'Legacy'},
              'instructions': 'New instructions',
            },
          },
          'summary': 'Update instructions',
        }),
      ];
      await ctl().send('Update instructions');
      final proposal = st().openProposal!;
      expect(
        await ctl().apply(proposal, {ProposalSection.instructions}),
        isTrue,
      );
      final saved = (await repo.byId('legacy'))!;
      expect(saved.systemPrompt, 'New instructions');
      expect(saved.settings.tools, {'web': true});
    });

    for (final current in <bool?>[null, false, true]) {
      test(
        'AGT-21 Workshop legacy defaults preserve new value $current',
        () async {
          final settings = c.read(settingsRepoProvider);
          await settings.setBool('workshop.webSearch', false);
          await settings.setBool('workshop.webFetch', true);
          if (current != null) {
            await settings.setBool('workshop.webEnabled', current);
          }
          c.listen(workshopControllerProvider, (_, _) {});
          ctl().start();
          await pumpEventQueue();
          expect(st().options.webEnabled, current ?? true);
          ctl().setWebEnabled(false);
          llm.script = (_) => [const TextDelta('off')];
          await ctl().send('No Web');
          expect(
            (llm.requests.last.webSearch, llm.requests.last.webFetch),
            (false, false),
          );
        },
      );
    }

    test('offers only tool-capable models', () {
      c.listen(workshopControllerProvider, (_, _) {});
      expect(ctl().toolModelRefs(), ['p1/m1']);
      ctl().start(preferredModel: 'p1/m2');
      expect(st().modelRef, 'p1/m1');
    });

    test('every turn offers the buddy.agents tools; a proposal saves '
        'nothing until Apply', () async {
      c.listen(workshopControllerProvider, (_, _) {});
      ctl().start();
      llm.script = (req) => [
        _call('workshop__document_propose', {
          'document': {
            'format': 'buddy.agent/2',
            'agent': {
              'identity': {'name': 'Coach', 'avatar': '🎤'},
              'instructions': 'Coach me.',
              'model': {'name': 'other'},
              'skills': [
                {
                  'new': {'name': 'Rubric', 'instructions': 'Score it.'},
                },
              ],
            },
          },
          'summary': 'A coach with a rubric.',
        }),
      ];
      await ctl().send('Make me a speaking coach');

      expect(
        llm.requests.first.extraTools.map((t) => t.name),
        contains('workshop__document_propose'),
      );
      final system = llm.requests.first.messages.first;
      expect(system.role, Role.system);
      expect(system.text, contains('Workshop helper'));
      final p = st().openProposal!;
      expect(p.summary, 'A coach with a rubric.');
      expect(await c.read(agentRepoProvider).all(), isEmpty);
      expect(ctl().proposedModel(p), isTrue);

      final ok = await ctl().apply(p, ctl().sectionsOf(p).toSet());
      expect(ok, isTrue);
      final agents = await c.read(agentRepoProvider).all();
      expect(agents.single.name, 'Coach');
      expect(agents.single.modelRef, isNull, reason: 'model never applied');
      expect(agents.single.origin, AgentOrigin.ai);
      expect(
        (await c.read(agentRepoProvider).allSkills()).single.name,
        'Rubric',
      );
      expect(st().openProposal, isNull);
    });

    test(
      'unticked parts stay as they were; Apply writes an ai revision',
      () async {
        c.listen(workshopControllerProvider, (_, _) {});
        final loader = c.read(agentLoaderProvider);
        await loader.saveAgent(
          const Agent(
            id: 'a1',
            name: 'Tutor',
            surface: AgentSurface.chat,
            systemPrompt: 'Old rules.',
            settings: AgentSettings(temperature: 0.2, temperatureSet: true),
          ),
        );
        await c.read(agentRegistryProvider.notifier).refresh();
        ctl().start(target: const WorkshopTarget('agent', 'a1'));
        llm.script = (_) => [
          _call('workshop__document_propose', {
            'document': {
              'format': 'buddy.agent/2',
              'agent': {
                'id': 'a1',
                'identity': {'name': 'Tutor'},
                'instructions': 'New rules.',
                'settings': {'temperature': 0.9},
              },
            },
            'summary': 'Warmer.',
          }),
        ];
        await ctl().send('Warmer please');
        final p = st().openProposal!;
        expect(
          ctl().sectionsOf(p),
          containsAll([ProposalSection.instructions, ProposalSection.settings]),
        );
        await ctl().apply(p, {ProposalSection.instructions});
        final a = (await c.read(agentRepoProvider).byId('a1'))!;
        expect(a.systemPrompt, 'New rules.');
        expect(a.settings.temperature, 0.2, reason: 'unticked, unchanged');
        final rev =
            (await c.read(agentRepoProvider).revisionsFor('agent', 'a1')).first;
        expect(rev.source, 'ai');
        expect(rev.note, 'Warmer please');
      },
    );

    test(
      'AGT26 discarded skill proposal gives helper rejected content',
      () async {
        c.listen(workshopControllerProvider, (_, _) {});
        ctl().start();
        llm.script = (_) => [
          _call('workshop__document_propose', {
            'document': {
              'format': AgentSchema.agentFormat,
              'agent': {
                'identity': {'name': 'Tutor'},
                'skills': [
                  {
                    'new': {
                      'name': 'Rejected rubric',
                      'instructions': 'Never grade generously.',
                    },
                  },
                ],
              },
            },
            'summary': 'Add rubric',
          }),
        ];
        await ctl().send('make tutor');
        ctl().discard(st().openProposal!);
        llm.script = (_) => [const TextDelta('new proposal')];
        await ctl().send('try again');
        final system = llm.requests
            .lastWhere((r) => r.extraTools.isNotEmpty)
            .messages
            .first
            .text;
        expect(system, contains('Rejected rubric'));
        expect(system, contains('Never grade generously.'));
        expect(system, contains('skill:0'));
      },
    );
    test(
      'REG183 a partly applied proposal reports only its rejected values',
      () async {
        c.listen(workshopControllerProvider, (_, _) {});
        final base = await c
            .read(agentLoaderProvider)
            .saveAgent(
              const Agent(
                id: 'a1',
                name: 'Tutor',
                surface: AgentSurface.chat,
                systemPrompt: 'Old rules.',
                settings: AgentSettings(temperature: 0.2, temperatureSet: true),
              ),
            );
        await c.read(agentRegistryProvider.notifier).refresh();
        ctl().start(target: WorkshopTarget('agent', base.id));
        llm.script = (_) => [
          _call('workshop__document_propose', {
            'document': {
              'format': AgentSchema.agentFormat,
              'agent': {
                'id': base.id,
                'identity': {'name': base.name},
                'instructions': 'APPLIED new rules.',
                'settings': {'temperature': 0.9},
              },
            },
            'summary': 'New rules, warmer.',
          }),
        ];
        await ctl().send('New rules and a warmer temperature');
        final proposal = st().openProposal!;
        expect(ctl().sectionsOf(proposal), [
          ProposalSection.instructions,
          ProposalSection.settings,
        ]);
        ctl().setSectionChecked(proposal, ProposalSection.settings, false);
        expect(
          await ctl().apply(proposal, ctl().checkedSections(proposal)),
          isTrue,
        );
        expect(
          (await c.read(agentRepoProvider).byId(base.id))!.systemPrompt,
          'APPLIED new rules.',
        );
        llm.script = (_) => [const TextDelta('Shorter.')];
        await ctl().send('Make it shorter');
        final system = llm.requests
            .lastWhere((r) => r.extraTools.isNotEmpty)
            .messages
            .first
            .text;
        final choices = system.substring(
          system.indexOf('# User proposal choices'),
          system.indexOf('# Working on'),
        );
        expect(choices, contains('"rejectedSections":["settings"]'));
        expect(choices, contains('0.9'));
        expect(choices, isNot(contains('APPLIED new rules.')));
      },
    );
    test(
      'AGT-31.4 Working on leaves out the open proposal\'s unticked sections',
      () async {
        c.listen(workshopControllerProvider, (_, _) {});
        final loader = c.read(agentLoaderProvider);
        await loader.saveSkill(
          const Skill(id: 's1', name: 'Cite', instructions: 'Cite.'),
        );
        final base = await loader.saveAgent(
          const Agent(
            id: 'a1',
            name: 'Tutor',
            surface: AgentSurface.chat,
            systemPrompt: 'Old rules.',
            settings: AgentSettings(temperature: 0.2, temperatureSet: true),
            skillIds: ['s1'],
          ),
        );
        await c.read(agentRegistryProvider.notifier).refresh();
        ctl().start(target: WorkshopTarget('agent', base.id));
        llm.script = (_) => [
          _call('workshop__document_propose', {
            'document': {
              'format': AgentSchema.agentFormat,
              'agent': {
                'id': base.id,
                'identity': {'name': base.name},
                'instructions': 'KEPT new rules.',
                'settings': {'temperature': 0.93},
                'skills': [
                  {
                    'new': {
                      'name': 'Unticked rubric',
                      'instructions': 'Grade.',
                    },
                  },
                ],
              },
            },
            'summary': 'New rules, warmer, a rubric instead of Cite.',
          }),
        ];
        await ctl().send('Rework it');
        final proposal = st().openProposal!;
        final unticked = [
          ProposalSection.settings,
          ProposalSection.skill(0),
          ProposalSection.removal('s1'),
        ];
        expect(ctl().sectionsOf(proposal), [
          ProposalSection.instructions,
          ...unticked,
        ]);
        for (final section in unticked) {
          ctl().setSectionChecked(proposal, section, false);
        }
        (String, String) context() {
          final system = llm.requests
              .lastWhere((r) => r.extraTools.isNotEmpty)
              .messages
              .first
              .text;
          final working = system.indexOf('# Working on');
          return (
            system.substring(
              system.indexOf('# User proposal choices'),
              working,
            ),
            system.substring(working),
          );
        }

        llm.script = (_) => [const TextDelta('Noted.')];
        await ctl().send('What do you build on?');
        final (choices, workingOn) = context();
        expect(workingOn, contains('KEPT new rules.'));
        // Unticked: once, as rejected, and nothing of them to build on (the
        // skill list is as Apply would leave it: Cite still linked).
        for (final value in ['0.93', 'Unticked rubric', '"skills"']) {
          expect(workingOn, isNot(contains(value)), reason: value);
        }
        expect(choices, contains('0.93'));
        expect(choices, contains('Unticked rubric'));
        expect(choices, contains('remove:s1'));
        // Ticked again, a section is something to build on again.
        ctl().setSectionChecked(
          st().openProposal!,
          ProposalSection.settings,
          true,
        );
        await ctl().send('And now?');
        expect(context().$2, contains('0.93'));
      },
    );
    test(
      'AGT-31.4 a skill proposal\'s unticked Instructions are not built on',
      () async {
        c.listen(workshopControllerProvider, (_, _) {});
        final skill = await c
            .read(agentLoaderProvider)
            .saveSkill(
              const Skill(id: 's1', name: 'Cite', instructions: 'Old.'),
            );
        await c.read(agentRegistryProvider.notifier).refresh();
        ctl().start(target: WorkshopTarget('skill', skill.id));
        llm.script = (_) => [
          _call('workshop__document_propose', {
            'document': {
              'format': AgentSchema.skillFormat,
              'id': skill.id,
              'name': 'KEPT name',
              'instructions': 'UNTICKED instructions.',
            },
            'summary': 'Rename and rewrite.',
          }),
        ];
        await ctl().send('Rework it');
        ctl().setSectionChecked(
          st().openProposal!,
          ProposalSection.instructions,
          false,
        );
        llm.script = (_) => [const TextDelta('Noted.')];
        await ctl().send('Go on');
        final system = llm.requests
            .lastWhere((r) => r.extraTools.isNotEmpty)
            .messages
            .first
            .text;
        final workingOn = system.substring(system.indexOf('# Working on'));
        expect(workingOn, contains('KEPT name'));
        expect(workingOn, isNot(contains('UNTICKED instructions.')));
      },
    );
    test('a newer proposal supersedes the open one', () async {
      c.listen(workshopControllerProvider, (_, _) {});
      ctl().start();
      Map<String, Object?> doc(String name) => {
        'document': {
          'format': 'buddy.agent/2',
          'agent': {
            'identity': {'name': name},
          },
        },
        'summary': name,
      };
      llm.script = (_) => [_call('workshop__document_propose', doc('One'))];
      await ctl().send('first');
      llm.script = (_) => [_call('workshop__document_propose', doc('Two'))];
      await ctl().send('second');
      final all = [for (final m in st().messages) ...m.proposals];
      expect(all.map((p) => p.state), [
        ProposalState.superseded,
        ProposalState.open,
      ]);
      expect(st().openProposal!.summary, 'Two');
    });

    test('sessions are saved as Workshop, never listed as chats, and '
        'reopen with their proposals', () async {
      c.listen(workshopControllerProvider, (_, _) {});
      ctl().start();
      llm.script = (_) => [
        _call('workshop__document_propose', {
          'document': {
            'format': 'buddy.agent/2',
            'agent': {
              'identity': {'name': 'Kept'},
            },
          },
          'summary': 'kept',
        }),
      ];
      await ctl().send('build one');
      final id = st().sessionId!;
      await pumpEventQueue();

      final sessions = c.read(sessionRepoProvider);
      expect(await sessions.allSessions(), isEmpty);
      expect(
        (await sessions.allSessions(kind: SessionKind.workshop)).single.id,
        id,
      );

      ctl().start();
      await ctl().open(id);
      expect(st().messages.first.text, 'build one');
      expect(st().openProposal!.summary, 'kept');
      expect(st().modelRef, 'p1/m1');

      // Deleting the session leaves agents it changed.
      await ctl().apply(
        st().openProposal!,
        ctl().sectionsOf(st().openProposal!).toSet(),
      );
      await sessions.deleteSession(id);
      expect((await c.read(agentRepoProvider).all()).single.name, 'Kept');
    });

    test(
      'REG95 Workshop phase and refusal messages survive save reopen and replay',
      () async {
        const item = <String, dynamic>{
          'type': 'message',
          'id': 'msg_w',
          'role': 'assistant',
          'status': 'completed',
          'phase': 'final_answer',
          'content': [
            {'type': 'refusal', 'refusal': 'Cannot help.'},
          ],
        };
        c.listen(workshopControllerProvider, (_, _) {});
        ctl().start();
        llm.script = (_) => [
          const TextDelta('Cannot help.'),
          const OpenAiOutputDone([item]),
          const StreamDone(FinishReason.stop),
        ];
        await ctl().send('first');
        final id = st().sessionId!;
        ctl().start();
        await ctl().open(id);
        expect(st().messages.last.openAiMessages, [item]);
        llm.script = (_) => [const TextDelta('next')];
        await ctl().send('second');
        final req = llm.requests.lastWhere((r) => r.reasoningEnabled);
        final assistant = req.messages.firstWhere(
          (m) => m.role == Role.assistant,
        );
        expect(
          assistant.parts.whereType<TextPart>().single.responsesItem,
          item,
        );
      },
    );

    test(
      'REG126 Workshop replays the visible tail after a cut-off tool round',
      () async {
        const preamble = <String, dynamic>{
          'type': 'message',
          'role': 'assistant',
          'status': 'completed',
          'phase': 'commentary',
          'content': [
            {'type': 'output_text', 'text': 'Let me check.'},
          ],
        };
        c.listen(workshopControllerProvider, (_, _) {});
        ctl().start();
        llm.script = (_) => [
          const TextDelta('Let me check.'),
          const OpenAiOutputDone([preamble]),
          const TextDelta(' The answer is 42 because'),
          const StreamDone(FinishReason.error),
        ];
        await ctl().send('first');
        final id = st().sessionId!;
        ctl().start();
        await ctl().open(id);
        llm.script = (_) => [const TextDelta('next')];
        await ctl().send('second');
        final req = llm.requests.lastWhere((r) => r.reasoningEnabled);
        final assistant = req.messages.singleWhere(
          (m) => m.role == Role.assistant,
        );
        expect(
          assistant.parts.whereType<TextPart>().map((p) => p.text).join(),
          'Let me check. The answer is 42 because',
        );
        expect(
          assistant.parts.whereType<TextPart>().first.responsesItem,
          preamble,
        );
      },
    );

    test('options reach the turn only where the model accepts them', () async {
      c.listen(workshopControllerProvider, (_, _) {});
      ctl().start();
      ctl().setTemperature(0.4);
      ctl().setWebEnabled(true);
      llm.script = (_) => [const TextDelta('ok')];
      await ctl().send('hi');
      final req = llm.requests.last;
      // m1 has the defaults: tools, temperature accepted, no reasoning effort.
      expect(req.temperature, 0.4);
      expect(req.reasoning, isNull);
      expect(req.webSearch, isTrue);
      expect(req.webFetch, isTrue);

      // A model that retired temperature never receives it (the
      // "temperature is deprecated" error).
      await c
          .read(providerRepoProvider)
          .upsertModel(
            const ent.Model(
              id: 'm3',
              providerId: 'p1',
              apiName: 'm3',
              displayName: 'No temperature',
              caps: ent.ModelCapabilities(
                tools: true,
                acceptsTemperature: false,
              ),
            ),
          );
      c.invalidate(providersControllerProvider);
      await c.read(providersControllerProvider.future);
      ctl().setModel('p1/m3');
      await ctl().send('again');
      expect(llm.requests.last.temperature, isNull);
      expect(st().options.temperature, 0.4, reason: 'still the user setting');
      ctl().setWebEnabled(false);
      await ctl().send('Web off');
      expect(
        (llm.requests.last.webSearch, llm.requests.last.webFetch),
        (false, false),
      );
      await pumpEventQueue();
      final settings = c.read(settingsRepoProvider);
      expect(await settings.getBool('workshop.webEnabled'), isFalse);
      expect(await settings.getBool('workshop.webSearch'), isNull);
      expect(await settings.getBool('workshop.webFetch'), isNull);
    });

    test('attachments go to the helper as parts and are kept', () async {
      final previous = PathProviderPlatform.instance;
      final root = await Directory.systemTemp.createTemp(
        'workshop-attachment-',
      );
      PathProviderPlatform.instance = _WorkshopPaths(root.path);
      addTearDown(() async {
        PathProviderPlatform.instance = previous;
        await root.delete(recursive: true);
      });
      final fileId = await c
          .read(attachmentStoreProvider)
          .save(bytes: Uint8List.fromList([65]), mime: 'text/plain');
      c.listen(workshopControllerProvider, (_, _) {});
      ctl().start();
      llm.script = (_) => [const TextDelta('ok')];
      await ctl().send(
        'see the file',
        docFiles: [DocAttachment(fileId, 'text/plain', 'notes.txt')],
      );
      final user = llm.requests.last.messages.lastWhere(
        (m) => m.role == Role.user,
      );
      expect(user.parts.whereType<FilePart>().single.name, 'notes.txt');
      final id = st().sessionId!;
      ctl().start();
      await ctl().open(id);
      expect(st().messages.first.docFiles.single.name, 'notes.txt');
    });

    test(
      'a session is named after its first exchange, not its prompt',
      () async {
        c.listen(workshopControllerProvider, (_, _) {});
        ctl().start();
        llm.script = (_) => [const TextDelta('Sure, let us build it.')];
        await ctl().send(
          'please make me an agent that helps with ielts speaking',
        );
        await pumpEventQueue();
        final row = await c
            .read(sessionRepoProvider)
            .sessionById(st().sessionId!);
        expect(row!.title, 'IELTS speaking coach');
        expect(llm.requests.last.modelRef, 'p1/m1');
        final titling = llm.requests.last;
        expect(
          titling.messages.first.text,
          contains('name what is being built'),
        );

        // Only once: a second exchange does not rename it.
        await ctl().send('make it warmer');
        await pumpEventQueue();
        expect(
          llm.requests.where((r) => r.messages.last.text == 'Title:'),
          hasLength(1),
        );
      },
    );

    test('Workshop titles use the dedicated Title model', () async {
      await c
          .read(providerRepoProvider)
          .upsertProvider(
            const ent.Provider(
              id: 'p1',
              name: 'Provider',
              kind: ProviderKind.openAiCompatible,
              baseUrl: 'https://example.com',
              keyRef: 'key',
            ),
          );
      await c
          .read(providerRepoProvider)
          .upsertModel(
            const ent.Model(
              id: 'title',
              providerId: 'p1',
              apiName: 'title',
              displayName: 'Title',
            ),
          );
      await c.read(titleModelRefProvider.notifier).set('p1/title');
      c.listen(workshopControllerProvider, (_, _) {});
      ctl().start();
      llm.script = (_) => [const TextDelta('Let us build the coach.')];
      await ctl().send('Make an IELTS coach');
      await pumpEventQueue();
      expect(llm.requests.first.modelRef, 'p1/m1');
      expect(llm.requests.last.modelRef, 'p1/title');
    });

    Map<String, Object?> proposalOf(String name) => {
      'document': {
        'format': 'buddy.agent/2',
        'agent': {
          'identity': {'name': name},
        },
      },
      'summary': name,
    };

    test('saving proposals never moves them into a session opened '
        'meanwhile', () async {
      c.listen(workshopControllerProvider, (_, _) {});
      ctl().start();
      llm.script = (_) => [
        _call('workshop__document_propose', proposalOf('One')),
      ];
      await ctl().send('first');
      llm.script = (_) => [
        _call('workshop__document_propose', proposalOf('Two')),
      ];
      await ctl().send('second');
      final a = st().sessionId!;
      final proposals = [
        for (final m in st().messages)
          if (m.proposals.isNotEmpty) m.id,
      ];
      ctl().start();
      llm.script = (_) => [const TextDelta('ok')];
      await ctl().send('in B');
      final b = st().sessionId!;
      await pumpEventQueue();

      // Hold the first of the saves, open B, then let the rest run.
      await ctl().open(a);
      gatedSessions.armed = true;
      ctl().discard(st().openProposal!);
      await pumpEventQueue();
      expect(gatedSessions.held, 1);
      await ctl().open(b);
      gatedSessions.gate.complete();
      await pumpEventQueue(times: 50);

      final sessions = c.read(sessionRepoProvider);
      final inA = [for (final m in await sessions.messagesFor(a)) m.id];
      expect(inA, containsAll(proposals));
      final inB = [for (final m in await sessions.messagesFor(b)) m.id];
      expect(inB.toSet().intersection(proposals.toSet()), isEmpty);
    });

    test(
      'a stopped reply tool cannot propose into the next active reply',
      () async {
        c.listen(workshopControllerProvider, (_, _) {});
        ctl().start();
        llm.hold = Completer<void>();
        final first = ctl().send('first');
        await pumpEventQueue();
        final oldTool = llm.requests.first.extraTools.singleWhere(
          (t) => t.name.endsWith('__document_propose'),
        );
        ctl().stop();
        final second = ctl().send('second');
        await pumpEventQueue();
        expect(st().sending, isTrue);
        final result = await oldTool.run({
          'document': proposalOf('Late coach'),
        }, const ToolContext());
        expect(result.ok, isFalse);
        expect(st().openProposal, isNull);
        llm.hold!.complete();
        await Future.wait([first, second]);
        expect(st().openProposal, isNull);
      },
    );

    test(
      'Stop cancels transport and discards late reply and proposal',
      () async {
        c.listen(workshopControllerProvider, (_, _) {});
        ctl().start();
        llm.hold = Completer<void>();
        llm.script = (_) => [
          const TextDelta('late reply'),
          _call('workshop__document_propose', proposalOf('Late coach')),
        ];
        final sending = ctl().send('make');
        await pumpEventQueue();
        expect(llm.tokens.single?.isCancelled, isFalse);
        ctl().stop();
        expect(llm.tokens.single?.isCancelled, isTrue);
        expect(st().sending, isFalse);
        llm.hold!.complete();
        await sending;
        expect(st().messages.last.text, isEmpty);
        expect(st().openProposal, isNull);
        final stored = await c
            .read(sessionRepoProvider)
            .messagesFor(st().sessionId!);
        expect(stored.last.message.text, isEmpty);
      },
    );

    test(
      'unexpected helper exceptions become localized inline failures',
      () async {
        c.listen(workshopControllerProvider, (_, _) {});
        ctl().start();
        llm.script = (_) => throw StateError('private transport diagnostic');
        await ctl().send('make');
        expect(st().sending, isFalse);
        expect(st().messages.last.error, isNotEmpty);
        expect(st().messages.last.error, isNot(contains('private transport')));
      },
    );

    test(
      'leaving a session leaves its title running, and it names that session',
      () async {
        c.listen(workshopControllerProvider, (_, _) {});
        ctl().start();
        llm.titleHold = Completer<void>();
        await ctl().send('make');
        final session = st().sessionId!;
        await pumpEventQueue();
        expect(llm.requests.last.messages.last.text, 'Title:');
        final titleToken = llm.tokens.last!;
        ctl().start();
        expect(titleToken.isCancelled, isFalse);
        llm.titleHold!.complete();
        await pumpEventQueue();
        expect(
          (await c.read(sessionRepoProvider).sessionById(session))!.title,
          'IELTS speaking coach',
        );
        expect(st().sessionId, isNull);
      },
    );

    test('Stop while a message is being saved sends nothing', () async {
      c.listen(workshopControllerProvider, (_, _) {});
      ctl().start();
      llm.script = (_) => [const TextDelta('ok')];
      final sending = ctl().send('hello');
      ctl().stop();
      await sending;
      await pumpEventQueue();
      expect(llm.requests, isEmpty);
      expect(st().sending, isFalse);
      expect(st().messages.where((m) => m.role == Role.assistant), isEmpty);
    });

    test('a stopped send never ends the send that followed it', () async {
      c.listen(workshopControllerProvider, (_, _) {});
      ctl().start();
      llm.script = (_) => [const TextDelta('ok')];
      // The first send's user message is saved in a session whose write
      // is held; Stop it, then send again before the write finishes.
      gatedSessions.armed = true;
      final first = ctl().send('first');
      await pumpEventQueue();
      expect(gatedSessions.held, 1);
      ctl().stop();
      llm.hold = Completer<void>();
      final second = ctl().send('second');
      await pumpEventQueue();
      expect(st().sending, isTrue);
      gatedSessions.gate.complete();
      await first;
      await pumpEventQueue();
      expect(st().sending, isTrue, reason: 'the second reply is streaming');
      llm.hold!.complete();
      await second;
      expect(st().sending, isFalse);
      expect(llm.requests, hasLength(greaterThanOrEqualTo(1)));
    });

    test(
      'an Apply that ends after reopening its session shows there',
      () async {
        c.listen(workshopControllerProvider, (_, _) {});
        ctl().start();
        llm.script = (_) => [
          _call('workshop__document_propose', proposalOf('Coach')),
        ];
        await ctl().send('make');
        final a = st().sessionId!;
        final p = st().openProposal!;
        final applying = ctl().apply(p, ctl().sectionsOf(p).toSet());
        await ctl().open(a);
        expect(await applying, isTrue);
        await pumpEventQueue();
        expect(st().sessionId, a);
        expect(st().target?.type, 'agent');
        expect(st().openProposal, isNull);
      },
    );

    test('an Apply that finishes after leaving the session changes only '
        'that session', () async {
      c.listen(workshopControllerProvider, (_, _) {});
      ctl().start();
      llm.script = (_) => [
        _call('workshop__document_propose', proposalOf('Coach')),
      ];
      await ctl().send('make');
      final a = st().sessionId!;
      final p = st().openProposal!;
      final applying = ctl().apply(p, ctl().sectionsOf(p).toSet());
      ctl().start();
      expect(await applying, isTrue);
      await pumpEventQueue();

      expect(st().target, isNull);
      expect((await c.read(agentRepoProvider).all()).single.name, 'Coach');
      final row = await c.read(sessionRepoProvider).sessionById(a);
      expect(WorkshopTarget.decode(row!.target)?.type, 'agent');
      await ctl().open(a);
      final states = [
        for (final m in st().messages) ...m.proposals.map((x) => x.state),
      ];
      expect(states, contains(ProposalState.applied));
    });

    test('an Apply still records its outcome when the Workshop closes '
        'before it finishes', () async {
      final sub = c.listen(workshopControllerProvider, (_, _) {});
      ctl().start();
      llm.script = (_) => [
        _call('workshop__document_propose', proposalOf('Coach')),
      ];
      await ctl().send('make');
      final a = st().sessionId!;
      final p = st().openProposal!;
      // Hold the save so the screen can close while it runs.
      final gate = Completer<void>();
      final agents = c.read(agentRepoProvider) as _GatedAgentRepo;
      agents.gate = gate;
      final applying = ctl().apply(p, ctl().sectionsOf(p).toSet());
      await pumpEventQueue();
      // The screen closes: the auto-disposed controller goes away.
      sub.close();
      await pumpEventQueue();
      gate.complete();
      expect(await applying, isTrue);
      await pumpEventQueue();

      final row = await c.read(sessionRepoProvider).sessionById(a);
      expect(WorkshopTarget.decode(row!.target)?.type, 'agent');
      c.listen(workshopControllerProvider, (_, _) {});
      await ctl().open(a);
      final states = [
        for (final m in st().messages) ...m.proposals.map((x) => x.state),
      ];
      expect(states, contains(ProposalState.applied));
      expect(st().openProposal, isNull, reason: 'it cannot be applied twice');
    });

    test(
      'an Apply that lands while its session is reopening shows there',
      () async {
        c.listen(workshopControllerProvider, (_, _) {});
        ctl().start();
        llm.script = (_) => [
          _call('workshop__document_propose', proposalOf('Coach')),
        ];
        await ctl().send('make');
        final a = st().sessionId!;
        final p = st().openProposal!;
        final applying = ctl().apply(p, ctl().sectionsOf(p).toSet());
        ctl().start(); // leave A
        // Reopen A at once: its reads may run before Apply's writes land.
        final reopening = ctl().open(a);
        expect(await applying, isTrue);
        await reopening;
        await pumpEventQueue();
        expect(st().sessionId, a);
        expect(st().target?.type, 'agent');
        expect(st().openProposal, isNull);
      },
    );

    test('a session reopened while a closed screen\'s Apply is saving shows '
        'it applied, and it is applied once', () async {
      final sub = c.listen(workshopControllerProvider, (_, _) {});
      ctl().start();
      llm.script = (_) => [
        _call('workshop__document_propose', proposalOf('Coach')),
      ];
      await ctl().send('make');
      final a = st().sessionId!;
      final p = st().openProposal!;
      final agents = c.read(agentRepoProvider) as _GatedAgentRepo;
      final gate = agents.gate = Completer<void>();
      final applying = ctl().apply(p, ctl().sectionsOf(p).toSet());
      await pumpEventQueue();
      // The screen closes and is opened again: a new controller, whose reads
      // would come before the first one's save lands.
      sub.close();
      await pumpEventQueue();
      c.listen(workshopControllerProvider, (_, _) {});
      final reopening = ctl().open(a);
      await pumpEventQueue();
      gate.complete();
      expect(await applying, isTrue);
      await reopening;

      expect(st().sessionId, a);
      expect(st().openProposal, isNull, reason: 'it cannot be applied twice');
      expect(
        c.read(agentLibraryProvider).agents.where((x) => x.name == 'Coach'),
        hasLength(1),
      );
    });

    test('leaving the session while an Apply refreshes the library still '
        'records it there', () async {
      c.listen(workshopControllerProvider, (_, _) {});
      ctl().start();
      llm.script = (_) => [
        _call('workshop__document_propose', proposalOf('Coach')),
      ];
      await ctl().send('make');
      final a = st().sessionId!;
      final p = st().openProposal!;
      final agents = c.read(agentRepoProvider) as _GatedAgentRepo;
      agents.holdReadsAfterSave = true;
      final applying = ctl().apply(p, ctl().sectionsOf(p).toSet());
      await agents.readHeld.future; // saved; the library is being re-read
      ctl().start(); // New session
      agents.releaseReads.complete();
      expect(await applying, isTrue);

      await ctl().open(a);
      expect(st().target?.type, 'agent');
      expect(st().openProposal, isNull, reason: 'it cannot be applied twice');
    });

    test('an attached chat is sent to the helper, once', () async {
      c.listen(workshopControllerProvider, (_, _) {});
      ctl().start(attachedChat: 'User: hi\n\nAgent: hello', attachedLabel: 'x');
      llm.script = (_) => [const TextDelta('ok')];
      await ctl().send('fix it');
      expect(llm.requests.last.messages.last.text, contains('Agent: hello'));
      expect(st().attachedChat, isNull);
    });
  });
}

/// The real agent repo, except that a set [gate] holds the next transaction
/// until it completes, and [holdReadsAfterSave] holds the agent reads that
/// follow the next transaction (signalling [readHeld]) until [releaseReads]
/// completes.
class _GatedAgentRepo extends AgentRepo {
  _GatedAgentRepo(super.db);
  Completer<void>? gate;
  bool holdReadsAfterSave = false;
  bool _holdingReads = false;
  final readHeld = Completer<void>();
  final releaseReads = Completer<void>();

  @override
  Future<T> transaction<T>(Future<T> Function() action) async {
    final g = gate;
    if (g != null) {
      gate = null;
      await g.future;
    }
    final result = await super.transaction(action);
    if (holdReadsAfterSave) {
      holdReadsAfterSave = false;
      _holdingReads = true;
    }
    return result;
  }

  @override
  Future<List<Agent>> all() async {
    if (_holdingReads) {
      if (!readHeld.isCompleted) readHeld.complete();
      await releaseReads.future;
    }
    return super.all();
  }
}

/// The real session repo, except that once [armed] it holds the next message
/// write until [gate] completes, so a test can act while it is in flight.
class _GatedSessionRepo extends SessionRepo {
  _GatedSessionRepo(super.db);
  final gate = Completer<void>();
  bool armed = false;
  int held = 0;

  @override
  Future<void> insertMessage(StoredMessage m) async {
    if (armed && held == 0) {
      held++;
      await gate.future;
    }
    return super.insertMessage(m);
  }
}

/// One scripted tool call: the fake model runs it through the real tool.
LlmStreamEvent _call(String name, Map<String, Object?> args) =>
    _Call(name, args);

class _Call extends ToolCallStart {
  _Call(String name, this.args) : super('c1', name);
  final Map<String, Object?> args;
}

/// Runs the real tool loop's contract: the scripted model calls a tool once,
/// the tool runs, then the model answers.
class _ScriptedLlm implements LlmService {
  List<LlmStreamEvent> Function(ChatTurnRequest req) script = (_) => const [];
  final requests = <ChatTurnRequest>[];
  final tokens = <LlmCancelToken?>[];
  Completer<void>? titleHold;

  /// When set, a reply waits for it before answering: a reply in progress.
  Completer<void>? hold;

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    requests.add(req);
    tokens.add(cancel);
    if (hold != null && req.messages.last.text != 'Title:') await hold!.future;
    // The titling call: answer with a title, nothing else.
    if (req.messages.last.text == 'Title:') {
      if (titleHold != null) await titleHold!.future;
      yield const TextDelta('IELTS speaking coach');
      yield const StreamDone(FinishReason.stop);
      return;
    }
    final tools = {for (final t in req.extraTools) t.name: t};
    for (final ev in script(req)) {
      if (ev is _Call) {
        // Round-tripped through JSON, as a real model's arguments are.
        final args = jsonDecode(jsonEncode(ev.args)) as Map<String, dynamic>;
        if (ev.name.endsWith('__document_propose')) {
          final document = args['document'] as Map<String, dynamic>;
          final skill = document['format'] == 'buddy.skill/2';
          final target = skill
              ? document['id']
              : (document['agent'] as Map)['id'];
          if (target is String) {
            final read =
                await tools[skill
                        ? 'workshop__skill_get'
                        : 'workshop__agent_get']!
                    .run({'id': target}, const ToolContext());
            final result = jsonDecode(read.text) as Map;
            args['baseVersion'] = result['version'];
          }
        }
        final tool = tools[ev.name]!;
        final out = await tool.run(args, const ToolContext());
        yield ToolRan(
          ev.name,
          query: out.summary,
          ok: out.ok,
          engineId: '',
          detail: out.text,
          input: args,
        );
      } else {
        yield ev;
        if (ev is StreamDone) return;
      }
    }
    yield const TextDelta('Done.');
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
