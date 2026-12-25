import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/skill_choice.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_options_bar.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/chat/chat_skills.dart';
import 'package:buddy/features/chat/mcp_tool_widgets.dart';
import 'package:buddy/features/models/model_picker_sheet.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/general_settings_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// The owner's r53 requests (2026-11-14): the MCP servers and Skills rows
/// sit in the agent's card, their cells right after the agent's (agent,
/// Skills, then MCP servers; owner, 2026-11-16), in Chat
/// and the Workshop (item 1); Text size's Reset to default has the
/// rounded-rect highlight of the app's text buttons (item 3); the Skills
/// and MCP servers sheets are as tall as the model picker and have its
/// search field (item 5).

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

const _skills = [
  Skill(
    id: 'cite',
    name: 'Cite sources',
    description: 'Link every claim',
    instructions: 'Cite.',
  ),
  Skill(
    id: 'plain',
    name: 'Plain words',
    description: 'Short sentences',
    instructions: 'Be plain.',
  ),
  Skill(
    id: 'tables',
    name: 'Tables',
    description: 'Compare in a grid',
    instructions: 'Use tables.',
  ),
];

// The built-in servers as one set up before they were built in: each is
// its entry's built-in server, listed once.
final _servers = [
  McpServerConfig(
    id: 'ctx',
    title: 'Context7',
    url: 'https://mcp.context7.com/mcp',
    galleryId: 'context7',
    createdAt: DateTime(2026),
  ),
  McpServerConfig(
    id: 'gh',
    title: 'GitHub',
    url: 'https://api.githubcopilot.com/mcp/',
    galleryId: 'github',
    createdAt: DateTime(2026, 1, 2),
  ),
];

