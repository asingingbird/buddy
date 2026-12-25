import 'dart:async';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/skill_choice.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_options_bar.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/chat/chat_skills.dart';
import 'package:buddy/features/chat/mcp_tool_widgets.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/notification_toast_scope.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// The owner's request of 2026-11-16 ("also show skills and mcp servers when
/// there is no skills and mcps are added … that's how they can discover these
/// features and add them"): the Skills and MCP servers rows and bar cells show
/// with an empty library and no server, as the agent's do, in Chat and the
/// Workshop (Draw's Skills: r72_draw_skills_test; agent Test's case went with
/// agent Test: owner, 2026-11-16, request 31), and their sheets, empty, say
/// so and lead to adding one, as the agent picker does.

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
final _zh = lookupAppLocalizations(const Locale('zh'));

/// The [SettingsCard] around [finder].
Finder _cardOf(Finder finder) =>
    find.ancestor(of: finder, matching: find.byType(SettingsCard)).first;

Finder _rowOf(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(ListTile));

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
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pumpAndSettle();
  }

  List<CapCell> cells(WidgetTester tester) =>
      tester.widget<CapabilityBar>(find.byType(CapabilityBar)).cells;

  String valueOf(CapCell cell) => (cell.status as CapText).value;

  /// Rows [above] then [below], each under the one before.
  void expectBelow(WidgetTester tester, Finder above, Finder below) => expect(
    tester.getRect(below).top,
    greaterThanOrEqualTo(tester.getRect(above).bottom),
  );

  group('the rows and cells show with nothing added', () {
    test('the library is empty and no server is added', () async {
      expect(c.read(agentLibraryProvider).skills, isEmpty);
      expect(await c.read(mcpServerRepoProvider).all(), isEmpty);
    });

    for (final locale in const [Locale('en'), Locale('zh')]) {
      final l10n = lookupAppLocalizations(locale);
      final lc = locale.languageCode;

      testWidgets('Chat: Skills and MCP servers cells read 0 right after the '
          'agent, and their rows read Off under it in its card ($lc)', (
        tester,
      ) async {
        c.read(chatControllerProvider.notifier).setModel('p1/m1');
        await pump(tester, const ChatScreen(), locale: locale);
        final bar = cells(tester);
        expect(bar.map((cell) => cell.icon).take(4), [
          AppIcons.agent,
          AppIcons.skill,
          AppIcons.mcpServers,
          AppIcons.keepContext,
        ]);
        expect(valueOf(bar[1]), '0');
        expect(valueOf(bar[2]), '0');
        expect(bar[2].available, isTrue);

        await tester.tap(find.byType(CapabilityBar));
        await tester.pumpAndSettle();
        final agentRow = _rowOf(l10n.agentNone);
        final card = _cardOf(agentRow);
        final skills = find.descendant(
          of: card,
          matching: _rowOf(l10n.chatSkills),
        );
        final mcp = find.descendant(
          of: card,
          matching: _rowOf(l10n.mcpChatTools),
        );
        expect(skills, findsOneWidget);
        expect(mcp, findsOneWidget);
        expect(
          find.descendant(of: skills, matching: find.text(l10n.chatSkillsOff)),
          findsOneWidget,
        );
        expect(
          find.descendant(of: mcp, matching: find.text(l10n.mcpChatToolsOff)),
          findsOneWidget,
        );
        expect(tester.widget<ListTile>(mcp).enabled, isTrue);
        expectBelow(tester, agentRow, skills);
        expectBelow(tester, skills, mcp);
      });
    }

    testWidgets('Chat: with a model that can\'t use tools the MCP cell and '
        'row keep their not-available form', (tester) async {
      c.read(chatControllerProvider.notifier).setModel('p1/m2');
      await pump(tester, const ChatScreen());
      final mcpCell = cells(
        tester,
      ).singleWhere((cell) => cell.icon == AppIcons.mcpServers);
      expect(mcpCell.available, isFalse);
      expect(valueOf(mcpCell), _en.chatCapNotAvailable);
      expect(mcpCell.tooltip, _en.mcpChatToolsUnsupported);

      await tester.tap(find.byType(CapabilityBar));
      await tester.pumpAndSettle();
      final row = _rowOf(_en.mcpChatTools);
      expect(row, findsOneWidget);
      expect(tester.widget<ListTile>(row).enabled, isFalse);
      expect(
        find.descendant(of: row, matching: find.text(_en.mcpChatToolsOff)),
        findsNothing,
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
      final bar = cells(tester);
      expect(bar.map((cell) => cell.icon).take(4), [
        AppIcons.agent,
        AppIcons.skill,
        AppIcons.mcpServers,
        AppIcons.reasoningEffort,
      ]);
      expect(valueOf(bar[1]), '0');
      expect(valueOf(bar[2]), '0');

      await tester.tap(find.byType(CapabilityBar));
      await tester.pumpAndSettle();
      final helper = _rowOf(_en.workshopHelperAgent);
      final card = _cardOf(helper);
      final skills = find.descendant(
        of: card,
        matching: _rowOf(_en.chatSkills),
      );
      final mcp = find.descendant(of: card, matching: _rowOf(_en.mcpChatTools));
      expect(
        find.descendant(of: skills, matching: find.text(_en.chatSkillsOff)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: mcp, matching: find.text(_en.mcpChatToolsOff)),
        findsOneWidget,
      );
      expectBelow(tester, helper, skills);
      expectBelow(tester, skills, mcp);
    });
  });

  group('the empty sheets lead to adding one', () {
    /// A router with the sheet's [open] behind a button on `/` (or [home]
    /// there, opened by the test), and the Settings pages its buttons go to
    /// as plain pages naming their path. The gallery's stands in for the
    /// real one: "save server" saves Docs (as the setup step does) and closes
    /// it as the gallery does after a save; "leave" closes it unsaved.
    Future<GoRouter> openInRouter(
      WidgetTester tester,
      Future<void> Function(BuildContext context) open, {
      Locale locale = const Locale('en'),
      Widget? home,
    }) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      Widget page(String path) => Scaffold(body: Text('page $path'));
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (context, _) =>
                home ??
                Scaffold(
                  body: Builder(
                    builder: (context) => TextButton(
                      onPressed: () => open(context),
                      child: const Text('open'),
                    ),
                  ),
                ),
          ),
          GoRoute(
            path: '/settings/skills',
            builder: (_, _) => page('/settings/skills'),
          ),
          GoRoute(
            path: '/settings/mcp',
            builder: (_, _) => page('/settings/mcp'),
            routes: [
              GoRoute(
                path: 'add',
                builder: (context, _) => Scaffold(
                  body: Column(
                    children: [
                      const Text('page /settings/mcp/add'),
                      TextButton(
                        onPressed: () async {
                          await c
                              .read(mcpServerRepoProvider)
                              .upsert(
                                McpServerConfig(
                                  id: 'docs',
                                  title: 'Docs',
                                  url: 'https://mcp.context7.com/mcp',
                                  createdAt: DateTime(2026),
                                ),
                              );
                          if (context.mounted) context.pop();
                        },
                        child: const Text('save server'),
                      ),
                      TextButton(
                        onPressed: () => context.pop(),
                        child: const Text('leave'),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp.router(
            routerConfig: router,
            locale: locale,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: l10nTheme(),
            builder: (_, child) => NotificationToastScope(child: child!),
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (home == null) {
        await tester.tap(find.text('open'));
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
      return router;
    }

    /// Taps [label] on the stand-in gallery and lets its save and the
    /// sheet's reading after it run.
    Future<void> addPageTap(WidgetTester tester, String label) async {
      await tester.tap(find.text(label));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();
    }

    String location(GoRouter router) => router.state.uri.path;

    test('the empty sentences name where to add one, en and zh', () {
      expect(_en.chatSkillsEmpty, contains('Settings → Skills'));
      expect(_zh.chatSkillsEmpty, contains('设置 → 技能'));
      expect(_en.mcpChatToolsEmpty, contains('Settings → MCP servers'));
      expect(_zh.mcpChatToolsEmpty, contains('设置 → MCP 服务器'));
    });

    for (final locale in const [Locale('en'), Locale('zh')]) {
      final l10n = lookupAppLocalizations(locale);
      final lc = locale.languageCode;

      testWidgets('Skills, empty: says so, with New skill and Manage skills '
          'in the header ($lc)', (tester) async {
        await openInRouter(
          tester,
          (context) => showSkillsSheet(
            context,
            SkillsSheetConfig(
              choice: SkillChoice.none,
              hint: l10n.chatSkillsHint,
              onChanged: (_, _) {},
              onReset: () {},
            ),
          ),
          locale: locale,
        );
        expect(find.text(l10n.chatSkillsEmpty), findsOneWidget);
        // Nothing to search: no search field (owner, 2026-11-16).
        expect(find.byType(TextField), findsNothing);
        expect(findTooltip(l10n.skillNew), findsOneWidget);
        expect(findTooltip(l10n.chatSkillsManage), findsOneWidget);
        // New skill first, as the agent picker's New agent before its
        // Settings button.
        expect(
          tester.getCenter(findTooltip(l10n.skillNew)).dx,
          lessThan(tester.getCenter(findTooltip(l10n.chatSkillsManage)).dx),
        );
      });

      testWidgets('MCP servers, none added: the built-in ones, with Add '
          'server and Manage MCP servers in the header ($lc)', (tester) async {
        await openInRouter(
          tester,
          (context) => showMcpToolsSheet(
            context,
            selected: const {},
            incognito: false,
            onChanged: (_, _) {},
          ),
          locale: locale,
        );
        // Context7 and GitHub are built in (owner, 2026-11-21): never
        // empty, so the search shows.
        expect(find.text(l10n.mcpChatToolsEmpty), findsNothing);
        expect(find.text('Context7'), findsOneWidget);
        expect(find.text('GitHub'), findsOneWidget);
        expect(find.byType(TextField), findsOneWidget);
        expect(findTooltip(l10n.mcpSettingsAdd), findsOneWidget);
        expect(findTooltip(l10n.mcpChatManageServers), findsOneWidget);
        expect(
          tester.getCenter(findTooltip(l10n.mcpSettingsAdd)).dx,
          lessThan(tester.getCenter(findTooltip(l10n.mcpChatManageServers)).dx),
        );
      });
    }

    testWidgets('Skills: New skill opens the editor over the sheet, and the '
        'skill saved there is turned on in it', (tester) async {
      final changes = <(String, bool)>[];
      await openInRouter(
        tester,
        (context) => showSkillsSheet(
          context,
          SkillsSheetConfig(
            choice: SkillChoice.none,
            hint: _en.chatSkillsHint,
            onChanged: (id, on) => changes.add((id, on)),
            onReset: () {},
          ),
        ),
      );
      await tester.tap(findTooltip(_en.skillNew));
      await tester.pumpAndSettle();
      expect(find.byType(SkillEditorScreen), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, 'Plain words');
      await tester.runAsync(() async {
        await tester.tap(find.text(_en.actionSave));
        await pumpEventQueue();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(find.byType(SkillEditorScreen), findsNothing);
      expect(find.byType(SkillsSheet), findsOneWidget);
      final saved = c.read(agentLibraryProvider).skills.single;
      expect(saved.name, 'Plain words');
      expect(changes, [(saved.id, true)]);
      expect(find.text(_en.chatSkillsEmpty), findsNothing);
      // With a skill, the search field is back.
      expect(find.text(_en.commonSearch), findsOneWidget);
      final row = _rowOf('Plain words');
      expect(
        tester
            .widget<Switch>(
              find.descendant(of: row, matching: find.byType(Switch)),
            )
            .value,
        isTrue,
      );
    });

    testWidgets('Skills: Manage skills opens Settings › Skills', (
      tester,
    ) async {
      final router = await openInRouter(
        tester,
        (context) => showSkillsSheet(
          context,
          SkillsSheetConfig(
            choice: SkillChoice.none,
            hint: _en.chatSkillsHint,
            onChanged: (_, _) {},
            onReset: () {},
          ),
        ),
      );
      await tester.tap(findTooltip(_en.chatSkillsManage));
      await tester.pumpAndSettle();
      expect(find.byType(SkillsSheet), findsNothing);
      expect(location(router), '/settings/skills');
    });

    for (final (tooltip, path) in [
      (_en.mcpSettingsAdd, '/settings/mcp/add'),
      (_en.mcpChatManageServers, '/settings/mcp'),
    ]) {
      testWidgets('MCP servers: "$tooltip" closes the sheet and opens $path', (
        tester,
      ) async {
        final router = await openInRouter(
          tester,
          (context) => showMcpToolsSheet(
            context,
            selected: const {},
            incognito: false,
            onChanged: (_, _) {},
          ),
        );
        await tester.tap(findTooltip(tooltip));
        await tester.pumpAndSettle();
        expect(find.byType(McpToolsSheet), findsNothing);
        expect(location(router), path);
        expect(find.text('page $path'), findsOneWidget);
      });
    }

    testWidgets('MCP servers: with a server on, the search field shows', (
      tester,
    ) async {
      await c
          .read(mcpServerRepoProvider)
          .upsert(
            McpServerConfig(
              id: 'docs',
              title: 'Docs',
              url: 'https://docs.example.com/mcp',
              createdAt: DateTime(2026),
            ),
          );
      await openInRouter(
        tester,
        (context) => showMcpToolsSheet(
          context,
          selected: const {},
          incognito: false,
          onChanged: (_, _) {},
        ),
      );
      expect(find.text(_en.commonSearch), findsOneWidget);
      expect(find.text('Docs'), findsOneWidget);
    });

    for (final (label, saves) in const [
      ('save server', true),
      ('leave', false),
    ]) {
      testWidgets('MCP servers: Add server, then "$label" on its page: '
          '${saves ? 'the saved server is turned on' : 'nothing changes'}', (
        tester,
      ) async {
        final changes = <(String, bool)>[];
        await openInRouter(
          tester,
          (context) => showMcpToolsSheet(
            context,
            selected: const {},
            incognito: false,
            onChanged: (id, on) => changes.add((id, on)),
          ),
        );
        await tester.tap(findTooltip(_en.mcpSettingsAdd));
        await tester.pumpAndSettle();
        expect(find.text('page /settings/mcp/add'), findsOneWidget);
        await addPageTap(tester, label);
        expect(find.text('page /settings/mcp/add'), findsNothing);
        expect(changes, saves ? [('docs', true)] : isEmpty);
        final stored = await tester.runAsync(
          () => c.read(mcpServerRepoProvider).all(),
        );
        expect(stored!.map((s) => s.id), saves ? ['docs'] : isEmpty);
      });
    }

    testWidgets('Chat: a server added from its MCP servers sheet comes back '
        'on for the chat, its row and cell reading 1', (tester) async {
      c.read(chatControllerProvider.notifier).setModel('p1/m1');
      await openInRouter(tester, (_) async {}, home: const ChatScreen());
      await tester.tap(find.byType(FoldedCapabilityButton));
      await tester.pumpAndSettle();
      await tester.tap(_rowOf(_en.mcpChatTools));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(find.byType(McpToolsSheet), findsOneWidget);
      await tester.tap(findTooltip(_en.mcpSettingsAdd));
      await tester.pumpAndSettle();
      await addPageTap(tester, 'save server');
      expect(c.read(chatControllerProvider).mcpServerIds, contains('docs'));
      // The options dropdown reopened over the chat, as after the sheet.
      expect(
        find.descendant(
          of: _rowOf(_en.mcpChatTools),
          matching: find.text(_en.mcpChatToolsOn(1)),
        ),
        findsOneWidget,
      );
    });
  });
}
