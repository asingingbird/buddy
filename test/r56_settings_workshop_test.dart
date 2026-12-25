import 'dart:async';
import 'dart:convert';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/nav_rail_button.dart';
import 'package:buddy/app/nav_registry.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/skill_choice.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agent_chat_extras.dart';
import 'package:buddy/features/agents/agent_picker.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/features/agents/skills_screen.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/agents/workshop/workshop_tab.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/chat/chat_skills.dart';
import 'package:buddy/features/settings/settings_screen.dart';
import 'package:buddy/features/tools/tool_hub_return.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/nav/nav_config_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/speed_dial.dart';
import 'support/tooltip_finder.dart';

/// Owner, 2026-11-14: Agents and Skills are separate Settings sections, in
/// the order Agents | Skills | MCP servers, above Web search; the Workshop is
/// a tool of its own, like Chat and Draw (AGENT_DESIGN §5.1, §7.1).
class _Llm implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    yield const TextDelta('ok');
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _en = lookupAppLocalizations(const Locale('en'));
final _zh = lookupAppLocalizations(const Locale('zh'));

void main() {
  // The fonts a phone draws with, so the bar fits as it does on one.
  setUpAll(loadRealFonts);

  /// The whole app, with a tool-capable model, an agent with a skill and a
  /// Workshop session on it; [storedBar] is a bar saved before the Workshop
  /// existed.
  Future<ProviderContainer> pumpApp(
    WidgetTester tester, {
    Map<String, Object?>? storedBar,
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    FlutterSecureStorage.setMockInitialValues({'k1': 'sk-test'});
    final c = await tester.runAsync(() async {
      final db = await returningUserDatabase();
      addTearDown(db.close);
      final repo = ProviderRepo(db);
      await repo.upsertProvider(
        const ent.Provider(
          id: 'p1',
          name: 'Test',
          kind: ProviderKind.openai,
          baseUrl: 'https://example.test',
          extraHeaders: {},
          keyRef: 'k1',
          enabled: true,
        ),
      );
      await repo.upsertModel(
        const ent.Model(
          id: 'm1',
          providerId: 'p1',
          apiName: 'gpt-test',
          displayName: 'GPT Test',
          caps: ent.ModelCapabilities(tools: true),
          tagIds: [],
        ),
      );
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providerRepoProvider.overrideWithValue(repo),
          llmServiceProvider.overrideWithValue(_Llm()),
        ],
      );
      addTearDown(c.dispose);
      if (storedBar != null) {
        await c
            .read(settingsRepoProvider)
            .setString('nav.bar.config', jsonEncode(storedBar));
      }
      final loader = c.read(agentLoaderProvider);
      await loader.saveSkill(
        const Skill(id: 's1', name: 'Cite sources', instructions: 'Cite.'),
      );
      await loader.saveAgent(
        const Agent(
          id: 'a1',
          name: 'Researcher',
          surface: AgentSurface.chat,
          modelRef: 'p1/m1',
          skillIds: ['s1'],
        ),
      );
      final sessions = c.read(sessionRepoProvider);
      await sessions.upsertSession(
        const SessionRow(
          id: 'w1',
          kind: SessionKind.workshop,
          title: 'Cite better',
          defaultModelRef: 'p1/m1',
          target: '{"type":"agent","id":"a1"}',
          createdAt: 1,
          updatedAt: 1,
        ),
      );
      await sessions.insertMessage(
        const StoredMessage(
          id: 'w1_1',
          sessionId: 'w1',
          createdAt: 1,
          message: Message(
            role: Role.user,
            parts: [TextPart('Make it cite sources.')],
          ),
        ),
      );
      await c.read(agentRegistryProvider.notifier).refresh();
      return c;
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(container: c!, child: const BuddyApp()),
    );
    await settle(tester);
    return c;
  }

  Future<void> go(WidgetTester tester, ProviderContainer c, String to) async {
    c.read(routerProvider).go(to);
    await settle(tester);
  }

  /// The path of the page on top: a page pushed over the bar, or the tab.
  String location(ProviderContainer c) => c.read(routerProvider).state.uri.path;

  /// The bar's button for [id].
  Finder barButton(String id) =>
      find.byWidgetPredicate((w) => w is NavRailButton && w.item.id == id);

  Finder workingOn(String name) => find.text(_en.workshopWorkingOn(name));

  testWidgets('Settings lists Agents, Skills and MCP servers, in that order, '
      'above Web search', (tester) async {
    final c = await pumpApp(tester);
    await go(tester, c, '/settings');
    // Read down the whole list: with every row 72 px or more (owner,
    // 2026-11-27, SET-51.17 A) the last ones are built only once scrolled
    // to.
    final titles = <String?>[];
    final list = find.descendant(
      of: find.byType(SettingsScreen),
      matching: find.byType(ListView),
    );
    for (var i = 0; i < 10 && !titles.contains(_en.settingsAbout); i++) {
      if (i > 0) {
        await tester.drag(list, const Offset(0, -300));
        await settle(tester);
      }
      for (final tile in tester.widgetList<ListTile>(
        find.descendant(
          of: find.byType(SettingsScreen),
          matching: find.byType(ListTile),
        ),
      )) {
        final title = (tile.title! as Text).data;
        if (!titles.contains(title)) titles.add(title);
      }
    }
    // Notifications is second, under General (owner, 2026-11-15,
    // REG-263.21 B); Network right after Web access (owner, 2026-11-26).
    expect(titles.take(11), [
      _en.generalTitle,
      _en.settingsNotifications,
      _en.settingsProviders,
      _en.settingsVoice,
      _en.agentsTitle,
      _en.agentsTabSkills,
      _en.mcpSettingsTitle,
      _en.settingsWebSearch,
      _en.settingsNetwork,
      _en.settingsNavBar,
      _en.settingsBackup,
    ]);
    expect(titles.last, _en.settingsAbout);
  });

  testWidgets('Settings › Skills is the skill library: its editor saves, '
      'and Settings › Agents lists only agents', (tester) async {
    final c = await pumpApp(tester);
    await go(tester, c, '/settings');
    await tester.tap(find.text(_en.agentsTabSkills));
    await settle(tester);
    expect(find.byType(SkillsScreen), findsOneWidget);
    expect(location(c), SkillsScreen.route);
    expect(newButton(_en.skillNew), findsOneWidget);
    await tester.tap(find.text('Cite sources'));
    await settle(tester);
    expect(find.byType(SkillEditorScreen), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'Cite well');
    await tester.runAsync(() async {
      await tester.tap(find.text(_en.actionSave));
      await pumpEventQueue();
    });
    await settle(tester);
    expect(c.read(agentLibraryProvider).skill('s1')!.name, 'Cite well');
    expect(find.byType(SkillsScreen), findsOneWidget);
    expect(find.text('Cite well'), findsOneWidget);

    await tester.pageBack();
    await settle(tester);
    await tester.tap(find.text(_en.agentsTitle));
    await settle(tester);
    expect(find.byType(AgentsScreen), findsOneWidget);
    expect(find.text('Researcher'), findsOneWidget);
    expect(find.text('Cite well'), findsNothing);
    expect(find.byType(TabBar), findsNothing);
    expect(newButton(_en.agentNew), findsOneWidget);
  });

  testWidgets('every link to the skill library lands on Settings › Skills; '
      'the agent picker\'s on Settings › Agents', (tester) async {
    for (final l10n in [_en, _zh]) {
      expect(l10n.chatSkillsEmpty, isNot(contains('${l10n.agentsTitle} →')));
    }
    // Paths are written with → (DESIGN.md §3; owner, 2026-11-15, REG-263.23).
    expect(_en.chatSkillsEmpty, contains('Settings → Skills'));
    expect(_zh.chatSkillsEmpty, contains('设置 → 技能'));

    final c = await pumpApp(tester);
    final host = tester.element(find.byType(ChatScreen));
    unawaited(
      showSkillsSheet(
        host,
        SkillsSheetConfig(
          choice: SkillChoice.none,
          onChanged: (_, _) {},
          onReset: () {},
          hint: '',
        ),
      ),
    );
    await settle(tester);
    await tester.tap(findTooltip(_en.chatSkillsManage));
    await settle(tester);
    expect(find.byType(SkillsScreen), findsOneWidget);
    expect(location(c), SkillsScreen.route);

    await go(tester, c, '/');
    unawaited(
      showAgentPicker(
        tester.element(find.byType(ChatScreen)),
        surface: AgentSurface.chat,
        selectedId: null,
        onSelected: (_) {},
      ),
    );
    await settle(tester);
    await tester.tap(findTooltip(_en.agentsTitle));
    await settle(tester);
    expect(find.byType(AgentsScreen), findsOneWidget);
    expect(location(c), AgentsScreen.route);
  });

  testWidgets('the Workshop is a tool: under Tools on a new install, the '
      'phone bar staying Chat, Draw, Call, Tools, Settings; added to the bar '
      'its tab opens with the target chooser and keeps its state across tab '
      'switches', (tester) async {
    final workshop = navDestinationOf('workshop')!;
    expect(navRegistry.last, same(workshop));
    expect(workshop.route, '/workshop');
    expect(workshop.icon, AppIcons.workshop);
    expect(workshop.activeIcon, AppIcons.workshopSelected);
    expect(navLabelOf(_zh, workshop), '工坊');

    var c = await pumpApp(tester);
    expect(c.read(navConfigProvider).visible, [
      'chat',
      'draw',
      'call',
      'settings',
    ]);
    expect(c.read(navConfigProvider).hidden, contains('workshop'));
    // Owner, 2026-11-14: the five buttons of a 390 px phone stay APP-19.1's.
    expect(
      [
        for (final b in tester.widgetList<NavRailButton>(
          find.byType(NavRailButton),
        ))
          b.item.id,
      ],
      ['chat', 'draw', 'call', 'tools', 'settings'],
    );

    // Added in Settings › Navigation bar: a tab of its own.
    c = await pumpApp(
      tester,
      storedBar: {
        'visible': ['chat', 'draw', 'workshop', 'settings'],
        'hidden': ['call'],
      },
    );
    await tester.tap(barButton('workshop'));
    await settle(tester);
    expect(location(c), '/workshop');
    expect(find.byType(WorkshopTabScreen), findsOneWidget);
    expect(workingOn(_en.workshopNewAgent), findsOneWidget);
    // A tab root: History, no back arrow.
    expect(findTooltip(_en.chatHistory), findsOneWidget);
    expect(find.byType(BackButtonIcon), findsNothing);

    await tester.tap(findTooltip(_en.workshopChooseTarget));
    await settle(tester);
    expect(find.text(_en.workshopChooseTarget), findsOneWidget);
    expect(find.text(_en.workshopNewAgent), findsOneWidget);
    await tester.tap(find.text('Researcher'));
    await settle(tester);
    expect(workingOn('Researcher'), findsOneWidget);

    await tester.tap(barButton('chat'));
    await settle(tester);
    await tester.tap(barButton('workshop'));
    await settle(tester);
    expect(workingOn('Researcher'), findsOneWidget);

    // A saved session from History stays open across a switch too.
    await tester.tap(findTooltip(_en.chatHistory));
    await settle(tester);
    expect(find.text(_en.workshopSessions), findsOneWidget);
    await tester.tap(find.text('Cite better'));
    await settle(tester);
    expect(find.text('Make it cite sources.'), findsOneWidget);
    await go(tester, c, '/draw');
    await go(tester, c, '/workshop');
    expect(find.text('Make it cite sources.'), findsOneWidget);
    expect(c.read(workshopTabProvider).request.sessionId, 'w1');
  });

  // An agent row has no Edit with AI since the owner's request 33
  // (2026-11-16), nor in its ⋮ (MENU-1 A, 2026-11-19): the agent editor has
  // it. New agent → Describe it is the page's way into the Workshop.
  testWidgets('New agent → Describe it switches to the Workshop on a new '
      'agent, and Back returns to Settings › Agents', (tester) async {
    final c = await pumpApp(tester);
    await go(tester, c, '/settings');
    await tester.tap(find.text(_en.agentsTitle));
    await settle(tester);
    expect(find.text(_en.agentEditWithAi), findsNothing);
    await tester.tap(findTooltip(_en.moreActionsNamed('Researcher')));
    await settle(tester);
    expect(find.text(_en.agentEditWithAi), findsNothing);
    await tester.tap(findTooltip(_en.moreActionsNamed('Researcher')));
    await settle(tester);

    await chooseNew(tester, _en.agentNew, _en.agentNewInWorkshop);
    await settle(tester);
    expect(location(c), '/workshop');
    expect(find.byType(AgentsScreen), findsNothing);
    expect(workingOn(_en.workshopNewAgent), findsOneWidget);
    expect(find.byType(BackButtonIcon), findsOneWidget);

    await tester.tap(find.byType(BackButtonIcon));
    await settle(tester);
    expect(find.byType(AgentsScreen), findsOneWidget);
    expect(location(c), AgentsScreen.route);
    expect(c.read(workshopTabProvider).back, isNull);
  });

  testWidgets('Improve from this chat switches to the Workshop tab with the '
      'chat attached; Back returns to Chat', (tester) async {
    final c = await pumpApp(tester);
    openImproveFromChat(
      tester.element(find.byType(ChatScreen)),
      c.read(agentLibraryProvider).agent('a1')!,
      const [ChatMessage(id: 'm', role: Role.user, text: 'Hello')],
    );
    await settle(tester);
    expect(location(c), '/workshop');
    expect(workingOn('Researcher'), findsOneWidget);
    expect(find.textContaining('Chat from'), findsOneWidget);
    expect(find.byType(BackButtonIcon), findsNothing);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(location(c), '/');
  });

  testWidgets('an unsent message stays with the session it was typed in: '
      'Improve and New session start without it, reopening the session '
      'from History shows it again', (tester) async {
    final c = await pumpApp(tester);
    final box = find.descendant(
      of: find.byType(ChatInputBar),
      matching: find.byType(TextField),
    );
    String boxText() => tester.widget<TextField>(box).controller!.text;
    Future<void> openFromHistory(String title) async {
      await tester.tap(findTooltip(_en.chatHistory));
      await settle(tester);
      await tester.tap(find.text(title));
      await settle(tester);
    }

    await go(tester, c, '/workshop');
    await openFromHistory('Cite better');
    expect(find.text('Make it cite sources.'), findsOneWidget);
    await tester.enterText(box, 'half a thought');
    await settle(tester);

    // Improve from a chat: the tab starts afresh, on its own session.
    await go(tester, c, '/');
    openImproveFromChat(
      tester.element(find.byType(ChatScreen)),
      c.read(agentLibraryProvider).agent('a1')!,
      const [ChatMessage(id: 'm', role: Role.user, text: 'Hello')],
    );
    await settle(tester);
    expect(find.textContaining('Chat from'), findsOneWidget);
    expect(boxText(), isEmpty);
    await openFromHistory('Cite better');
    expect(find.text('Make it cite sources.'), findsOneWidget);
    expect(boxText(), 'half a thought');

    // New session, in place: the same.
    await tester.tap(findTooltip(_en.workshopNewSession).first);
    await settle(tester);
    expect(find.text('Make it cite sources.'), findsNothing);
    expect(boxText(), isEmpty);
    await openFromHistory('Cite better');
    expect(boxText(), 'half a thought');

    // Workshop from Settings › Agents' New starts afresh too (an agent row's
    // Edit with AI is gone since the owner's request 33, 2026-11-16).
    await go(tester, c, '/settings/agents');
    await chooseNew(tester, _en.agentNew, _en.agentNewInWorkshop);
    await settle(tester);
    expect(boxText(), isEmpty);
    await openFromHistory('Cite better');
    expect(boxText(), 'half a thought');
  });

  testWidgets('a bar saved before the Workshop gets it hidden, under Tools, '
      'where it opens as a page with its back arrow', (tester) async {
    final c = await pumpApp(
      tester,
      storedBar: {
        'visible': ['chat', 'draw', 'call', 'settings'],
        'hidden': [
          'translate',
          'ocr',
          'weather',
          'summarize',
          'dictionary',
          'convert',
        ],
      },
    );
    final bar = c.read(navConfigProvider);
    expect(bar.visible, ['chat', 'draw', 'call', 'settings']);
    expect(bar.hidden.last, 'workshop');
    await go(tester, c, hubToolLocation('workshop'));
    expect(find.byType(WorkshopTabScreen), findsOneWidget);
    expect(find.byType(ToolBackButton), findsOneWidget);
    expect(findTooltip(_en.chatHistory), findsOneWidget);
  });

  testWidgets('deep links: /workshop and /settings/skills', (tester) async {
    final c = await pumpApp(tester);
    await go(tester, c, '/workshop');
    expect(find.byType(WorkshopScreen), findsOneWidget);
    await go(tester, c, SkillsScreen.route);
    expect(find.byType(SkillsScreen), findsOneWidget);
    await go(tester, c, AgentsScreen.route);
    expect(find.byType(AgentsScreen), findsOneWidget);
  });
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(pumpEventQueue);
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pumpAndSettle();
}
