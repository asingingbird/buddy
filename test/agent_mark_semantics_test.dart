import 'dart:ui' show Tristate;

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/chat/chat_options.dart';
import 'package:buddy/features/chat/chat_options_bar.dart';
import 'package:buddy/features/chat/chat_skills.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/config_panel_widgets.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// A screen reader hears each option the agent set with its mark, in its
/// row's own item, after the row's name and value: "Reasoning effort, High,
/// From the agent" / "思考强度，高，来自智能体"; the mark is no item of its own,
/// so it isn't read twice or alone (owner, 2026-11-29, AGENT-MARK-SR A).
/// The same for every row with the mark: Skills and MCP servers in the
/// agent's card, and the agent's skills in the Skills sheet.
///
/// Each option row is read once: a switch row's label is no item of its own
/// beside the switch that reads it, nor is a tooltip only repeating it (Web
/// access read "Web access, Web access" before its switch), and the
/// Temperature readout is no item of its own before the slider that reads
/// the value ("0.2" was read alone first).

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

const _rubric = Skill(
  id: 'rubric',
  name: 'Rubric',
  description: 'Score the answer',
  instructions: 'Score it.',
);

const _precise = Agent(
  id: 'precise',
  name: 'Precise',
  surface: AgentSurface.chat,
  skillIds: ['rubric'],
  settings: AgentSettings(
    temperature: 0.2,
    temperatureSet: true,
    reasoningEffort: ReasoningEffort.high,
    reasoningEffortSet: true,
    tools: {AgentToolIds.web: true},
  ),
);

/// Every value the agent set, applied: the five marked rows.
const _applied = ChatOptions(
  modelRef: 'p1/m1',
  agentId: 'precise',
  temperature: 0.2,
  reasoningEffort: ReasoningEffort.high,
  webEnabled: true,
  agentApplied: {
    AgentOption.temperature,
    AgentOption.reasoningEffort,
    AgentOption.web,
    AgentOption.tools,
  },
);

/// Where [node] is on the screen.
Rect _globalRect(SemanticsNode node) {
  var rect = node.rect;
  for (SemanticsNode? n = node; n != null; n = n.parent) {
    final transform = n.transform;
    if (transform != null) rect = MatrixUtils.transformRect(transform, rect);
  }
  return rect;
}