/// The [SettingsCard] around [finder].
Finder _cardOf(Finder finder) =>
    find.ancestor(of: finder, matching: find.byType(SettingsCard)).first;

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
    await repo.upsertModel(
      const ent.Model(
        id: 'm2',
        providerId: 'p1',
        apiName: 'plain',
        displayName: 'Plain model',
        caps: ent.ModelCapabilities(acceptsTemperature: true),
      ),
    );
    await c.read(providersControllerProvider.future);
    final agents = c.read(agentRepoProvider);
    for (final s in _skills) {
      await agents.upsertSkill(s);
    }
    for (final s in _servers) {
      await c.read(mcpServerRepoProvider).upsert(s);
    }
    await c
        .read(agentsProvider.notifier)
        .save(
          const Agent(
            id: 'a1',
            name: 'Tutor',
            surface: AgentSurface.chat,
            skillIds: ['cite'],
            settings: AgentSettings(tools: {AgentToolIds.web: true}),
          ),
        );
    await c.read(agentRegistryProvider.notifier).refresh();
  });

  tearDown(() async {
    await pumpEventQueue();
    c.dispose();
    await db.close();
  });

  Future<void> pump(
    WidgetTester tester,
    Widget screen, {
    Size size = const Size(1200, 1600),
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(c, screen, locale: locale, theme: l10nTheme()),
    );
    await tester.pumpAndSettle();
  }

  /// The icons of the collapsed bar's cells, in order.
  List<IconData> cellIcons(WidgetTester tester) => [
    for (final cell
        in tester.widget<CapabilityBar>(find.byType(CapabilityBar)).cells)
      cell.icon,
  ];

  final agentTile = find.ancestor(
    of: find.text('Tutor'),
    matching: find.byType(ListTile),
  );
  final mcpRow = find.ancestor(
    of: find.text(_en.mcpChatTools),
    matching: find.byType(ListTile),
  );
  final skillsRow = find.ancestor(
    of: find.text(_en.chatSkills),
    matching: find.byType(ListTile),
  );

  group('item 1: MCP servers and Skills under the agent', () {
    testWidgets('Chat: their rows are in the agent\'s card, under the agent '
        'row, and their cells come right after the agent\'s', (tester) async {
      c.read(chatControllerProvider.notifier)
        ..setModel('p1/m1')
        ..setAgent('a1');
      await pump(tester, const ChatScreen());

      expect(cellIcons(tester).take(4), [
        AppIcons.agent,
        AppIcons.skill,
        AppIcons.mcpServers,
        AppIcons.keepContext,
      ]);

      await tester.tap(find.byType(CapabilityBar));
      await tester.pumpAndSettle();
      final agentCard = _cardOf(agentTile);
      expect(find.descendant(of: agentCard, matching: mcpRow), findsOneWidget);
      expect(
        find.descendant(of: agentCard, matching: skillsRow),
        findsOneWidget,
      );
      final optionsCard = _cardOf(find.text(_en.chatKeepContext));
      expect(find.descendant(of: optionsCard, matching: mcpRow), findsNothing);
      expect(
        find.descendant(of: optionsCard, matching: skillsRow),
        findsNothing,
      );
      // Agent, Skills, MCP servers, then the next section.
      final tops = [
        tester.getRect(agentTile).bottom,
        tester.getRect(skillsRow).top,
        tester.getRect(skillsRow).bottom,
        tester.getRect(mcpRow).top,
        tester.getRect(mcpRow).bottom,
        tester.getRect(find.text('REASONING EFFORT')).top,
      ];
      for (var i = 1; i < tops.length; i++) {
        expect(tops[i], greaterThanOrEqualTo(tops[i - 1]), reason: '$i');
      }
    });

    // C67-7 A (owner, 2026-11-15): its name only, greyed, the reason in a
    // tooltip, as Chat's Web search row.
    testWidgets('Chat: with a model that can\'t use tools the MCP row stays '
        'in the agent\'s card, greyed with its reason in a tooltip, and the '
        'agent\'s tool warning follows the card', (tester) async {
      c.read(chatControllerProvider.notifier)
        ..setModel('p1/m2')
        ..setAgent('a1');
      await pump(tester, const ChatScreen());
      // After the agent's and Skills' cells.
      final mcpCell = tester
          .widget<CapabilityBar>(find.byType(CapabilityBar))
          .cells[2];
      expect(mcpCell.icon, AppIcons.mcpServers);
      expect(mcpCell.available, isFalse);

      await tester.tap(find.byType(CapabilityBar));
      await tester.pumpAndSettle();
      final agentCard = _cardOf(agentTile);
      final row = find.descendant(of: agentCard, matching: mcpRow);
      expect(row, findsOneWidget);
      expect(tester.widget<ListTile>(row).enabled, isFalse);
      expect(find.text(_en.mcpChatToolsUnsupported), findsNothing);
      expect(
        find.ancestor(
          of: row,
          matching: find.byWidgetPredicate(
            (w) => w is Tooltip && w.message == _en.mcpChatToolsUnsupported,
          ),
        ),
        findsOneWidget,
      );
      final warning = find.text(_en.agentNeedsToolsWarning('Tutor'));
      expect(warning, findsOneWidget);
      expect(
        tester.getRect(warning).top,
        greaterThanOrEqualTo(tester.getRect(agentCard).bottom),
      );
    });

    testWidgets('the Workshop: the same, in the helper\'s card', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final loaded = Completer<void>();
        final sub = c.listen(workshopControllerProvider, (previous, next) {
          if (previous != null &&
              !identical(previous.options, next.options) &&
              !loaded.isCompleted) {
            loaded.complete();
          }
        });
        c
            .read(workshopControllerProvider.notifier)
            .start(preferredModel: 'p1/m1');
        await loaded.future.timeout(const Duration(seconds: 5));
        sub.close();
      });
      await pump(
        tester,
        Scaffold(
          appBar: AppBar(
            title: WorkshopOptionsBar(
              showReasoning: false,
              onShowReasoningChanged: (_) {},
            ),
          ),
        ),
      );
      expect(cellIcons(tester).take(4), [
        AppIcons.agent,
        AppIcons.skill,
        AppIcons.mcpServers,
        AppIcons.reasoningEffort,
      ]);
      await tester.tap(find.byType(CapabilityBar));
      await tester.pumpAndSettle();
      final helper = find.ancestor(
        of: find.text(_en.workshopHelperAgent),
        matching: find.byType(ListTile),
      );
      final helperCard = _cardOf(helper);
      expect(find.descendant(of: helperCard, matching: mcpRow), findsOneWidget);
      expect(
        find.descendant(of: helperCard, matching: skillsRow),
        findsOneWidget,
      );
      final optionsCard = _cardOf(find.text(_en.chatShowReasoning));
      expect(find.descendant(of: optionsCard, matching: mcpRow), findsNothing);
      expect(
        find.descendant(of: optionsCard, matching: skillsRow),
        findsNothing,
      );
      expect(
        tester.getRect(skillsRow).top,
        greaterThanOrEqualTo(tester.getRect(helper).bottom),
      );
      expect(
        tester.getRect(mcpRow).top,
        greaterThanOrEqualTo(tester.getRect(skillsRow).bottom),
      );
    });
  });

  group('item 3: Text size\'s Reset to default', () {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('a pill with the text buttons\' own padding around its '
          'label, the label still under the hint (${locale.languageCode})', (
        tester,
      ) async {
        final l10n = lookupAppLocalizations(locale);
        await pump(
          tester,
          const GeneralSettingsScreen(),
          size: const Size(390, 1600),
          locale: locale,
        );
        final label = find.text(l10n.actionResetToDefault);
        await tester.scrollUntilVisible(
          label,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        final button = find.ancestor(
          of: label,
          matching: find.byType(TextButton),
        );
        // No shape of its own: the text buttons' default pill.
        expect(tester.widget<TextButton>(button).style!.shape, isNull);
        // What paints the highlight: the button's Material, the default
        // padding out from the label on each side (owner, 2026-11-15: the
        // label must not reach the pill's rounded ends); the label starts
        // under the hint.
        final context = tester.element(button);
        final padding =
            TextButton(onPressed: null, child: const SizedBox.shrink())
                .defaultStyleOf(context)
                .padding!
                .resolve(const {})!
                .resolve(TextDirection.ltr);
        expect(padding.left, greaterThan(AppSpacing.sm));
        final painted = tester.getRect(
          find.descendant(of: button, matching: find.byType(Material)).first,
        );
        final text = tester.getRect(label);
        expect(text.left - painted.left, closeTo(padding.left, 0.5));
        expect(painted.right - text.right, closeTo(padding.right, 0.5));
        expect(
          text.left,
          closeTo(tester.getRect(find.text(l10n.textSizeHint)).left, 0.5),
        );
      });
    }
  });

  group('item 5: the Skills and MCP servers sheets', () {
    final sheet = find.byType(AppPickerSheet);

    Future<void> close(WidgetTester tester) async {
      Navigator.of(tester.element(sheet)).pop();
      await tester.pumpAndSettle();
    }

    for (final size in const [
      Size(390, 844),
      Size(844, 390),
      Size(1280, 800),
    ]) {
      testWidgets('in Chat they are as tall as the model picker at $size', (
        tester,
      ) async {
        c.read(chatControllerProvider.notifier)
          ..setModel('p1/m1')
          ..setAgent('a1');
        await pump(tester, const ChatScreen(), size: size);
        await tester.tap(find.text('GPT-4.1'));
        await tester.pumpAndSettle();
        expect(find.byType(ModelPickerSheet), findsOneWidget);
        final model = tester.getSize(sheet);
        await close(tester);

        final bar = find.byType(CapabilityBar);
        await tester.tap(
          bar.evaluate().isEmpty ? find.byType(FoldedCapabilityButton) : bar,
        );
        await tester.pumpAndSettle();
        await tester.tap(skillsRow);
        await tester.pumpAndSettle();
        expect(find.byType(SkillsSheet), findsOneWidget);
        expect(tester.getSize(sheet), model);
        await close(tester);

        // The dropdown is open again under the closed sheet.
        await tester.tap(mcpRow);
        await tester.pumpAndSettle();
        expect(find.byType(McpToolsSheet), findsOneWidget);
        expect(tester.getSize(sheet), model);
        await close(tester);
      });
    }

    testWidgets('in the Workshop they are as tall as the model picker', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final loaded = Completer<void>();
        final sub = c.listen(workshopControllerProvider, (previous, next) {
          if (previous != null &&
              !identical(previous.options, next.options) &&
              !loaded.isCompleted) {
            loaded.complete();
          }
        });
        c
            .read(workshopControllerProvider.notifier)
            .start(preferredModel: 'p1/m1');
        await loaded.future.timeout(const Duration(seconds: 5));
        sub.close();
      });
      await pump(
        tester,
        Scaffold(
          appBar: AppBar(
            title: WorkshopOptionsBar(
              showReasoning: false,
              onShowReasoningChanged: (_) {},
            ),
          ),
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAppPickerSheet<void>(
                context: context,
                builder: (_) =>
                    ModelPickerSheet(currentRef: 'p1/m1', onSelected: (_) {}),
              ),
              child: const Text('models'),
            ),
          ),
        ),
        size: const Size(390, 844),
      );
      await tester.tap(find.text('models'));
      await tester.pumpAndSettle();
      final model = tester.getSize(sheet);
      await close(tester);
      for (final row in [skillsRow, mcpRow]) {
        if (row.evaluate().isEmpty) {
          await tester.tap(find.byType(CapabilityBar));
          await tester.pumpAndSettle();
        }
        await tester.tap(row);
        await tester.pumpAndSettle();
        expect(tester.getSize(sheet), model);
        await close(tester);
      }
    });

    /// Opens [builder]'s sheet as Chat does, from a button.
    Future<void> open(
      WidgetTester tester,
      void Function(BuildContext context) show, {
      Locale locale = const Locale('en'),
      Size size = const Size(1200, 1600),
    }) async {
      await pump(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => show(context),
              child: const Text('open'),
            ),
          ),
        ),
        locale: locale,
        size: size,
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    Future<void> search(WidgetTester tester, String query) async {
      await tester.enterText(
        find.descendant(of: sheet, matching: find.byType(TextField)),
        query,
      );
      await tester.pumpAndSettle();
    }

    testWidgets('Skills: the search finds skills by name and description; '
        'the agent\'s section and Other skills stay, filtered', (tester) async {
      final agent = agentById(
        c.read(agentsForSurfaceProvider(AgentSurface.chat)),
        'a1',
      );
      await open(
        tester,
        (context) => showSkillsSheet(
          context,
          SkillsSheetConfig(
            choice: SkillChoice.none.withAgent(['cite']),
            agent: agent,
            hint: 'hint',
            onChanged: (_, _) {},
            onReset: () {},
          ),
        ),
      );
      final agentSection = find.text('SKILLS FROM Tutor');
      final others = find.text(_en.chatSkillsOthers.toUpperCase());
      expect(find.text(_en.commonSearch), findsOneWidget);
      expect(agentSection, findsOneWidget);
      expect(others, findsOneWidget);

      await search(tester, 's');
      expect(agentSection, findsOneWidget);
      expect(others, findsOneWidget);
      expect(find.text('Cite sources'), findsOneWidget);
      expect(find.text('Plain words'), findsOneWidget);

      await search(tester, 'plain');
      expect(find.text('Plain words'), findsOneWidget);
      expect(find.text('Cite sources'), findsNothing);
      expect(find.text('Tables'), findsNothing);
      expect(agentSection, findsNothing);
      expect(others, findsNothing, reason: 'no section above it to part');

      await search(tester, 'grid');
      expect(find.text('Tables'), findsOneWidget, reason: 'its description');
      expect(find.text('Plain words'), findsNothing);

      await search(tester, 'link');
      expect(find.text('Cite sources'), findsOneWidget);
      expect(agentSection, findsOneWidget);

      await search(tester, 'zzz');
      expect(find.text(_en.chatSkillsNoMatches), findsOneWidget);
      for (final s in _skills) {
        expect(find.text(s.name), findsNothing);
      }

      await search(tester, '');
      for (final s in _skills) {
        expect(find.text(s.name), findsOneWidget);
      }
    });

    testWidgets('MCP servers: the search finds servers by name and host', (
      tester,
    ) async {
      await open(
        tester,
        (context) => showMcpToolsSheet(
          context,
          selected: const {},
          incognito: false,
          onChanged: (_, _) {},
        ),
      );
      expect(find.text(_en.commonSearch), findsOneWidget);
      expect(find.text('Context7'), findsOneWidget);
      expect(find.text('GitHub'), findsOneWidget);

      await search(tester, 'git');
      expect(find.text('GitHub'), findsOneWidget);
      expect(find.text('Context7'), findsNothing);

      await search(tester, 'context7.com');
      expect(find.text('Context7'), findsOneWidget, reason: 'its host');
      expect(find.text('GitHub'), findsNothing);

      await search(tester, 'copilot');
      expect(find.text('GitHub'), findsOneWidget, reason: 'its host');

      await search(tester, 'zzz');
      expect(find.text(_en.mcpChatNoMatches), findsOneWidget);
      expect(find.text('Context7'), findsNothing);
    });

    testWidgets('the search reads in Chinese', (tester) async {
      await open(
        tester,
        (context) => showMcpToolsSheet(
          context,
          selected: const {},
          incognito: false,
          onChanged: (_, _) {},
        ),
        locale: const Locale('zh'),
      );
      final zh = lookupAppLocalizations(const Locale('zh'));
      expect(find.text(zh.commonSearch), findsOneWidget);
      await search(tester, 'zzz');
      expect(find.text(zh.mcpChatNoMatches), findsOneWidget);
    });

    for (final locale in const [Locale('en'), Locale('zh')]) {
      final lc = locale.languageCode;
      final l10n = lookupAppLocalizations(locale);

      /// [f] laid out on screen, inside the sheet.
      void visible(WidgetTester tester, Finder f) {
        expect(f, findsOneWidget);
        expect(
          tester.getRect(f).bottom,
          lessThanOrEqualTo(tester.getRect(sheet).bottom),
          reason: 'on screen in the sheet',
        );
      }

      testWidgets('Skills at 320 px, OS text ×2: a query shows what it finds '
          'right under the field, the explanation stepping aside ($lc)', (
        tester,
      ) async {
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await open(
          tester,
          (context) => showSkillsSheet(
            context,
            SkillsSheetConfig(
              choice: SkillChoice.none,
              hint: l10n.chatSkillsHint,
              incognito: true,
              onChanged: (_, _) {},
              onReset: () {},
            ),
          ),
          locale: locale,
          size: const Size(320, 640),
        );
        expect(find.text(l10n.chatSkillsHint), findsOneWidget);
        await search(tester, 'plain');
        expect(find.text(l10n.chatSkillsHint), findsNothing);
        expect(find.text(l10n.chatSkillsIncognito), findsNothing);
        visible(tester, find.text('Plain words'));
        await search(tester, 'zzz');
        visible(tester, find.text(l10n.chatSkillsNoMatches));
        await search(tester, '');
        expect(find.text(l10n.chatSkillsHint), findsOneWidget);
      });

      testWidgets('MCP servers at 320 px, OS text ×2: the same ($lc)', (
        tester,
      ) async {
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await open(
          tester,
          (context) => showMcpToolsSheet(
            context,
            selected: const {},
            incognito: true,
            onChanged: (_, _) {},
          ),
          locale: locale,
          size: const Size(320, 640),
        );
        expect(find.text(l10n.mcpChatToolsHint), findsOneWidget);
        await search(tester, 'git');
        expect(find.text(l10n.mcpChatToolsHint), findsNothing);
        expect(find.text(l10n.mcpChatToolsIncognito), findsNothing);
        visible(tester, find.text('GitHub'));
        await search(tester, 'zzz');
        visible(tester, find.text(l10n.mcpChatNoMatches));
        await search(tester, '');
        expect(find.text(l10n.mcpChatToolsHint), findsOneWidget);
      });
    }

    testWidgets('in Chinese the MCP servers and Skills rows say Off and On '
        'alike, as Settings does', (tester) async {
      final zh = lookupAppLocalizations(const Locale('zh'));
      expect(zh.chatSkillsOff, zh.mcpChatToolsOff);
      expect(zh.chatSkillsOff, zh.statusOff);
      for (final n in [1, 3]) {
        expect(zh.chatSkillsOn(n), zh.mcpChatToolsOn(n));
      }
      c.read(chatControllerProvider.notifier)
        ..setModel('p1/m1')
        ..setAgent('a1');
      await pump(tester, const ChatScreen(), locale: const Locale('zh'));
      await tester.tap(find.byType(CapabilityBar));
      await tester.pumpAndSettle();
      final card = _cardOf(
        find.ancestor(of: find.text('Tutor'), matching: find.byType(ListTile)),
      );
      expect(
        find.descendant(of: card, matching: find.text('已关闭')),
        findsOneWidget,
        reason: 'MCP servers',
      );
      expect(
        find.descendant(of: card, matching: find.text('已开启 1 个')),
        findsOneWidget,
        reason: 'Skills: the agent\'s one skill',
      );
    });
  });
}
