import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Agent mode: a user-authored instruction the model runs under.
///
/// The behaviour that matters is what reaches the PROVIDER — a chat turn's
/// system message and an image request's prompt — plus the repair rule that a
/// deleted agent stops steering anything. Everything here asserts on the
/// request the service received, not on internal state.
void main() {
  late AppDatabase db;
  late _CapturingLlm llm;
  late _CapturingImages images;
  late ProviderContainer container;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    llm = _CapturingLlm();
    images = _CapturingImages();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
        imageServiceProvider.overrideWithValue(images),
      ],
    );
  });

  tearDown(() async {
    await pumpEventQueue();
    container.dispose();
    await db.close();
  });

  ChatController chat() => container.read(chatControllerProvider.notifier);
  ChatState chatState() => container.read(chatControllerProvider);
  DrawController draw() => container.read(drawControllerProvider.notifier);

  for (final current in <bool?>[null, false, true]) {
    test('AGT-21 Chat legacy defaults preserve new value $current', () async {
      final settings = container.read(settingsRepoProvider);
      await settings.setBool('chat.webSearch', true);
      await settings.setBool('chat.webFetch', false);
      if (current != null) await settings.setBool('chat.webEnabled', current);
      chat();
      await pumpEventQueue();
      expect(chatState().webEnabled, current ?? true);
    });
  }

  test(
    'AGT-21 legacy library enables Chat Web and remains duplicable',
    () async {
      final repo = container.read(agentRepoProvider);
      await repo.upsert(
        const Agent(id: 'legacy', name: 'Legacy', surface: AgentSurface.chat),
      );
      await db.customStatement('UPDATE agents SET settings = ? WHERE id = ?', [
        '{"tools":{"web_search":true,"web_fetch":false}}',
        'legacy',
      ]);
      await container.read(agentRegistryProvider.future);
      await container.read(agentsProvider.future);
      final providers = container.read(providerRepoProvider);
      await providers.upsertProvider(
        const ent.Provider(
          id: 'p1',
          name: 'P',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://example.com',
          keyRef: 'k',
        ),
      );
      await providers.upsertModel(
        const ent.Model(
          id: 'm1',
          providerId: 'p1',
          apiName: 'm1',
          displayName: 'M1',
          caps: ent.ModelCapabilities(tools: true),
        ),
      );
      await container.read(providersControllerProvider.future);
      chat().setModel('p1/m1');
      chat().setAgent('legacy');
      await chat().send('Research');
      expect((llm.last!.webSearch, llm.last!.webFetch), (true, true));
      chat().setWebEnabled(false);
      await chat().send('No Web');
      expect((llm.last!.webSearch, llm.last!.webFetch), (false, false));
      await container
          .read(agentsProvider.notifier)
          .duplicate((await repo.byId('legacy'))!, (name) => '$name copy');
      expect((await repo.all()).last.settings.tools, {'web': true});
      await repo.upsertSkill(
        const Skill(
          id: 'old-skill',
          name: 'Markdown Web hint',
          instructions: 'Use Web when permitted.',
        ),
      );
      final legacy = (await repo.byId('legacy'))!;
      await container
          .read(agentsProvider.notifier)
          .save(
            legacy.copyWith(
              settings: AgentSettings.empty,
              skillIds: ['old-skill'],
            ),
          );
      await container.read(agentRegistryProvider.notifier).refresh();
      chat().setAgent(null);
      chat().setAgent('legacy');
      await chat().send('Skill does not enable Web');
      expect((llm.last!.webSearch, llm.last!.webFetch), (false, false));
      await container
          .read(agentsProvider.notifier)
          .save(
            legacy.copyWith(
              settings: AgentSettings.fromJson({
                'tools': {'web_search': false, 'web_fetch': false},
              }),
              skillIds: ['old-skill'],
            ),
          );
      await container.read(agentRegistryProvider.notifier).refresh();
      chat().setAgent(null);
      chat().setAgent('legacy');
      await chat().send('Legacy agent Off beats skill');
      expect((llm.last!.webSearch, llm.last!.webFetch), (false, false));
    },
  );

  Future<Agent> saveAgent({
    String id = 'a1',
    String name = 'Tutor',
    AgentSurface surface = AgentSurface.chat,
    String systemPrompt = 'You are a patient tutor.',
    String promptPrefix = 'watercolor style',
    String? modelRef,
  }) async {
    final agent = Agent(
      id: id,
      name: name,
      surface: surface,
      systemPrompt: systemPrompt,
      promptPrefix: promptPrefix,
      modelRef: modelRef,
    );
    await container.read(agentsProvider.notifier).save(agent);
    return agent;
  }

  group('chat', () {
    test('no agent sends no system message, exactly as before', () async {
      chat().setModel('p1/m1');
      await chat().send('hello');

      expect(llm.last!.messages.any((m) => m.role == Role.system), isFalse);
    });

    test(
      'the agent instruction leads the turn as the only system message',
      () async {
        await saveAgent();
        chat().setModel('p1/m1');
        chat().setAgent('a1');
        await chat().send('hello');

        final messages = llm.last!.messages;
        final systems = messages.where((m) => m.role == Role.system).toList();
        expect(systems, hasLength(1));
        expect(
          systems.single.parts.whereType<TextPart>().single.text,
          'You are a patient tutor.',
        );
        // On-device chat templates accept exactly one system message, AT THE
        // FRONT; anywhere else and the turn is rejected before decoding.
        expect(messages.first.role, Role.system);
        expect(messages.last.role, Role.user);
      },
    );

    test('a blank agent prompt sends no empty system message', () async {
      await saveAgent(systemPrompt: '   ');
      chat().setModel('p1/m1');
      chat().setAgent('a1');
      await chat().send('hello');

      expect(llm.last!.messages.any((m) => m.role == Role.system), isFalse);
    });

    test('a pinned agent selects its model', () async {
      final repo = container.read(providerRepoProvider);
      await repo.upsertProvider(
        const ent.Provider(
          id: 'p2',
          name: 'Test',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://example.test',
          keyRef: 'k2',
        ),
      );
      await repo.upsertModel(
        const ent.Model(
          id: 'm2',
          providerId: 'p2',
          apiName: 'test',
          displayName: 'Test',
          caps: ent.ModelCapabilities(),
        ),
      );
      await container.read(providersControllerProvider.future);
      await saveAgent(modelRef: 'p2/m2');
      chat().setModel('p1/m1');
      chat().setAgent('a1');

      expect(chatState().modelRef, 'p2/m2');
    });

    test('a pinned agent picked before the model list loads still selects '
        'its model once the list arrives', () async {
      final repo = container.read(providerRepoProvider);
      await repo.upsertProvider(
        const ent.Provider(
          id: 'p2',
          name: 'Test',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://example.test',
          keyRef: 'k2',
        ),
      );
      await repo.upsertModel(
        const ent.Model(
          id: 'm2',
          providerId: 'p2',
          apiName: 'test',
          displayName: 'Test',
          caps: ent.ModelCapabilities(),
        ),
      );
      await saveAgent(modelRef: 'p2/m2');
      // Start a fresh load, and pick the agent before it finishes.
      container.invalidate(providersControllerProvider);
      expect(container.read(providersControllerProvider).isLoading, isTrue);
      chat().setModel('p1/m1');
      chat().setAgent('a1');
      expect(chatState().modelRef, 'p1/m1', reason: 'not applied unchecked');

      await container.read(providersControllerProvider.future);
      await pumpEventQueue();
      expect(chatState().modelRef, 'p2/m2');
    });

    test('an any-model agent leaves the selected model alone', () async {
      await saveAgent();
      chat().setModel('p1/m1');
      chat().setAgent('a1');

      expect(chatState().modelRef, 'p1/m1');
    });

    test('a deleted agent stops steering the turn', () async {
      await saveAgent();
      chat().setModel('p1/m1');
      chat().setAgent('a1');
      await container.read(agentsProvider.notifier).delete('a1');
      await chat().send('hello');

      expect(llm.last!.messages.any((m) => m.role == Role.system), isFalse);
    });

    test('a draw agent never steers a chat turn', () async {
      await saveAgent(surface: AgentSurface.draw);
      chat().setModel('p1/m1');
      chat().setAgent('a1');
      await chat().send('hello');

      expect(llm.last!.messages.any((m) => m.role == Role.system), isFalse);
    });

    test('the selection survives reopening the session', () async {
      await saveAgent();
      chat().setModel('p1/m1');
      chat().setAgent('a1');
      await chat().send('hello');
      final sessionId = chat().currentSessionId;

      chat().newSession();
      chat().setAgent(null);
      await chat().openSession(sessionId);

      expect(chatState().agentId, 'a1');
    });

    test('reopening drops an agent that was deleted meanwhile', () async {
      await saveAgent();
      chat().setModel('p1/m1');
      chat().setAgent('a1');
      await chat().send('hello');
      final sessionId = chat().currentSessionId;
      await container.read(agentsProvider.notifier).delete('a1');

      chat().newSession();
      await chat().openSession(sessionId);

      expect(chatState().agentId, isNull);
    });

    test(
      'every skill the agent has goes into the one system message',
      () async {
        final loader = container.read(agentLoaderProvider);
        await loader.saveSkill(
          const Skill(
            id: 's1',
            name: 'Rubric',
            instructions: 'Score it.\n\n### Reference\nBand 7',
          ),
        );
        await container
            .read(agentsProvider.notifier)
            .save(
              const Agent(
                id: 'a1',
                name: 'Tutor',
                surface: AgentSurface.chat,
                systemPrompt: 'Be patient.',
                skillIds: ['s1'],
              ),
            );
        await container.read(agentRegistryProvider.notifier).refresh();
        chat().setModel('p1/m1');
        chat().setAgent('a1');
        await chat().send('hello');

        final system = llm.last!.messages
            .where((m) => m.role == Role.system)
            .single
            .text;
        expect(system, startsWith('Be patient.'));
        expect(system, contains('## Rubric\nScore it.'));
        expect(system, contains('### Reference\nBand 7'));
      },
    );

    test('an edited skill applies from the next message, no restart', () async {
      final loader = container.read(agentLoaderProvider);
      final s = await loader.saveSkill(
        const Skill(id: 's1', name: 'Cite', instructions: 'old rule'),
      );
      await container
          .read(agentsProvider.notifier)
          .save(
            const Agent(
              id: 'a1',
              name: 'T',
              surface: AgentSurface.chat,
              skillIds: ['s1'],
            ),
          );
      chat().setModel('p1/m1');
      chat().setAgent('a1');
      await chat().send('one');
      await loader.saveSkill(s.copyWith(instructions: 'new rule'));
      await pumpEventQueue();
      await chat().send('two');

      expect(llm.last!.messages.first.text, contains('new rule'));
      expect(llm.last!.messages.first.text, isNot(contains('old rule')));
    });

    test('selecting an agent fills only the options it defines', () async {
      chat().setModel('p1/m1');
      chat().setTemperature(1.2);
      chat().setWebEnabled(false);
      await container
          .read(agentsProvider.notifier)
          .save(
            const Agent(
              id: 'a1',
              name: 'T',
              surface: AgentSurface.chat,
              settings: AgentSettings(
                reasoningEffort: ReasoningEffort.high,
                reasoningEffortSet: true,
                tools: {'web': true},
              ),
            ),
          );
      chat().setAgent('a1');

      expect(chatState().reasoningEffort, ReasoningEffort.high);
      expect(chatState().webEnabled, isTrue);
      expect(chatState().temperature, 1.2, reason: 'left as the user had it');
      expect(chatState().agentApplied, {
        AgentOption.reasoningEffort,
        AgentOption.web,
      });
    });

    test('an override is for this chat; Reset to agent restores it', () async {
      chat().setModel('p1/m1');
      await container
          .read(agentsProvider.notifier)
          .save(
            const Agent(
              id: 'a1',
              name: 'T',
              surface: AgentSurface.chat,
              settings: AgentSettings(temperature: 0.2, temperatureSet: true),
            ),
          );
      chat().setAgent('a1');
      expect(chat().agentOverridden, isFalse);
      chat().setTemperature(1.5);
      expect(chat().agentOverridden, isTrue);
      final stored = await container.read(agentRepoProvider).byId('a1');
      expect(stored!.settings.temperature, 0.2, reason: 'agent unchanged');

      chat().resetToAgent();
      expect(chatState().temperature, 0.2);
      expect(chat().agentOverridden, isFalse);
    });

    test('CHAT-55 History opens a chat with the remembered options, not the '
        'previous chat agent values', () async {
      final providers = container.read(providerRepoProvider);
      await providers.upsertProvider(
        const ent.Provider(
          id: 'p1',
          name: 'P',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://example.com',
          keyRef: 'k',
        ),
      );
      await providers.upsertModel(
        const ent.Model(
          id: 'm1',
          providerId: 'p1',
          apiName: 'm1',
          displayName: 'M1',
          caps: ent.ModelCapabilities(tools: true),
        ),
      );
      await container.read(providersControllerProvider.future);
      chat();
      await pumpEventQueue();
      // The remembered choices: Web off, Temperature auto, Reasoning low.
      chat().setModel('p1/m1');
      chat().setWebEnabled(false);
      chat().setTemperature(null);
      chat().setReasoningEffort(ReasoningEffort.low);
      await chat().send('no agent');
      final plain = chat().currentSessionId;
      await container
          .read(agentsProvider.notifier)
          .save(
            const Agent(
              id: 'web',
              name: 'Web only',
              surface: AgentSurface.chat,
              settings: AgentSettings(tools: {AgentToolIds.web: true}),
            ),
          );
      chat().newSession();
      chat().setAgent('web');
      await chat().send('web agent');
      final webOnly = chat().currentSessionId;
      await container
          .read(agentsProvider.notifier)
          .save(
            const Agent(
              id: 'all',
              name: 'Researcher',
              surface: AgentSurface.chat,
              settings: AgentSettings(
                temperature: 0.2,
                temperatureSet: true,
                reasoningEffort: ReasoningEffort.high,
                reasoningEffortSet: true,
                tools: {AgentToolIds.web: true, 'mcp:docs': true},
              ),
            ),
          );
      chat().newSession();
      chat().setAgent('all');
      await chat().send('researcher');
      expect(chatState().temperature, 0.2);
      expect(chatState().mcpServerIds, {'docs'});

      await chat().openSession(plain);
      expect(chatState().agentId, isNull);
      expect(chatState().webEnabled, isFalse);
      expect(chatState().temperature, isNull);
      expect(chatState().reasoningEffort, ReasoningEffort.low);
      expect(chatState().mcpServerIds, isEmpty);
      await chat().send('plain again');
      expect((llm.last!.webSearch, llm.last!.webFetch), (false, false));
      expect(llm.last!.temperature, isNull);

      // Its own agent sets only Web: the rest are the remembered ones.
      chat().newSession();
      chat().setAgent('all');
      await chat().openSession(webOnly);
      expect(chatState().agentId, 'web');
      expect(chatState().webEnabled, isTrue);
      expect(chatState().temperature, isNull);
      expect(chatState().reasoningEffort, ReasoningEffort.low);
      expect(chatState().agentApplied, {AgentOption.web});

      // A choice made on the bar is remembered, so it carries as before.
      chat().setTemperature(0.7);
      chat().setWebEnabled(true);
      await chat().openSession(plain);
      expect(chatState().temperature, 0.7);
      expect(chatState().webEnabled, isTrue);
    });

    test('CHAT-55 the remembered options a reopened chat starts from are '
        'the saved ones from launch', () async {
      final settings = container.read(settingsRepoProvider);
      await settings.setDouble('chat.temperature', 0.7);
      await settings.setString('chat.reasoningEffort', 'low');
      await settings.setBool('chat.webEnabled', true);
      chat().setModel('p1/m1');
      for (var i = 0; i < 100 && chatState().temperature != 0.7; i++) {
        await pumpEventQueue();
      }
      await chat().send('no agent');
      final plain = chat().currentSessionId;
      await container
          .read(agentsProvider.notifier)
          .save(
            const Agent(
              id: 'all',
              name: 'Researcher',
              surface: AgentSurface.chat,
              settings: AgentSettings(
                temperature: 0.2,
                temperatureSet: true,
                reasoningEffort: ReasoningEffort.high,
                reasoningEffortSet: true,
                tools: {AgentToolIds.web: false},
              ),
            ),
          );
      chat().newSession();
      chat().setAgent('all');
      expect(chatState().webEnabled, isFalse);

      await chat().openSession(plain);
      expect(chatState().temperature, 0.7);
      expect(chatState().reasoningEffort, ReasoningEffort.low);
      expect(chatState().webEnabled, isTrue);
    });

    test(
      'Web controls both tools, persists one default, and respects agent overrides',
      () async {
        // Both wire tools are gated by the selected model's tool support.
        final providers = container.read(providerRepoProvider);
        await providers.upsertProvider(
          const ent.Provider(
            id: 'p1',
            name: 'P',
            kind: ProviderKind.openAiCompatible,
            baseUrl: 'https://example.com',
            keyRef: 'k',
          ),
        );
        await providers.upsertModel(
          const ent.Model(
            id: 'm1',
            providerId: 'p1',
            apiName: 'm1',
            displayName: 'M1',
            caps: ent.ModelCapabilities(tools: true),
          ),
        );
        await container.read(providersControllerProvider.future);
        chat().setModel('p1/m1');
        chat().setWebEnabled(true);
        await chat().send('read https://example.org');
        expect(chatState().agentId, isNull);
        expect(llm.last!.webFetch, isTrue);
        expect(llm.last!.webSearch, isTrue);

        // One remembered default survives new chats and unset agent settings.
        chat().newSession();
        expect(chatState().webEnabled, isTrue);
        await container
            .read(agentsProvider.notifier)
            .save(const Agent(id: 'a1', name: 'T', surface: AgentSurface.chat));
        chat().setAgent('a1');
        expect(chatState().webEnabled, isTrue);
        chat().setWebEnabled(false);
        await chat().send('again');
        expect(llm.last!.webFetch, isFalse);
        expect(llm.last!.webSearch, isFalse);
        await pumpEventQueue();
        final settings = container.read(settingsRepoProvider);
        expect(await settings.getBool('chat.webEnabled'), isFalse);
        expect(await settings.getBool('chat.webSearch'), isNull);
        expect(await settings.getBool('chat.webFetch'), isNull);
        container.invalidate(chatControllerProvider);
        chat();
        await pumpEventQueue();
        expect(chatState().webEnabled, isFalse);

        final loader = container.read(agentLoaderProvider);
        await loader.saveSkill(
          const Skill(
            id: 'web-skill',
            name: 'Research',
            instructions: 'Research with available sources.',
          ),
        );
        final agent = const Agent(
          id: 'web-agent',
          name: 'Researcher',
          surface: AgentSurface.chat,
          skillIds: ['web-skill'],
          settings: AgentSettings(tools: {AgentToolIds.web: false}),
        );
        await container.read(agentsProvider.notifier).save(agent);
        await container.read(agentRegistryProvider.notifier).refresh();
        chat().setModel('p1/m1');
        chat().setAgent(agent.id);
        await chat().send('agent explicitly disabled Web');
        expect((llm.last!.webSearch, llm.last!.webFetch), (false, false));

        await container
            .read(agentsProvider.notifier)
            .save(
              agent.copyWith(
                settings: const AgentSettings(tools: {AgentToolIds.web: true}),
              ),
            );
        await container.read(agentRegistryProvider.notifier).refresh();
        chat().setAgent(agent.id);
        await chat().send('agent settings enable Web');
        expect((llm.last!.webSearch, llm.last!.webFetch), (true, true));
        chat().setWebEnabled(false);
        expect(chat().agentOverridden, isTrue);
        await chat().send('user disables all Web, including the skill');
        expect((llm.last!.webSearch, llm.last!.webFetch), (false, false));
        chat().resetToAgent();
        expect(chatState().webEnabled, isTrue);
      },
    );

    test('an incognito session persists no agent', () async {
      await saveAgent();
      chat().setIncognito(true);
      chat().setModel('p1/m1');
      chat().setAgent('a1');
      await chat().send('hello');

      final rows = await container.read(sessionRepoProvider).allSessions();
      expect(rows, isEmpty);
      // Still applies to the live turn — incognito is about storage.
      expect(llm.last!.messages.first.role, Role.system);
    });
  });

  group('draw', () {
    test('no agent leaves the prompt untouched', () async {
      unawaited(draw().setModel('p1/img'));
      draw().setPrompt('a red bicycle');
      await draw().generate();

      expect(images.last!.prompt, 'a red bicycle');
    });

    test('the agent prefix composes into the prompt', () async {
      await saveAgent(surface: AgentSurface.draw);
      await container.read(drawAgentIdProvider.notifier).set('a1');
      unawaited(draw().setModel('p1/img'));
      draw().setPrompt('a red bicycle');
      await draw().generate();

      expect(images.last!.prompt, 'a red bicycle');
      expect(images.last!.agentInstruction, 'watercolor style');
      expect(images.last!.effectivePrompt, 'watercolor style\n\na red bicycle');
    });

    test('a chat agent never composes into an image prompt', () async {
      await saveAgent();
      await container.read(drawAgentIdProvider.notifier).set('a1');
      unawaited(draw().setModel('p1/img'));
      draw().setPrompt('a red bicycle');
      await draw().generate();

      expect(images.last!.prompt, 'a red bicycle');
    });

    test(
      'agent selection survives Undo and clears after deletion expires',
      () async {
        await saveAgent(surface: AgentSurface.draw);
        await container.read(drawAgentIdProvider.notifier).set('a1');
        await container.read(agentsProvider.notifier).delete('a1');
        await pumpEventQueue();
        expect(container.read(drawAgentIdProvider), 'a1');
        final notices = container.read(notificationServiceProvider.notifier);
        final toast = notices.pendingToast!;
        toast.action!.onPressed();
        toast.complete(ToastDismissReason.action);
        await pumpEventQueue();
        expect(container.read(drawAgentIdProvider), 'a1');
        await container.read(agentsProvider.notifier).delete('a1');
        notices.pendingToast!.complete(ToastDismissReason.dismissed);
        await pumpEventQueue();

        expect(container.read(drawAgentIdProvider), isNull);
      },
    );
  });

  group('store', () {
    test('editing an agent keeps its place in the list', () async {
      await saveAgent(id: 'a1', name: 'First');
      await saveAgent(id: 'a2', name: 'Second');
      final first = await container.read(agentRepoProvider).byId('a1');

      await container
          .read(agentsProvider.notifier)
          .save(first!.copyWith(name: 'Renamed'));
      final all = await container.read(agentRepoProvider).all();

      expect(all.map((a) => a.name), ['Renamed', 'Second']);
      expect(all.first.createdAt, first.createdAt);
    });

    test('reorder persists the arrangement', () async {
      await saveAgent(id: 'a1', name: 'First');
      await saveAgent(id: 'a2', name: 'Second');

      await container.read(agentsProvider.notifier).reorder(['a2', 'a1']);
      final all = await container.read(agentRepoProvider).all();

      expect(all.map((a) => a.id), ['a2', 'a1']);
    });

    test('a surface only offers its own agents', () async {
      await saveAgent(id: 'a1', surface: AgentSurface.chat);
      await saveAgent(id: 'a2', surface: AgentSurface.draw);
      await container.read(agentsProvider.future);

      expect(
        container
            .read(agentsForSurfaceProvider(AgentSurface.chat))
            .map((a) => a.id),
        ['a1'],
      );
      expect(
        container
            .read(agentsForSurfaceProvider(AgentSurface.draw))
            .map((a) => a.id),
        ['a2'],
      );
    });
  });
}

/// Captures the request a chat turn actually sent.
class _CapturingLlm implements LlmService {
  ChatTurnRequest? last;

  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    last = req;
    return Stream.fromIterable(const [
      TextDelta('ok'),
      StreamDone(FinishReason.stop),
    ]);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Captures the request an image generation actually sent.
class _CapturingImages implements ImageService {
  ImageRequest? last;

  @override
  Stream<ImageServiceEvent> generate(
    ImageRequest req, {
    LlmCancelToken? cancel,
  }) {
    last = req;
    return Stream.fromIterable(const [ImageServiceDone()]);
  }

  @override
  Future<ImageCapabilities?> capabilitiesFor(String modelRef) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
