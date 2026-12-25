import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/chat/chat_skills.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// REG-263 line 26: the Skills sheet's "Reset to agent" turns the agent's
/// skills back on and leaves the chat's other options as the user set them,
/// as the Workshop's sheet does.
class _Llm extends Fake implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    yield const TextDelta('ok');
    yield const StreamDone(FinishReason.stop);
  }
}

class _Background implements StreamBackgroundCoordinator {
  @override
  Stream<void> get backgrounded => const Stream.empty();
  @override
  Stream<void> get expired => const Stream.empty();
  @override
  Future<void> updateActiveStreams(
    StreamSource source,
    int activeStreams,
  ) async {}
  @override
  Future<void> dispose() async {}
}

final _en = lookupAppLocalizations(const Locale('en'));

void main() {
  late AppDatabase db;
  late ProviderContainer c;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(_Llm()),
        streamBackgroundCoordinatorProvider.overrideWithValue(_Background()),
      ],
    );
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'OpenAI',
        kind: ProviderKind.openai,
        baseUrl: 'https://api.openai.com',
        keyRef: 'k1',
      ),
    );
    for (final id in ['m1', 'm2']) {
      await repo.upsertModel(
        ent.Model(
          id: id,
          providerId: 'p1',
          apiName: 'api-$id',
          displayName: 'Model $id',
          caps: const ent.ModelCapabilities(
            tools: true,
            acceptsTemperature: true,
            acceptsReasoningEffort: true,
          ),
        ),
      );
    }
    await c.read(providersControllerProvider.future);
    final agents = c.read(agentRepoProvider);
    for (final s in const [
      Skill(id: 'cite', name: 'Cite sources', instructions: 'Cite.'),
      Skill(id: 'plain', name: 'Plain words', instructions: 'Be plain.'),
    ]) {
      await agents.upsertSkill(s);
    }
    await c
        .read(agentsProvider.notifier)
        .save(
          const Agent(
            id: 'a2',
            name: 'Pinned',
            surface: AgentSurface.chat,
            modelRef: 'p1/m1',
            skillIds: ['cite', 'plain'],
            settings: AgentSettings(
              temperature: 0.3,
              temperatureSet: true,
              tools: {AgentToolIds.web: true},
            ),
          ),
        );
    await c.read(agentRegistryProvider.notifier).refresh();
  });

  tearDown(() async {
    await pumpEventQueue();
    c.dispose();
    await db.close();
  });

  testWidgets('Reset to agent in the Skills sheet keeps the model, '
      'temperature and Web search', (tester) async {
    final ctl = c.read(chatControllerProvider.notifier)
      ..setModel('p1/m1')
      ..setAgent('a2');
    await tester.pump();
    ctl
      ..setModel('p1/m2')
      ..setTemperature(1.5)
      ..setWebEnabled(false);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(c, const ChatScreen(), theme: AppTheme.light()),
    );
    await tester.pumpAndSettle();
    await tester.tap(findTooltip(_en.chatModelSettings));
    await tester.pumpAndSettle();
    await tester.tap(
      find.ancestor(
        of: find.text(_en.chatSkills),
        matching: find.byType(ListTile),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.ancestor(
          of: find.text('Cite sources'),
          matching: find.byType(ListTile),
        ),
        matching: find.byType(AppSwitch),
      ),
    );
    await tester.pumpAndSettle();
    expect(c.read(chatControllerProvider).skills.on, isNot(contains('cite')));

    // The sheet header's icon button (REG-263.7), not the options card's.
    await tester.tap(
      find.descendant(
        of: find.byType(SkillsSheet),
        matching: findTooltip(_en.agentResetToAgent),
      ),
    );
    await tester.pumpAndSettle();
    final s = c.read(chatControllerProvider);
    expect(s.skills.on, containsAll(['cite', 'plain']));
    expect(s.modelRef, 'p1/m2');
    expect(s.temperature, 1.5);
    expect(s.webEnabled, isFalse);
  });
}
