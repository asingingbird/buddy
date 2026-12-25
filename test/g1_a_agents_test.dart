import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fault_injection.dart';
import 'support/l10n_host.dart';
import 't2_chat_controller_test.dart' show TurnLlm;

class _Images extends Fake implements ImageService {
  @override
  Future<ImageCapabilities?> capabilitiesFor(String modelRef) async => null;
}

class _Models extends ProvidersController {
  _Models(this.gate);
  final Completer<ProvidersState> gate;
  @override
  Future<ProvidersState> build() => gate.future;
}

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late TurnLlm llm;
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    llm = TurnLlm();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
        imageServiceProvider.overrideWithValue(_Images()),
        providersControllerProvider.overrideWith(ProvidersController.new),
      ],
    );
    final repo = container.read(providerRepoProvider);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'P',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.com',
        keyRef: 'key',
      ),
    );
    for (final kind in [ModelKind.chat, ModelKind.image]) {
      await repo.upsertModel(
        ent.Model(
          id: kind.name,
          providerId: 'p',
          apiName: kind.name,
          displayName: '${kind.name} model',
          kind: kind,
          caps: ent.ModelCapabilities(imageGen: kind == ModelKind.image),
        ),
      );
    }
    await container.read(providersControllerProvider.future);
    await container.read(agentsProvider.future);
    await container.read(agentRegistryProvider.future);
  });
  tearDown(() async {
    await pumpMicrotasks();
    container.dispose();
    await db.close();
  });

  test('AGT-03 selecting before models reload replays the image pin', () async {
    await container
        .read(agentsProvider.notifier)
        .save(
          const Agent(
            id: 'a',
            name: 'A',
            surface: AgentSurface.draw,
            modelRef: 'p/late',
            settings: AgentSettings(draw: {'n': 3}),
          ),
        );
    final gate = Completer<ProvidersState>();
    container.dispose();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
        imageServiceProvider.overrideWithValue(_Images()),
        providersControllerProvider.overrideWith(() => _Models(gate)),
      ],
    );
    await container.read(agentsProvider.future);
    final draw = container.read(drawControllerProvider.notifier);
    await container.read(drawAgentIdProvider.notifier).ready;
    await pumpMicrotasks();
    unawaited(draw.setModel('p/old'));
    expect(container.read(providersControllerProvider).isLoading, isTrue);

    await container.read(drawAgentIdProvider.notifier).set('a');
    expect(container.read(drawAgentIdProvider), 'a');
    expect(
      await container.read(settingsRepoProvider).getString('draw.agentId'),
      'a',
    );
    expect(
      container.read(agentsProvider).asData?.value.single.modelRef,
      'p/late',
    );
    gate.complete(
      const ProvidersState(
        models: [
          ent.Model(
            id: 'late',
            providerId: 'p',
            apiName: 'image',
            displayName: 'image model',
            kind: ModelKind.image,
            caps: ent.ModelCapabilities(imageGen: true),
          ),
        ],
      ),
    );
    await container.read(providersControllerProvider.future);
    await pumpMicrotasks();

    expect(container.read(drawControllerProvider).draft.modelRef, 'p/late');
    expect(container.read(drawControllerProvider).draft.n, 3);
  });
  test(
    'DRAW-15 canvas launch uses the stored pin without a saved model',
    () async {
      await container
          .read(agentsProvider.notifier)
          .save(
            const Agent(
              id: 'a',
              name: 'A',
              surface: AgentSurface.draw,
              modelRef: 'p/image',
            ),
          );
      await container.read(settingsRepoProvider).setString('draw.agentId', 'a');
      container.dispose();
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          imageServiceProvider.overrideWithValue(_Images()),
        ],
      );

      container.read(drawControllerProvider);
      await container.read(drawAgentIdProvider.notifier).ready;
      await container.read(providersControllerProvider.future);
      await pumpEventQueue(times: 50);

      expect(container.read(drawControllerProvider).draft.modelRef, 'p/image');
      expect(container.read(drawAgentIdProvider), 'a');
    },
  );

  test('AGT-14 selecting a pin keeps the agent in a saved session', () async {
    await container
        .read(agentsProvider.notifier)
        .save(
          const Agent(
            id: 'a',
            name: 'A',
            surface: AgentSurface.chat,
            modelRef: 'p/chat',
          ),
        );
    final chat = container.read(chatControllerProvider.notifier);
    await pumpMicrotasks();
    final sessions = container.read(sessionRepoProvider);
    await sessions.upsertSession(
      SessionRow(
        id: chat.currentSessionId,
        title: 'saved',
        createdAt: 1,
        updatedAt: 1,
      ),
    );

    chat.setAgent('a');
    await pumpMicrotasks();
    final saved = await sessions.sessionById(chat.currentSessionId);

    expect(saved?.agentId, 'a');
    expect(saved?.defaultModelRef, 'p/chat');
  });
  test('AGT-14 no-op saves preserve agent revision history', () async {
    final loader = container.read(agentLoaderProvider);
    final saved = await loader.saveAgent(
      const Agent(id: 'a', name: 'A', surface: AgentSurface.chat),
    );

    await loader.saveAgent(saved);

    expect(
      await container.read(agentRepoProvider).revisionsFor('agent', 'a'),
      isEmpty,
    );
  });
  test('AGT-14 no-op skill apply preserves revision history', () async {
    final loader = container.read(agentLoaderProvider);
    final saved = await loader.saveSkill(const Skill(id: 's', name: 'S'));

    await loader.applySkillDocument(
      AgentSchema.emitSkill(saved),
      source: RevisionSource.ai,
      targetId: 's',
    );

    expect(
      await container.read(agentRepoProvider).revisionsFor('skill', 's'),
      isEmpty,
    );
  });
  test('AGT-14 duplicate bounds a maximum length name', () async {
    final agent = Agent(id: 'a', name: 'A' * 60, surface: AgentSurface.chat);
    await container.read(agentsProvider.notifier).save(agent);
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));

    await container
        .read(agentsProvider.notifier)
        .duplicate(agent, l10n.agentCopyName);

    final agents = await container.read(agentRepoProvider).all();
    expect(agents, hasLength(2));
    expect(agents.last.name.length, lessThanOrEqualTo(60));
  });
  testWidgets('AGT-14 empty skill asks for a skill name', (tester) async {
    await tester.pumpWidget(
      l10nProviderHost(container, const SkillEditorScreen()),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Save').first);
    await tester.pumpAndSettle();

    expect(find.text('Give the agent a name.'), findsNothing);
    expect(
      tester
          .widget<TextField>(find.byType(TextField).first)
          .decoration
          ?.errorText,
      isNotNull,
    );
  });
  testWidgets('AGT-14 agent name field enforces the name limit', (
    tester,
  ) async {
    await tester.pumpWidget(
      l10nProviderHost(container, const AgentEditorScreen()),
    );
    await tester.pumpAndSettle();

    expect(
      tester.widget<TextField>(find.byType(TextField).first).maxLength,
      60,
    );
  });
  test(
    'AGT-14 reopened Workshop preserves saved error and tool lines',
    () async {
      final sessions = container.read(sessionRepoProvider);
      await sessions.upsertSession(
        const SessionRow(
          id: 'w',
          title: 'W',
          createdAt: 1,
          updatedAt: 1,
          kind: SessionKind.workshop,
        ),
      );
      await sessions.insertMessage(
        const StoredMessage(
          id: 'reply',
          sessionId: 'w',
          createdAt: 2,
          versions: [
            StoredMessageVersion(
              text: 'reply',
              error: 'failed',
              searches: [
                SearchEntry(query: 'A', engine: 'agent_get', ok: true),
              ],
            ),
          ],
          message: Message(role: Role.assistant, parts: [TextPart('reply')]),
        ),
      );

      await container.read(workshopControllerProvider.notifier).open('w');

      final reply = container.read(workshopControllerProvider).messages.single;
      expect(reply.error, 'failed');
      expect(reply.tools.single.tool, 'agent_get');
      expect(reply.tools.single.detail, 'A');
    },
  );
}
