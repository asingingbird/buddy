import 'dart:async';
import 'dart:convert';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/services/mcp/buddy_agents_server.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class DecisionLlm implements LlmService {
  final requests = <ChatTurnRequest>[];
  Map<String, Object?>? proposal;
  String? baseVersion;
  bool readBeforePropose = false;
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    requests.add(req);
    if (req.messages.last.text == 'Title:') {
      yield const TextDelta('NONE');
      return;
    }
    if (proposal != null && req.extraTools.isNotEmpty) {
      if (readBeforePropose) {
        final isSkill =
            AgentSchema.formatOf(proposal!) == AgentSchema.skillFormat;
        final read = req.extraTools.singleWhere(
          (t) => t.name.endsWith(isSkill ? '__skill_get' : '__agent_get'),
        );
        final result = await read.run({
          'id': isSkill ? proposal!['id'] : (proposal!['agent']! as Map)['id'],
        }, const ToolContext());
        baseVersion = (jsonDecode(result.text) as Map)['version'] as String;
      }
      final tool = req.extraTools.singleWhere(
        (t) => t.name.endsWith('__document_propose'),
      );
      final result = await tool.run({
        'document': proposal,
        'summary': 'Update',
        if (baseVersion != null) 'baseVersion': baseVersion,
      }, const ToolContext());
      yield ToolRan(
        tool.name,
        query: '',
        ok: result.ok,
        engineId: '',
        detail: result.text,
      );
    }
    yield const ReasoningDelta('reasoning');
    yield const TextDelta('answer');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late AppDatabase db;
  late ProviderContainer c;
  late DecisionLlm llm;
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    llm = DecisionLlm();
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
      ],
    );
    await c
        .read(providerRepoProvider)
        .upsertProvider(
          const ent.Provider(
            id: 'p',
            name: 'P',
            kind: ProviderKind.openAiCompatible,
            baseUrl: 'https://example.com',
            keyRef: 'k',
          ),
        );
    await c
        .read(providerRepoProvider)
        .upsertModel(
          const ent.Model(
            id: 'm',
            providerId: 'p',
            apiName: 'deepseek-reasoner',
            displayName: 'M',
            caps: ent.ModelCapabilities(tools: true),
          ),
        );
    await c.read(providersControllerProvider.future);
    await c.read(agentRegistryProvider.future);
    c.listen(workshopControllerProvider, (_, _) {});
  });
  tearDown(() async {
    await pumpEventQueue();
    c.dispose();
    await db.close();
  });

  test('AGT-14 new agent follows reordered agents', () async {
    final repo = c.read(agentRepoProvider);
    for (final id in ['a', 'b']) {
      await repo.upsert(Agent(id: id, name: id, surface: AgentSurface.chat));
    }
    await repo.reorder(['b', 'a']);
    await repo.upsert(
      const Agent(id: 'c', name: 'c', surface: AgentSurface.chat),
    );
    expect((await repo.all()).map((a) => a.id), ['b', 'a', 'c']);
  });

  test('AGT-06 existing proposals require the version read', () async {
    const a = Agent(id: 'a', name: 'A', surface: AgentSurface.chat);
    final server = BuddyAgentsServer(
      library: () => const AgentLibrary(agents: [a]),
      onPropose: (d) => d.id,
    );
    final result = await server.callTool('document_propose', {
      'document': AgentSchema.emitAgent(a),
      'summary': 'Update',
    });
    expect(result.isError, isTrue);
    expect(result.asText, contains('has not been read in this session'));
    await server.close();
  });

  test('AGT-06 reads expose version tags', () async {
    const a = Agent(id: 'a', name: 'A', surface: AgentSurface.chat);
    final server = BuddyAgentsServer(
      library: () => const AgentLibrary(agents: [a]),
      onPropose: (d) => d.id,
    );
    final result = await server.callTool('agent_get', {'id': 'a'});
    expect((result.structured! as Map)['version'], isNotNull);
    await server.close();
  });

  test('AGT-06 refuses stale reads without accepting a proposal', () async {
    var agent = Agent(
      id: 'a',
      name: 'A',
      surface: AgentSurface.chat,
      updatedAt: DateTime(2026),
    );
    final accepted = <ProposalDraft>[];
    final server = BuddyAgentsServer(
      library: () => AgentLibrary(agents: [agent]),
      onPropose: (draft) {
        accepted.add(draft);
        return draft.id;
      },
    );
    final read = await server.callTool('agent_get', {'id': 'a'});
    final version = (read.structured! as Map)['version'];
    agent = Agent(
      id: 'a',
      name: 'B',
      surface: AgentSurface.chat,
      updatedAt: DateTime(2027),
    );
    final result = await server.callTool('document_propose', {
      'document': AgentSchema.emitAgent(agent),
      'summary': 'edit',
      'baseVersion': version,
    });
    expect(result.isError, isTrue);
    expect(accepted, isEmpty);
    await server.close();
  });

  test(
    'AGT-06 three-way apply preserves unchanged fields and unticks conflicts',
    () async {
      final loader = c.read(agentLoaderProvider);
      final base = await loader.saveAgent(
        const Agent(
          id: 'a',
          name: 'A',
          description: 'base description',
          surface: AgentSurface.chat,
          systemPrompt: 'base instructions',
          settings: AgentSettings(temperatureSet: true, temperature: 0.4),
        ),
      );
      final proposal = ProposalPart(
        id: 'p',
        summary: 'rename',
        baseVersion: BuddyAgentsServer.versionOf(base.updatedAt),
        baseSnapshot: AgentSchema.emitAgent(base, includeModel: false),
        document: {
          'format': AgentSchema.agentFormat,
          'agent': {
            'id': 'a',
            'identity': {'name': 'AI name'},
            'settings': {'temperature': 0.8},
          },
        },
      );
      await loader.saveAgent(
        base.copyWith(
          name: 'manual name',
          description: 'manual description',
          systemPrompt: 'manual instructions',
          settings: const AgentSettings(
            temperatureSet: true,
            temperature: 0.4,
            tools: {AgentToolIds.web: true},
          ),
        ),
      );
      await c.read(agentRegistryProvider.notifier).refresh();
      final ctl = c.read(workshopControllerProvider.notifier);
      expect(ctl.sectionsOf(proposal), ['identity', 'settings']);
      expect(ctl.checkedSections(proposal), {'settings'});
      ctl.setSectionChecked(proposal, 'settings', true);
      ctl.setSectionChecked(proposal, 'identity', true);
      final merged = AgentSchema.parseAgent(
        ctl.mergedDocument(proposal, ctl.checkedSections(proposal)),
      );
      expect(merged.nameText, 'AI name');
      expect(merged.descriptionText, 'manual description');
      expect(merged.instructionsText, 'manual instructions');
      expect(merged.parsedSettings.temperature, 0.8);
      expect(merged.parsedSettings.tools[AgentToolIds.web], isTrue);
    },
  );

  for (final field in ['temperature', 'reasoningEffort']) {
    for (final explicitlyApply in [false, true]) {
      test('null $field deletion conflicts with a later manual value '
          '(apply deletion: $explicitlyApply)', () async {
        final loader = c.read(agentLoaderProvider);
        final base = await loader.saveAgent(
          Agent(
            id: 'null-default',
            name: 'A',
            surface: AgentSurface.chat,
            settings: AgentSettings(
              temperatureSet: field == 'temperature',
              reasoningEffortSet: field == 'reasoningEffort',
            ),
          ),
        );
        final proposal = ProposalPart(
          id: 'delete-setting',
          summary: 'Clear model default',
          baseVersion: BuddyAgentsServer.versionOf(base.updatedAt),
          baseSnapshot: AgentSchema.emitAgent(base, includeModel: false),
          document: {
            'format': AgentSchema.agentFormat,
            'agent': {
              'id': base.id,
              'identity': {'name': 'A'},
              'settings': <String, Object?>{},
            },
          },
        );
        await loader.saveAgent(
          base.copyWith(
            settings: AgentSettings(
              temperatureSet: field == 'temperature',
              temperature: field == 'temperature' ? 0.8 : null,
              reasoningEffortSet: field == 'reasoningEffort',
              reasoningEffort: field == 'reasoningEffort'
                  ? ReasoningEffort.high
                  : null,
            ),
          ),
        );
        await c.read(agentRegistryProvider.notifier).refresh();
        final ctl = c.read(workshopControllerProvider.notifier);
        expect(ctl.conflictsOf(proposal), contains('settings'));
        expect(ctl.checkedSections(proposal), isNot(contains('settings')));
        if (explicitlyApply) ctl.setSectionChecked(proposal, 'settings', true);
        expect(
          await ctl.apply(proposal, ctl.checkedSections(proposal)),
          isTrue,
        );
        final saved = (await c.read(agentRepoProvider).byId(base.id))!;
        if (field == 'temperature') {
          expect(saved.settings.temperatureSet, !explicitlyApply);
          expect(saved.settings.temperature, explicitlyApply ? null : 0.8);
        } else {
          expect(saved.settings.reasoningEffortSet, !explicitlyApply);
          expect(
            saved.settings.reasoningEffort,
            explicitlyApply ? null : ReasoningEffort.high,
          );
        }
      });
    }
  }

  test(
    'AGT-06 proposal base survives session storage and state changes',
    () async {
      final sessions = c.read(sessionRepoProvider);
      await sessions.upsertSession(
        const SessionRow(id: 's', title: 's', createdAt: 1, updatedAt: 1),
      );
      const p = ProposalPart(
        id: 'p',
        document: {'format': 'buddy.skill/1', 'name': 'Next'},
        summary: 'edit',
        baseVersion: '42',
        baseSnapshot: {'format': 'buddy.skill/1', 'name': 'Base'},
        rejectedSections: ['instructions'],
      );
      await sessions.insertMessage(
        StoredMessage(
          id: 'm',
          sessionId: 's',
          createdAt: 1,
          message: Message(
            role: Role.assistant,
            parts: [p.withState(ProposalState.applied)],
          ),
        ),
      );
      final stored = (await sessions.messagesFor(
        's',
      )).single.message.parts.whereType<ProposalPart>().single;
      expect(stored.baseVersion, '42');
      expect(stored.baseSnapshot, p.baseSnapshot);
      expect(stored.state, ProposalState.applied);
      expect(stored.rejectedSections, ['instructions']);
    },
  );

  test('AGT-06 checkbox selections survive pane rebuild reads', () async {
    final ctl = c.read(workshopControllerProvider.notifier);
    const p = ProposalPart(
      id: 'p',
      summary: 'new',
      document: {'format': 'buddy.skill/2', 'name': 'S', 'instructions': 'I'},
    );
    ctl.checkedSections(p);
    ctl.setSectionChecked(p, 'instructions', false);
    expect(ctl.checkedSections(p), isNot(contains('instructions')));
  });

  test(
    'AGT-06 editor Save marks proposal applied and prevents duplicate Apply',
    () async {
      final ctl = c.read(workshopControllerProvider.notifier);
      ctl.start();
      llm.proposal = {
        'format': 'buddy.agent/2',
        'agent': {
          'identity': {'name': 'New agent'},
          'instructions': 'I',
        },
      };
      await ctl.send('new');
      final proposal = c.read(workshopControllerProvider).openProposal!;
      final saved = await c
          .read(agentLoaderProvider)
          .saveAgent(
            ctl.editorDraft(proposal, ctl.sectionsOf(proposal).toSet())
                as Agent,
          );
      await c.read(agentRegistryProvider.notifier).refresh();
      await ctl.editorSaved(proposal, saved);
      final sessionId = c.read(workshopControllerProvider).sessionId!;
      await ctl.open(sessionId);
      expect(c.read(workshopControllerProvider).openProposal, isNull);
      expect(
        c.read(workshopControllerProvider).messages.last.proposals.single.state,
        ProposalState.applied,
      );
      expect(await c.read(agentRepoProvider).all(), hasLength(1));
    },
  );

  test('AGT-14 Workshop reload keeps checker problem counts', () async {
    final ctl = c.read(workshopControllerProvider.notifier);
    ctl.start();
    llm.proposal = {
      'format': 'buddy.agent/2',
      'agent': {
        'identity': {'name': ''},
      },
    };
    await ctl.send('invalid');
    final sessionId = c.read(workshopControllerProvider).sessionId!;
    expect(
      c.read(workshopControllerProvider).messages.last.tools.single.problems,
      1,
    );
    await ctl.open(sessionId);
    expect(
      c.read(workshopControllerProvider).messages.last.tools.single.problems,
      1,
    );
  });

  test('AGT-09 share records portable API name and provider kind', () {
    const model = ent.Model(
      id: '1730000',
      providerId: 'private-provider',
      apiName: 'deepseek-reasoner',
      displayName: 'D',
    );
    const agent = Agent(
      id: 'a',
      name: 'A',
      surface: AgentSurface.chat,
      modelRef: 'private-provider/1730000',
    );
    final doc = AgentSchema.emitAgent(
      agent,
      includeId: false,
      models: {'private-provider/1730000': model},
      providerKinds: {'private-provider': ProviderKind.openAiCompatible},
    );
    final parsed = AgentSchema.parseAgent(doc);
    expect(parsed.modelName, 'deepseek-reasoner');
    expect(parsed.modelKind, ProviderKind.openAiCompatible.name);
    expect(AgentSchema.encode(doc), isNot(contains('private-provider')));
  });

  test('AGT-12 refuses revisions with missing unsnapshotted skills', () async {
    final repo = c.read(agentRepoProvider);
    const a = Agent(
      id: 'a',
      name: 'A',
      surface: AgentSurface.chat,
      skillIds: ['gone'],
    );
    await repo.upsert(a.copyWith(skillIds: []));
    final revision = AgentRevision(
      id: 'r',
      targetType: 'agent',
      targetId: 'a',
      snapshot: AgentSchema.encode(AgentSchema.emitAgent(a)),
      source: 'manual',
      createdAt: DateTime(2026),
    );
    await expectLater(
      c.read(agentLoaderProvider).restoreRevision(revision),
      throwsA(
        isA<AgentLoadException>().having(
          (e) => e.issues.single.message,
          'missing saved copy explanation',
          'No saved copy is available to restore this deleted skill.',
        ),
      ),
    );
  });

  test('REG-34 deleted standalone skill purges its own history', () async {
    final loader = c.read(agentLoaderProvider);
    final skill = await loader.saveSkill(
      const Skill(id: 's', name: 'S', instructions: 'original'),
    );
    await loader.saveSkill(skill.copyWith(instructions: 'edited'));
    await loader.deleteSkill('s');
    final revisions = await c
        .read(agentRepoProvider)
        .revisionsFor('skill', 's');
    expect(revisions, isEmpty);
    expect(await c.read(agentRepoProvider).skillById('s'), isNull);
  });

  test(
    'LLM-10 Workshop preserves reasoning across reopen and later request',
    () async {
      final ctl = c.read(workshopControllerProvider.notifier);
      ctl.start();
      await ctl.send('first');
      final id = c.read(workshopControllerProvider).sessionId!;
      await ctl.open(id);
      await ctl.send('second');
      final req = llm.requests.lastWhere((r) => r.extraTools.isNotEmpty);
      expect(
        req.messages
            .where((m) => m.role == Role.assistant)
            .single
            .parts
            .whereType<ThinkingPart>()
            .single
            .thinking,
        'reasoning',
      );
    },
  );

  test('AGT-15 follow-up retains unapplied proposal document', () async {
    final ctl = c.read(workshopControllerProvider.notifier);
    ctl.start();
    llm.proposal = {
      'format': AgentSchema.agentFormat,
      'agent': {
        'identity': {'name': 'Warm coach'},
        'instructions': 'UNAPPLIED_CONTENT',
      },
    };
    await ctl.send('first');
    llm.proposal = null;
    await ctl.send('second');
    final req = llm.requests.lastWhere((r) => r.extraTools.isNotEmpty);
    final system = req.messages.first.text;
    final start = system.lastIndexOf('\n{') + 1;
    expect(start, greaterThan(0));
    final document = AgentSchema.decode(system.substring(start).trim());
    expect(
      AgentSchema.parseAgent(document).instructionsText,
      'UNAPPLIED_CONTENT',
    );
  });

  test(
    'AGT-15 rejected choices guide follow-up without locking new proposals',
    () async {
      final ctl = c.read(workshopControllerProvider.notifier);
      ctl.start();
      llm.proposal = {
        'format': AgentSchema.agentFormat,
        'agent': {
          'identity': {'name': 'Coach'},
          'instructions': 'Warm rules',
          'settings': {'temperature': 0.2},
        },
      };
      await ctl.send('create');
      final first = c.read(workshopControllerProvider).openProposal!;
      ctl.setSectionChecked(first, ProposalSection.instructions, false);
      await pumpEventQueue();
      final session = c.read(workshopControllerProvider).sessionId!;
      final stored = (await c.read(sessionRepoProvider).messagesFor(session))
          .expand((m) => m.message.parts)
          .whereType<ProposalPart>()
          .single;
      expect(stored.rejectedSections, ['instructions']);
      await ctl.open(session);
      expect(
        ctl.checkedSections(c.read(workshopControllerProvider).openProposal!),
        isNot(contains('instructions')),
      );
      await ctl.send('try a new proposal');
      final system = llm.requests
          .lastWhere((r) => r.extraTools.isNotEmpty)
          .messages
          .first
          .text;
      expect(system, contains('"rejectedSections":["instructions"]'));
      expect(system, contains('not locks'));
      final fresh = c.read(workshopControllerProvider).openProposal!;
      expect(fresh.id, isNot(first.id));
      expect(ctl.checkedSections(fresh), contains('instructions'));
      ctl.setSectionChecked(fresh, 'instructions', false);
      ctl.setSectionChecked(fresh, 'instructions', true);
      expect(
        c.read(workshopControllerProvider).openProposal!.rejectedSections,
        isEmpty,
      );
      ctl.discard(fresh);
      llm.proposal = null;
      await ctl.send('different direction');
      final discardedSystem = llm.requests
          .lastWhere((r) => r.extraTools.isNotEmpty)
          .messages
          .first
          .text;
      expect(
        discardedSystem,
        contains('"rejectedSections":["identity","instructions","settings"]'),
      );
    },
  );

  for (final isSkill in [false, true]) {
    test(
      'UNC-39 ${isSkill ? 'skill' : 'agent'} fresh read flags manual reverts',
      () async {
        final loader = c.read(agentLoaderProvider);
        final saved = isSkill
            ? await loader.saveSkill(
                const Skill(id: 's', name: 'A', instructions: 'Old rules'),
              )
            : await loader.saveAgent(
                const Agent(
                  id: 'a',
                  name: 'A',
                  surface: AgentSurface.chat,
                  systemPrompt: 'Old rules',
                  description: 'Saved description',
                ),
              );
        await c.read(agentRegistryProvider.notifier).refresh();
        final ctl = c.read(workshopControllerProvider.notifier);
        ctl.start(
          draftAgent: saved is Agent ? saved : null,
          draftSkill: saved is Skill ? saved : null,
        );
        llm.baseVersion = BuddyAgentsServer.versionOf(
          saved is Skill ? saved.updatedAt : (saved as Agent).updatedAt,
        );
        llm.proposal = isSkill
            ? {
                'format': AgentSchema.skillFormat,
                'id': 's',
                'name': 'A',
                'instructions': 'New rules',
              }
            : {
                'format': AgentSchema.agentFormat,
                'agent': {
                  'id': 'a',
                  'identity': {'name': 'A'},
                  'instructions': 'New rules',
                },
              };
        await ctl.send('change instructions');
        expect(c.read(workshopControllerProvider).openProposal, isNotNull);
        if (saved is Skill) {
          await loader.saveSkill(saved.copyWith(name: 'B'));
        } else {
          await loader.saveAgent((saved as Agent).copyWith(name: 'B'));
        }
        await c.read(agentRegistryProvider.notifier).refresh();
        // First keep the instructions-only proposal in context: no old identity
        // or description should be filled in from its stale base snapshot.
        llm.proposal = null;
        await ctl.send('continue');
        final system = llm.requests
            .lastWhere((r) => r.extraTools.isNotEmpty)
            .messages
            .first
            .text;
        final document = AgentSchema.decode(
          system.substring(system.lastIndexOf('\n{') + 1).trim(),
        );
        expect(
          isSkill
              ? document.containsKey('name')
              : (document['agent']! as Map).containsKey('identity'),
          isFalse,
        );
        expect(system, isNot(contains('Saved description')));
        // Fixture helper explicitly re-reads, then proposes a revert. The new
        // version is fresh; protection must come from the earlier proposal.
        llm.readBeforePropose = true;
        llm.proposal = isSkill
            ? {
                'format': AgentSchema.skillFormat,
                'id': 's',
                'name': 'A',
                'instructions': 'Latest rules',
              }
            : {
                'format': AgentSchema.agentFormat,
                'agent': {
                  'id': 'a',
                  'identity': {'name': 'A'},
                  'instructions': 'Latest rules',
                },
              };
        await ctl.send('follow up');
        final proposal = c.read(workshopControllerProvider).openProposal!;
        expect(ctl.manualChangesOf(proposal)['identity'], {
          isSkill ? 'name' : 'agent.identity.name',
        });
        expect(ctl.checkedSections(proposal), {'instructions'});
        expect(ctl.conflictsOf(proposal), {'identity'});
        await pumpEventQueue();
        await ctl.open(c.read(workshopControllerProvider).sessionId!);
        final reopened = c.read(workshopControllerProvider).openProposal!;
        expect(ctl.checkedSections(reopened), {'instructions'});
        ctl.setSectionChecked(reopened, 'identity', true);
        final chosen = ctl.mergedDocument(
          reopened,
          ctl.checkedSections(reopened),
        );
        expect(
          isSkill
              ? AgentSchema.parseSkill(chosen).name
              : AgentSchema.parseAgent(chosen).nameText,
          'A',
        );
        expect(await ctl.apply(reopened, {'instructions'}), isTrue);
        final library = c.read(agentLibraryProvider);
        expect(
          isSkill ? library.skill('s')!.name : library.agent('a')!.name,
          'B',
        );
        expect(
          isSkill
              ? library.skill('s')!.instructions
              : library.agent('a')!.instruction,
          'Latest rules',
        );
      },
    );
  }

  for (final isSkill in [false, true]) {
    test(
      'REG-33 ${isSkill ? 'skill' : 'agent'} follow-up works on a fresh route',
      () async {
        final loader = c.read(agentLoaderProvider);
        final saved = isSkill
            ? await loader.saveSkill(const Skill(id: 's', name: 'Skill'))
            : await loader.saveAgent(
                const Agent(id: 'a', name: 'Agent', surface: AgentSurface.chat),
              );
        await c.read(agentRegistryProvider.notifier).refresh();
        llm.baseVersion = BuddyAgentsServer.versionOf(
          saved is Skill ? saved.updatedAt : (saved as Agent).updatedAt,
        );
        llm.proposal = isSkill
            ? {'format': AgentSchema.skillFormat, 'id': 's', 'name': 'Proposed'}
            : {
                'format': AgentSchema.agentFormat,
                'agent': {
                  'id': 'a',
                  'identity': {'name': 'Proposed'},
                },
              };
        final first = c.read(workshopControllerProvider.notifier);
        first.start(
          draftAgent: saved is Agent ? saved : null,
          draftSkill: saved is Skill ? saved : null,
        );
        await first.send('first');
        final original = c.read(workshopControllerProvider);
        expect(original.openProposal, isNotNull);

        final route = ProviderContainer(
          parent: c,
          overrides: [
            workshopControllerProvider.overrideWith(WorkshopController.new),
          ],
        );
        addTearDown(route.dispose);
        route.listen(workshopControllerProvider, (_, _) {});
        final reopened = route.read(workshopControllerProvider.notifier);
        await reopened.open(original.sessionId!);
        await reopened.send('follow-up');
        expect(
          route.read(workshopControllerProvider).messages.last.tools.single.ok,
          isTrue,
        );
        expect(
          route.read(workshopControllerProvider).openProposal!.baseVersion,
          llm.baseVersion,
        );
        expect(c.read(workshopControllerProvider).messages, original.messages);

        if (saved is Skill) {
          await loader.saveSkill(saved.copyWith(description: 'manual'));
        } else {
          await loader.saveAgent(
            (saved as Agent).copyWith(description: 'manual'),
          );
        }
        await c.read(agentRegistryProvider.notifier).refresh();
        await reopened.send('stale follow-up');
        expect(
          route.read(workshopControllerProvider).messages.last.tools.single.ok,
          isFalse,
        );
      },
    );

    test(
      'AGT-18 ${isSkill ? 'skill' : 'agent'} names count graphemes',
      () async {
        final loader = c.read(agentLoaderProvider);
        // A skill's name allows 64, an agent's 60 (owner, 2026-11-15).
        final limit = isSkill ? 64 : 60;
        for (final count in [20, limit]) {
          final name = List.filled(count, '👩‍🏫').join();
          if (isSkill) {
            final saved = await loader.saveSkill(
              Skill(id: 's$count', name: name),
            );
            expect(saved.name, name);
          } else {
            final saved = await loader.saveAgent(
              Agent(id: 'a$count', name: name, surface: AgentSurface.chat),
            );
            expect(saved.name, name);
          }
        }
        final name = List.filled(limit + 1, '👩‍🏫').join();
        await expectLater(
          isSkill
              ? loader.saveSkill(Skill(id: 'too-long', name: name))
              : loader.saveAgent(
                  Agent(id: 'too-long', name: name, surface: AgentSurface.chat),
                ),
          throwsA(isA<AgentLoadException>()),
        );
      },
    );
  }

  test('AGT-18 duplicate keeps whole emoji and the localized suffix', () async {
    final original = Agent(
      id: 'a',
      name: List.filled(60, '👩‍🏫').join(),
      surface: AgentSurface.chat,
    );
    await c.read(agentsProvider.future);
    final agents = c.read(agentsProvider.notifier);
    await agents.save(original);
    await agents.duplicate(original, (name) => '$name (copy)');
    final copy = (await c.read(agentRepoProvider).all()).singleWhere(
      (a) => a.id != 'a',
    );
    expect(copy.name, '${List.filled(53, '👩‍🏫').join()} (copy)');
  });

  test('REG-32 Retry sends the raw missing-skill remedy', () async {
    await c
        .read(agentLoaderProvider)
        .saveSkill(const Skill(id: 's1', name: 'Skill'));
    await c.read(agentRegistryProvider.notifier).refresh();
    final ctl = c.read(workshopControllerProvider.notifier);
    ctl.start();
    llm.proposal = {
      'format': AgentSchema.agentFormat,
      'agent': {
        'identity': {'name': 'New'},
        'skills': [
          {'ref': 's1'},
        ],
      },
    };
    await ctl.send('create');
    final p = c.read(workshopControllerProvider).openProposal!;
    await c.read(agentLoaderProvider).deleteSkill('s1');
    await c.read(agentRegistryProvider.notifier).refresh();
    expect(await ctl.apply(p, ctl.checkedSections(p)), isFalse);
    llm.proposal = null;
    await ctl.retry();
    final request = llm.requests.lastWhere((r) => r.extraTools.isNotEmpty);
    expect(
      request.messages.last.text,
      contains('No library skill with id "s1"'),
    );
    expect(
      request.messages.last.text,
      contains('Use skills_list to find ids.'),
    );
    expect(
      request.messages.last.text,
      isNot(contains('Invalid document value')),
    );
  });

  test('REG-32 deleted target retry names the missing target', () async {
    final loader = c.read(agentLoaderProvider);
    final agent = await loader.saveAgent(
      const Agent(id: 'a', name: 'A', surface: AgentSurface.chat),
    );
    await c.read(agentRegistryProvider.notifier).refresh();
    final ctl = c.read(workshopControllerProvider.notifier);
    ctl.start(draftAgent: agent);
    llm.baseVersion = BuddyAgentsServer.versionOf(agent.updatedAt);
    llm.proposal = {
      'format': AgentSchema.agentFormat,
      'agent': {
        'id': 'a',
        'identity': {'name': 'B'},
      },
    };
    await ctl.send('rename');
    final p = c.read(workshopControllerProvider).openProposal!;
    await loader.deleteAgent('a');
    await c.read(agentRegistryProvider.notifier).refresh();
    expect(await ctl.apply(p, {'identity'}), isFalse);
    llm.proposal = null;
    await ctl.retry();
    expect(
      llm.requests.lastWhere((r) => r.extraTools.isNotEmpty).messages.last.text,
      contains(
        'The target was deleted. Propose a new item or choose an existing id.',
      ),
    );
  });
}
