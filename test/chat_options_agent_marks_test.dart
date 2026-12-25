import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/call/call_free_talk.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_options_bar.dart';
import 'package:buddy/features/chat/chat_skills.dart' show FromAgentMark;
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/config_panel_widgets.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

/// Chat's and Free talk's options mark every value the agent set while it is
/// applied: Reasoning effort in its field, before its arrow, and Temperature
/// after its value, as Web access, Skills and MCP servers already were; a
/// mark stays after the user changes the value, Reset to agent then showing
/// (owner, 2026-11-28, CHAT-57.6 A).

class _Llm extends Fake implements LlmService {}

class _Background implements StreamBackgroundCoordinator {
  @override
  Stream<void> get backgrounded => const Stream.empty();
  @override
  Stream<void> get expired => const Stream.empty();
  @override
  Future<void> updateActiveStreams(StreamSource s, int n) async {}
  @override
  Future<void> dispose() async {}
}

const _precise = Agent(
  id: 'precise',
  name: 'Precise',
  surface: AgentSurface.chat,
  settings: AgentSettings(
    temperature: 0.2,
    temperatureSet: true,
    reasoningEffort: ReasoningEffort.high,
    reasoningEffortSet: true,
    tools: {AgentToolIds.web: true},
  ),
);

void main() {
  late AppDatabase db;
  late ProviderContainer c;

  setUpAll(() => loadRealFonts(materialIcons: true));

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
    await repo.upsertModel(
      const ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'gpt-4.1',
        displayName: 'GPT-4.1',
        caps: ent.ModelCapabilities(
          tools: true,
          acceptsTemperature: true,
          acceptsReasoningEffort: true,
        ),
      ),
    );
    await c.read(providersControllerProvider.future);
    await c.read(agentsProvider.notifier).save(_precise);
    await c.read(agentRegistryProvider.notifier).refresh();
  });

  tearDown(() async {
    await pumpEventQueue();
    c.dispose();
    await db.close();
  });

  /// Opens the options dropdown for [options], as Chat's and Call's Free
  /// talk's bars pass them.
  Future<void> open(
    WidgetTester tester,
    ChatOptions options,
    Agent? agent, {
    bool overridden = false,
  }) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
        Scaffold(
          body: Center(
            child: ChatOptionsBar(
              options: options,
              activeAgent: agent,
              agentOverridden: overridden,
              onAgent: (_) {},
              onSkill: (_, _) {},
              onResetSkills: () {},
              onMcpServer: (_, _) {},
              onKeepContext: (_) {},
              onReasoningEffort: (_) {},
              onTemperature: (_) {},
              onWebEnabled: (_) {},
              onResetToAgent: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CapabilityBar));
    await tester.pumpAndSettle();
  }

  Finder markIn(Finder parent) =>
      find.descendant(of: parent, matching: find.byType(FromAgentMark));
  final effort = find.byType(PanelDropdown<ReasoningEffort?>);
  final temperature = find.byType(PanelTemperatureRow);
  final web = find.byWidgetPredicate(
    (w) => w is PanelSwitchRow && w.icon == AppIcons.webSearch,
  );

  testWidgets("Chat: the agent's Reasoning effort, Temperature and Web "
      'access each carry the mark', (tester) async {
    c.read(chatControllerProvider.notifier)
      ..setModel('p1/m1')
      ..setAgent(_precise.id);
    final options = c.read(chatControllerProvider).options;
    expect(options.agentApplied, {
      AgentOption.temperature,
      AgentOption.reasoningEffort,
      AgentOption.web,
    });
    await open(tester, options, _precise);
    expect(find.byType(FromAgentMark), findsNWidgets(3));
    expect(markIn(effort), findsOneWidget);
    expect(markIn(temperature), findsOneWidget);
    expect(markIn(web), findsOneWidget);
    expect(findTooltip('From the agent'), findsNWidgets(3));
  });

  testWidgets("Free talk: its own agent's values carry the mark", (
    tester,
  ) async {
    final ctl = c.read(callFreeTalkOptionsProvider.notifier)
      ..setModel('p1/m1')
      ..setAgent(_precise.id);
    final options = c.read(callFreeTalkOptionsProvider);
    await open(tester, options, ctl.activeAgent);
    expect(markIn(effort), findsOneWidget);
    expect(markIn(temperature), findsOneWidget);
    expect(markIn(web), findsOneWidget);
  });

  testWidgets('no agent: no mark', (tester) async {
    await open(
      tester,
      const ChatOptions(
        modelRef: 'p1/m1',
        temperature: 0.2,
        reasoningEffort: ReasoningEffort.high,
        webEnabled: true,
      ),
      null,
    );
    expect(find.byType(FromAgentMark), findsNothing);
  });

  testWidgets('only what the agent set is marked', (tester) async {
    await open(
      tester,
      const ChatOptions(
        modelRef: 'p1/m1',
        agentId: 'precise',
        temperature: 0.2,
        reasoningEffort: ReasoningEffort.high,
        agentApplied: {AgentOption.temperature},
      ),
      _precise,
    );
    expect(markIn(temperature), findsOneWidget);
    expect(markIn(effort), findsNothing);
    expect(markIn(web), findsNothing);
  });

  testWidgets('the marks stay after the user changes the values, with Reset '
      'to agent', (tester) async {
    await open(
      tester,
      const ChatOptions(
        modelRef: 'p1/m1',
        agentId: 'precise',
        temperature: 1.4,
        reasoningEffort: ReasoningEffort.low,
        agentApplied: {AgentOption.temperature, AgentOption.reasoningEffort},
      ),
      _precise,
      overridden: true,
    );
    expect(markIn(temperature), findsOneWidget);
    expect(markIn(effort), findsOneWidget);
    expect(findTooltip('Reset to agent'), findsOneWidget);
  });

  testWidgets('the effort mark sits before the arrow with the value still on '
      "the card's centre; the temperature mark after its value", (
    tester,
  ) async {
    await open(
      tester,
      const ChatOptions(
        modelRef: 'p1/m1',
        agentId: 'precise',
        temperature: 0.2,
        reasoningEffort: ReasoningEffort.high,
        agentApplied: {AgentOption.temperature, AgentOption.reasoningEffort},
      ),
      _precise,
    );
    final mark = tester.getRect(markIn(effort));
    final arrow = tester.getRect(
      find.descendant(of: effort, matching: find.byIcon(AppIcons.dropdown)),
    );
    expect(mark.right, lessThanOrEqualTo(arrow.left));
    expect(mark.center.dy, closeTo(arrow.center.dy, 0.5));
    final value = tester.getRect(
      find.descendant(of: effort, matching: find.text('High')),
    );
    expect(value.center.dx, closeTo(tester.getCenter(effort).dx, 0.5));
    expect(value.right, lessThanOrEqualTo(mark.left));

    final readout = tester.getRect(
      find.descendant(of: temperature, matching: find.text('0.2')),
    );
    final tempMark = tester.getRect(markIn(temperature));
    final slider = tester.getRect(
      find.descendant(of: temperature, matching: find.byType(Slider)),
    );
    expect(tempMark.left, greaterThanOrEqualTo(readout.right));
    expect(tempMark.center.dy, closeTo(readout.center.dy, 0.5));
    // With the phone's fonts the slider keeps the value's line, after the
    // mark.
    expect(slider.center.dy, closeTo(readout.center.dy, 0.5));
    expect(tempMark.right, lessThanOrEqualTo(slider.left));
  });
}