/// What a screen reader is given for each item: its label, value, on/off
/// state, hint and tooltip, as the platforms read them, joined in that
/// order with the language's comma, and where the item is. A node merged
/// into its parent is no item of its own: the platforms get only the merged
/// one.
List<({SemanticsData data, String read, Rect rect})> _items(
  WidgetTester tester,
  String lang,
) {
  final comma = lang == 'zh' ? '，' : ', ';
  final items = <({SemanticsData data, String read, Rect rect})>[];
  void walk(SemanticsNode node) {
    if (node.isMergedIntoParent) return;
    final d = node.getSemanticsData();
    final toggled = d.flagsCollection.isToggled;
    final state = switch (toggled) {
      Tristate.isTrue => lang == 'zh' ? '开' : 'on',
      Tristate.isFalse => lang == 'zh' ? '关' : 'off',
      _ => '',
    };
    final read = [
      d.label.replaceAll('\n', comma),
      d.value,
      state,
      d.hint,
      d.tooltip,
    ].where((part) => part.isNotEmpty).join(comma);
    if (read.isNotEmpty) {
      items.add((data: d, read: read, rect: _globalRect(node)));
    }
    node.visitChildren((child) {
      walk(child);
      return true;
    });
  }

  for (final view in tester.binding.renderViews) {
    walk(view.owner!.semanticsOwner!.rootSemanticsNode!);
  }
  return items;
}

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
    // A model that can't use tools: Web access is greyed, its tooltip
    // saying why.
    await repo.upsertModel(
      const ent.Model(
        id: 'm2',
        providerId: 'p1',
        apiName: 'gpt-3.5',
        displayName: 'GPT-3.5',
        caps: ent.ModelCapabilities(acceptsTemperature: true),
      ),
    );
    await c.read(providersControllerProvider.future);
    await c.read(agentRepoProvider).upsertSkill(_rubric);
    await c.read(agentsProvider.notifier).save(_precise);
    await c.read(agentRegistryProvider.notifier).refresh();
  });

  tearDown(() async {
    await pumpEventQueue();
    c.dispose();
    await db.close();
  });

  Future<void> open(
    WidgetTester tester,
    String lang, {
    ChatOptions options = _applied,
    Agent? agent = _precise,
  }) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        locale: Locale(lang),
        theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
        Scaffold(
          body: Center(
            child: ChatOptionsBar(
              options: options,
              activeAgent: agent,
              agentOverridden: false,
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

  for (final lang in ['en', 'zh']) {
    final l10n = lookupAppLocalizations(Locale(lang));
    final mark = l10n.agentFromAgent;
    final comma = lang == 'zh' ? '，' : ', ';

    testWidgets('each marked row is read with its mark ($lang)', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await open(tester, lang);
      final items = _items(tester, lang);
      final reads = items.map((item) => item.read).toList();
      // As the option gives them.
      for (final row in [
        [l10n.chatReasoningEffort, l10n.levelHigh],
        [l10n.chatTemperature, '0.2'],
        [l10n.chatWebToggle, lang == 'zh' ? '开' : 'on'],
      ]) {
        expect(reads, contains([...row, mark].join(comma)), reason: '$reads');
      }
      // Skills and MCP servers in the agent's card, the same way (the
      // chat's skills turned off).
      expect(
        reads,
        contains([l10n.chatSkills, l10n.chatSkillsOff, mark].join(comma)),
        reason: '$reads',
      );
      expect(
        reads,
        contains([l10n.mcpChatTools, l10n.mcpChatToolsOff, mark].join(comma)),
        reason: '$reads',
      );
      // Five rows carry the mark, each once, and the mark is no item of its
      // own: nothing reads it but as a row's last words.
      final marked = items.where((item) => item.read.contains(mark));
      expect(marked, hasLength(5), reason: '$reads');
      for (final item in marked) {
        expect(item.data.hint, mark);
        expect(item.data.label, isNot(contains(mark)));
        expect(item.data.tooltip, isNot(contains(mark)));
      }
      semantics.dispose();
    });

    testWidgets('each option row reads its name and value once ($lang)', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await open(tester, lang);
      final items = _items(tester, lang);
      List<String> inRow(Finder row) {
        final rect = tester.getRect(row);
        return [
          for (final item in items)
            if (rect.contains(item.rect.center)) item.read,
        ];
      }

      final on = lang == 'zh' ? '开' : 'on';
      // The switch alone reads the row: no label of its own, no tooltip
      // repeating it.
      expect(inRow(find.widgetWithText(PanelSwitchRow, l10n.chatWebToggle)), [
        [l10n.chatWebToggle, on, mark].join(comma),
      ]);
      expect(inRow(find.widgetWithText(PanelSwitchRow, l10n.chatKeepContext)), [
        [l10n.chatKeepContext, on].join(comma),
      ]);
      // The slider reads the value; the readout before it is no item.
      expect(inRow(find.byType(PanelTemperatureRow)), [
        [l10n.chatTemperature, '0.2', mark].join(comma),
        l10n.levelAuto,
      ]);
      semantics.dispose();
    });

    testWidgets('a tooltip saying more than the name is still read ($lang)', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await open(
        tester,
        lang,
        options: const ChatOptions(modelRef: 'p1/m2', webEnabled: true),
        agent: null,
      );
      final row = tester.getRect(
        find.widgetWithText(PanelSwitchRow, l10n.chatWebToggle),
      );
      expect(
        [
          for (final item in _items(tester, lang))
            if (row.contains(item.rect.center)) item.read,
        ],
        [
          l10n.chatWebUnsupported,
          [l10n.chatWebToggle, lang == 'zh' ? '关' : 'off'].join(comma),
        ],
      );
      semantics.dispose();
    });

    testWidgets("the Skills sheet reads the agent's skill with its mark "
        '($lang)', (tester) async {
      final semantics = tester.ensureSemantics();
      await open(tester, lang);
      await tester.tap(find.text(l10n.chatSkills));
      await tester.pumpAndSettle();
      expect(find.byType(SkillsSheet), findsOneWidget);
      final items = _items(tester, lang);
      final marked = items.where((item) => item.read.contains(mark)).toList();
      expect(marked, hasLength(1), reason: '${items.map((i) => i.read)}');
      expect(marked.single.read, startsWith(_rubric.name));
      expect(marked.single.read, endsWith(mark));
      expect(marked.single.data.hint, mark);
      expect(marked.single.data.tooltip, isEmpty);
      semantics.dispose();
    });
  }

  testWidgets('no mark, nothing read for it', (tester) async {
    final semantics = tester.ensureSemantics();
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        Scaffold(
          body: Center(
            child: ChatOptionsBar(
              options: const ChatOptions(
                modelRef: 'p1/m1',
                temperature: 0.2,
                reasoningEffort: ReasoningEffort.high,
                webEnabled: true,
              ),
              activeAgent: null,
              agentOverridden: false,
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
    final reads = _items(tester, 'en').map((item) => item.read);
    expect(reads, contains('Reasoning effort, High'));
    expect(reads, contains('Temperature, 0.2'));
    expect(reads.where((read) => read.contains('From the agent')), isEmpty);
    semantics.dispose();
  });
}
