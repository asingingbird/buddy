import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:buddy/app/app.dart';
import 'package:buddy/app/nav_rail_button.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/skill_choice.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agent_avatar.dart';
import 'package:buddy/features/agents/agent_chat_extras.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_options_bar.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/chat/chat_skills.dart';
import 'package:buddy/features/chat/mcp_tool_widgets.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/tools/tools_hub_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:buddy/ui/widgets/history_drawer_page.dart';
import 'package:buddy/ui/widgets/more_actions_menu.dart';
import 'package:buddy/ui/widgets/whole_words_text.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// The fourteenth-review choices for the Workshop and the Skills sheet
/// (owner, 2026-11-15): UNC-308 B, UNC-286 A, UNC-287 C, REG-263.7 B, C67-4
/// A, REG-263.8 A, REG-263.9 A, REG-263.29 A and REG-263.32 A.
final _requests = <ChatTurnRequest>[];

class _Llm implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    _requests.add(req);
    yield const TextDelta('ok');
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _en = lookupAppLocalizations(const Locale('en'));
final _zh = lookupAppLocalizations(const Locale('zh'));

const _barWithWorkshop = {
  'visible': ['chat', 'draw', 'workshop', 'settings'],
  'hidden': ['call'],
};

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(pumpEventQueue);
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pumpAndSettle();
}

/// A tool-capable model on [c]'s database.
Future<void> _toolModel(ProviderContainer c) async {
  final providers = c.read(providerRepoProvider);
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
  await c.read(providersControllerProvider.future);
}

void main() {
  group('UNC-286: the deleted target agent\'s skills turn off', () {
    late AppDatabase db;
    late ProviderContainer c;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      await markWorkshopIntroSeen(db);
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(_Llm()),
        ],
      );
      await _toolModel(c);
      final repo = c.read(agentRepoProvider);
      for (final (i, id) in ['cite', 'plain', 'tables'].indexed) {
        await repo.upsertSkill(
          Skill(
            id: id,
            name: id,
            instructions: '$id body',
            createdAt: DateTime(2026, 1, i + 1),
          ),
        );
      }
      await c
          .read(agentLoaderProvider)
          .saveAgent(
            const Agent(
              id: 'researcher',
              name: 'Researcher',
              surface: AgentSurface.chat,
              skillIds: ['cite', 'plain'],
            ),
          );
      await c.read(agentRegistryProvider.notifier).refresh();
    });

    tearDown(() async {
      await pumpEventQueue();
      c.dispose();
      await db.close();
    });

    WorkshopController ctl() => c.read(workshopControllerProvider.notifier);
    WorkshopState st() => c.read(workshopControllerProvider);

    /// Deletes Researcher as Settings › Agents does: the skills turn off at
    /// once (the agent leaves the library), then its toast is answered.
    Future<void> deleteResearcher({required bool undo}) async {
      c.read(agentRegistryProvider.notifier).removeAgent('researcher');
      await pumpEventQueue();
      expect(st().skills.on, {'tables'}, reason: 'off during the Undo window');
      final toast = c.read(notificationServiceProvider.notifier).pendingToast!;
      if (undo) toast.action!.onPressed();
      toast.complete(
        undo ? ToastDismissReason.action : ToastDismissReason.dismissed,
      );
      await pumpEventQueue();
      await c.read(agentRegistryProvider.notifier).refresh();
      await pumpEventQueue();
    }

    test('the agent\'s skills turn off and are saved off; the user\'s own '
        'stay on and are still sent', () async {
      c.listen(workshopControllerProvider, (_, _) {});
      ctl()
        ..start(target: const WorkshopTarget('agent', 'researcher'))
        ..setSkill('tables', true);
      expect(st().skills.on, {'cite', 'plain', 'tables'});
      await ctl().send('Improve it');
      final id = st().sessionId!;

      await deleteResearcher(undo: false);
      expect(st().skills.on, {'tables'});
      expect(st().skills.fromAgent, isEmpty);

      _requests.clear();
      await ctl().send('Go on');
      final system = _requests.last.messages.first.text;
      expect(system, contains('tables body'));
      expect(system, isNot(contains('cite body')));

      ctl().start();
      await ctl().open(id);
      expect(st().skills.on, {'tables'}, reason: 'saved with the session');
    });

    test('Undo of the delete brings the agent back and its skills on '
        'again', () async {
      c.listen(workshopControllerProvider, (_, _) {});
      ctl()
        ..start(target: const WorkshopTarget('agent', 'researcher'))
        ..setSkill('tables', true);
      await pumpEventQueue();
      await deleteResearcher(undo: true);
      expect(c.read(agentLibraryProvider).agent('researcher'), isNotNull);
      expect(st().skills.on, {'cite', 'plain', 'tables'});
      expect(st().skills.fromAgent, {'cite', 'plain'});
    });

    /// Answers the pending delete's toast with Undo.
    Future<void> undo() async {
      final toast = c.read(notificationServiceProvider.notifier).pendingToast!;
      toast.action!.onPressed();
      toast.complete(ToastDismissReason.action);
      await pumpEventQueue();
      await c.read(agentRegistryProvider.notifier).refresh();
      await pumpEventQueue();
    }

    test('Undo restores the choice exactly: an agent skill turned off '
        'before the delete stays off', () async {
      c.listen(workshopControllerProvider, (_, _) {});
      ctl()
        ..start(target: const WorkshopTarget('agent', 'researcher'))
        ..setSkill('cite', false)
        ..setSkill('tables', true);
      await pumpEventQueue();
      await ctl().send('Improve it');
      final id = st().sessionId!;
      c.read(agentRegistryProvider.notifier).removeAgent('researcher');
      await pumpEventQueue();
      expect(st().skills.on, {'tables'});
      await undo();
      expect(st().skills.on, {'plain', 'tables'});
      expect(st().skills.fromAgent, {'plain'});
      ctl().start();
      await ctl().open(id);
      expect(st().skills.on, {'plain', 'tables'}, reason: 'saved as it was');
    });

    test('Undo while another session is open: the first session gets its '
        'agent\'s skills back when reopened', () async {
      c.listen(workshopControllerProvider, (_, _) {});
      ctl()
        ..start(target: const WorkshopTarget('agent', 'researcher'))
        ..setSkill('tables', true);
      await pumpEventQueue();
      await ctl().send('Improve it');
      final id = st().sessionId!;
      c.read(agentRegistryProvider.notifier).removeAgent('researcher');
      await pumpEventQueue();
      ctl().start();
      await ctl().open(id);
      expect(st().skills.on, {'tables'}, reason: 'off while it is deleted');
      ctl().start();
      await undo();
      await ctl().open(id);
      expect(st().skills.on, {'cite', 'plain', 'tables'});
      expect(st().skills.fromAgent, {'cite', 'plain'});
    });
  });

  group('the Skills sheet', () {
    late AppDatabase db;
    late ProviderContainer c;
    const researcher = Agent(
      id: 'researcher',
      name: 'Researcher',
      surface: AgentSurface.chat,
      skillIds: ['cite', 'plain'],
    );

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      await markWorkshopIntroSeen(db);
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          mcpChatServersProvider.overrideWith(
            (ref) async => [
              McpServerConfig(
                id: 'ctx',
                title: 'Context7',
                url: 'https://mcp.example.com/mcp',
                galleryId: null,
                toolPolicy: const {},
                createdAt: DateTime(2026),
              ),
            ],
          ),
        ],
      );
    });

    tearDown(() async {
      c.dispose();
      await db.close();
    });

    Future<void> seed(WidgetTester tester) => tester.runAsync(() async {
      final repo = c.read(agentRepoProvider);
      for (final (i, (id, name)) in [
        ('cite', 'Cite sources'),
        ('plain', 'Plain words'),
        ('tables', 'Tables'),
      ].indexed) {
        await repo.upsertSkill(
          Skill(
            id: id,
            name: name,
            description: 'About $name',
            instructions: '$name body',
            createdAt: DateTime(2026, 1, i + 1),
          ),
        );
      }
      await c.read(agentRegistryProvider.notifier).refresh();
    });

    Future<void> pumpSheet(
      WidgetTester tester,
      Widget sheet, {
      Locale locale = const Locale('en'),
    }) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: l10nHost(
            sheet,
            scaffold: true,
            locale: locale,
            theme: AppTheme.light(),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    SkillsSheet skills({SkillChoice? choice, VoidCallback? onReset}) =>
        SkillsSheet(
          config: SkillsSheetConfig(
            agent: researcher,
            choice: choice ?? SkillChoice.none.withAgent(researcher.skillIds),
            hint: 'hint',
            onChanged: (_, _) {},
            onReset: onReset ?? () {},
          ),
        );

    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('C67-4: skill names start where MCP server names do '
          '(${locale.languageCode})', (tester) async {
        await seed(tester);
        await pumpSheet(
          tester,
          McpToolsSheet(
            selected: const {},
            incognito: false,
            onChanged: (_, _) {},
          ),
          locale: locale,
        );
        final server = tester.getTopLeft(find.text('Context7')).dx;
        await pumpSheet(tester, skills(), locale: locale);
        expect(tester.getTopLeft(find.text('Cite sources')).dx, server);
        expect(tester.getTopLeft(find.text('Tables')).dx, server);
        // The pictures keep their 28 px.
        expect(
          tester.getSize(
            find.descendant(
              of: find.ancestor(
                of: find.text('Tables'),
                matching: find.byType(ListTile),
              ),
              matching: find.byType(AgentAvatar),
            ),
          ),
          const Size(28, 28),
        );
      });
    }

    testWidgets('REG-263.7: turning one of the agent\'s skills off moves '
        'nothing; Reset to agent is a header icon button', (tester) async {
      await seed(tester);
      var resets = 0;
      await pumpSheet(tester, skills(onReset: () => resets++));
      final reset = find.descendant(
        of: find.byType(AppPickerHeader),
        matching: findTooltip(_en.agentResetToAgent),
      );
      expect(reset, findsNothing, reason: 'all the agent\'s skills are on');
      final cite = tester.getTopLeft(find.text('Cite sources'));
      final tables = tester.getTopLeft(find.text('Tables'));

      await tester.tap(find.text('Plain words'));
      await tester.pumpAndSettle();
      expect(reset, findsOneWidget);
      expect(
        find.text(_en.agentResetToAgent),
        findsNothing,
        reason: 'no words',
      );
      expect(tester.getTopLeft(find.text('Cite sources')), cite);
      expect(tester.getTopLeft(find.text('Tables')), tables);
      // Before Manage skills, on the title line.
      expect(
        tester.getCenter(reset).dx,
        lessThan(tester.getCenter(findTooltip(_en.chatSkillsManage)).dx),
      );
      expect(
        tester.getCenter(reset).dy,
        tester.getCenter(findTooltip(_en.chatSkillsManage)).dy,
      );

      await tester.tap(reset);
      await tester.pumpAndSettle();
      expect(resets, 1);
      expect(reset, findsNothing);
      expect(
        tester
            .widget<AppSwitch>(
              find.descendant(
                of: find.ancestor(
                  of: find.text('Plain words'),
                  matching: find.byType(ListTile),
                ),
                matching: find.byType(AppSwitch),
              ),
            )
            .value,
        isTrue,
      );
      expect(tester.getTopLeft(find.text('Tables')), tables);
    });
  });

  // The two Skills strings name Draw too (owner, 2026-11-16, REG-267
  // line 16 A).
  test('REG-263.32, REG-263.23 and REG-267.16: the Skills strings name '
      'chats and Draw, and the path is written with →', () {
    expect(_en.skillsSubtitle, 'Know-how for chats, drawings and agents');
    expect(_zh.skillsSubtitle, '用于对话、画图和智能体的专业知识');
    expect(
      _en.skillsEmpty,
      'No skills yet. A skill is know-how you write once and turn on in a '
      'chat or in Draw, or add to an agent.',
    );
    expect(_zh.skillsEmpty, '还没有技能。技能是写一次即可在对话或画图中开启、或者添加到智能体的专业知识。');
    expect(
      _en.chatSkillsEmpty,
      'Your skill library is empty. Add a skill under Settings → Skills.',
    );
    expect(_zh.chatSkillsEmpty, '技能库还是空的。可在“设置 → 技能”中添加技能。');
  });

  group('the Workshop in the app', () {
    setUpAll(loadRealFonts);

    /// The whole app at 390×844, with a tool-capable model and an agent.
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
        await c
            .read(agentLoaderProvider)
            .saveAgent(
              const Agent(
                id: 'a1',
                name: 'Researcher',
                description: 'Finds and cites sources',
                surface: AgentSurface.chat,
                modelRef: 'p1/m1',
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

    Finder barButton(String id) =>
        find.byWidgetPredicate((w) => w is NavRailButton && w.item.id == id);

    Finder workingOn(String name) => find.text(_en.workshopWorkingOn(name));

    /// The Workshop screen's own scope (it overrides the controller).
    ProviderContainer scopeOf(WidgetTester tester) => ProviderScope.containerOf(
      tester.element(
        find
            .descendant(
              of: find.byType(WorkshopScreen),
              matching: find.byType(Scaffold),
            )
            .first,
      ),
      listen: false,
    );

    WorkshopController ctlOf(WidgetTester tester) =>
        scopeOf(tester).read(workshopControllerProvider.notifier);

    WorkshopState stateOf(WidgetTester tester) =>
        scopeOf(tester).read(workshopControllerProvider);

    Future<void> openChooser(WidgetTester tester) async {
      await tester.tap(findTooltip(_en.workshopChooseTarget));
      await settle(tester);
    }

    /// The chooser's row for [name].
    Finder row(String name) => find.ancestor(
      of: find.text(name).last,
      matching: find.byType(ListTile),
    );

    Color? colourOf(WidgetTester tester, Finder text) =>
        tester.renderObject<RenderParagraph>(text).text.style?.color;

    testWidgets('UNC-308: after Improve, re-picking the agent already marked '
        'keeps the attached chat, and the request carries it', (tester) async {
      final c = await pumpApp(tester);
      openImproveFromChat(
        tester.element(find.byType(ChatScreen)),
        c.read(agentLibraryProvider).agent('a1')!,
        const [ChatMessage(id: 'u', role: Role.user, text: 'Evidence 4711')],
      );
      await settle(tester);
      expect(find.textContaining('Chat from'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, 'Typed words');
      await settle(tester);

      await openChooser(tester);
      await tester.tap(find.text('Researcher').last);
      await settle(tester);
      expect(find.text(_en.workshopChooseTarget), findsNothing);
      expect(workingOn('Researcher'), findsOneWidget);
      expect(find.textContaining('Chat from'), findsOneWidget);
      expect(find.text('Typed words'), findsOneWidget);

      _requests.clear();
      await tester.runAsync(() => ctlOf(tester).send('Fix the agent'));
      await settle(tester);
      final r = _requests.firstWhere((q) => q.extraTools.isNotEmpty);
      expect(
        r.messages.map((m) => m.text).join('\n'),
        contains('Evidence 4711'),
      );
      final sent = stateOf(tester);
      expect(sent.sessionId, isNotNull);

      // Re-picked once the conversation has begun: still the same session.
      await openChooser(tester);
      await tester.tap(find.text('Researcher').last);
      await settle(tester);
      expect(stateOf(tester).sessionId, sent.sessionId);
      expect(find.text('Fix the agent'), findsOneWidget);

      // Any other row starts a new session, as before.
      await openChooser(tester);
      await tester.tap(find.text(_en.workshopNewAgent).last);
      await settle(tester);
      expect(stateOf(tester).sessionId, isNull);
      expect(workingOn(_en.workshopNewAgent), findsOneWidget);
    });

    testWidgets('REG-263.8: the chooser marks the choice with a primary tick '
        'and keeps the text colours; every name starts at one place', (
      tester,
    ) async {
      final c = await pumpApp(tester, storedBar: _barWithWorkshop);
      await go(tester, c, '/workshop');
      await openChooser(tester);
      final theme = Theme.of(tester.element(row('Researcher')));
      final cs = theme.colorScheme;
      final ink = theme.listTileTheme.titleTextStyle?.color ?? cs.onSurface;
      Finder tick(String name) => find.descendant(
        of: row(name),
        matching: find.byIcon(AppIcons.statusCheck),
      );

      expect(tick(_en.workshopNewAgent), findsOneWidget);
      expect(tick('Researcher'), findsNothing);
      expect(tester.widget<Icon>(tick(_en.workshopNewAgent)).color, cs.primary);
      expect(
        tester.getTopRight(tick(_en.workshopNewAgent)).dx,
        tester.getTopRight(row(_en.workshopNewAgent)).dx - 16,
      );
      expect(colourOf(tester, find.text(_en.workshopNewAgent).last), ink);
      expect(
        tester
            .widget<Icon>(
              find.descendant(
                of: row(_en.workshopNewAgent),
                matching: find.byIcon(AppIcons.add),
              ),
            )
            .color,
        cs.primary,
      );
      expect(
        tester.getTopLeft(find.text(_en.workshopNewAgent).last).dx,
        tester.getTopLeft(find.text('Researcher').last).dx,
      );
      expect(tester.getTopLeft(find.text('Researcher').last).dx, 68);
      expect(tester.getSize(row(_en.workshopNewAgent)).height, 56);

      await tester.tap(find.text('Researcher').last);
      await settle(tester);
      await openChooser(tester);
      expect(tick('Researcher'), findsOneWidget);
      expect(tick(_en.workshopNewAgent), findsNothing);
      expect(colourOf(tester, find.text('Researcher').last), ink);
      expect(
        colourOf(tester, find.text('Finds and cites sources').last),
        isNot(cs.primary),
      );
      expect(
        tester
            .getSemantics(row('Researcher'))
            .getSemanticsData()
            .flagsCollection
            .isSelected,
        ui.Tristate.isTrue,
      );
    });

    testWidgets('REG-263.9: the Working on words sit on the centre line', (
      tester,
    ) async {
      final c = await pumpApp(tester, storedBar: _barWithWorkshop);
      await go(tester, c, '/workshop');
      final words = find.textContaining(_en.workshopWorkingOn(''));
      expect(tester.getCenter(words).dx, closeTo(195, 0.5));
      final button = find.ancestor(of: words, matching: find.byType(InkWell));
      expect(tester.getCenter(button.first).dx, closeTo(195, 0.5));
    });

    testWidgets('REG-263.29: the open session in History has the wash and '
        'the rows\' own colours', (tester) async {
      final handle = tester.ensureSemantics();
      final c = await pumpApp(tester, storedBar: _barWithWorkshop);
      await go(tester, c, '/workshop');
      await tester.runAsync(() => ctlOf(tester).send('Make me a coach'));
      await settle(tester);
      await tester.tap(findTooltip(_en.chatHistory));
      await settle(tester);
      // REG-284.10 / XC-61.7 replace ListTile with the shared History row
      // shape; keep checking its actual wash, text/icon ink and selection.
      final row = find.descendant(
        of: find.byType(Drawer),
        matching: find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.selected == true,
        ),
      );
      expect(row, findsOneWidget);
      final theme = Theme.of(tester.element(row));
      final cs = theme.colorScheme;
      final box = tester.widget<Container>(
        find.descendant(of: row, matching: find.byType(Container)).first,
      );
      expect(
        (box.decoration! as BoxDecoration).color,
        cs.primary.withValues(alpha: 0.12),
      );
      Color? colourIn(Finder part) => colourOf(
        tester,
        find.descendant(of: part, matching: find.byType(RichText)).first,
      );
      final title = find
          .descendant(of: row, matching: find.byType(WholeWordsText))
          .first;
      final detail = find.descendant(
        of: row,
        matching: find.byType(HistoryDetailLine),
      );
      final menu = find.descendant(
        of: row,
        matching: find.byType(MoreActionsMenu),
      );
      expect(
        colourIn(title),
        theme.listTileTheme.titleTextStyle?.color ?? cs.onSurface,
      );
      expect(tester.widget<HistoryDetailLine>(detail).onWash, isTrue);
      final detailText = find.descendant(
        of: detail,
        matching: find.byType(RichText),
      );
      expect(detailText, findsWidgets);
      for (final text in detailText.evaluate()) {
        expect(
          colourOf(tester, find.byElementPredicate((e) => e == text)),
          isNot(cs.primary),
        );
      }
      expect(colourIn(menu), isNot(cs.primary), reason: 'the ⋮');
      expect(
        tester.getSemantics(row).getSemanticsData().flagsCollection.isSelected,
        ui.Tristate.isTrue,
      );
      handle.dispose();
    });

    testWidgets('UNC-287: the Workshop is the handyman in the bar, Tools and '
        'the agent editor; Scribe keeps the sparkle', (tester) async {
      final c = await pumpApp(tester, storedBar: _barWithWorkshop);
      expect(
        find.descendant(
          of: barButton('workshop'),
          matching: find.byIcon(Icons.handyman_outlined),
        ),
        findsOneWidget,
      );
      await go(tester, c, '/workshop');
      expect(
        find.descendant(
          of: barButton('workshop'),
          matching: find.byIcon(Icons.handyman),
        ),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.auto_awesome), findsNothing);
      expect(find.byIcon(Icons.auto_awesome_outlined), findsNothing);

      unawaited(
        Navigator.of(tester.element(find.byType(WorkshopScreen))).push(
          MaterialPageRoute<Object>(
            builder: (_) => AgentEditorScreen(
              agent: c.read(agentLibraryProvider).agent('a1'),
            ),
          ),
        ),
      );
      await settle(tester);
      expect(
        find.descendant(
          of: find.byType(AgentEditorScreen),
          matching: find.byIcon(Icons.handyman_outlined),
        ),
        findsOneWidget,
      );
      await tester.pageBack();
      await settle(tester);

      // Scribe's action buttons show their icon where there is room.
      tester.view.physicalSize = const Size(1280, 800);
      await go(tester, c, '/summarize');
      expect(find.byIcon(Icons.auto_awesome), findsWidgets);
    });

    group('owner 2026-11-15: on a short window a new session opens at the '
        'top, the tabs row whole; a saved one at its latest reply and the '
        'box', () {
      /// The Conversation/Changes row (the page's top since the options bar
      /// moved into the top bar, as Chat's; owner, 2026-11-16) is below the
      /// top bar and in the window, and a tap at its centre reaches it.
      void expectBarShown(WidgetTester tester) {
        expect(
          find.ancestor(
            of: find.byType(WorkshopOptionsBar),
            matching: find.byType(AppBar),
          ),
          findsOneWidget,
        );
        final bar = find.byType(SegmentedButton<bool>);
        expect(bar, findsOneWidget);
        final rect = tester.getRect(bar);
        final title = tester.getRect(find.byType(AppBar).first);
        expect(rect.top, greaterThanOrEqualTo(title.bottom - 0.01));
        expect(rect.bottom, lessThanOrEqualTo(320.01));
        final hit = tester.hitTestOnBinding(rect.center);
        final box = tester.renderObject(bar);
        expect(hit.path.any((e) => identical(e.target, box)), isTrue);
      }

      // 320 px tall: with the options and model bars in the top bar (owner,
      // 2026-11-16) an 844×390 window has room for the row, three lines and
      // the box, so the one page starts at a lower window.
      void phoneOnItsSide(WidgetTester tester) =>
          tester.view.physicalSize = const Size(844, 320);

      /// The Workshop's message box and its field, shown or below the window
      /// (Chat's stays in the tree behind it).
      final box = find.descendant(
        of: find.byType(WorkshopScreen),
        matching: find.byType(ChatInputBar, skipOffstage: false),
        skipOffstage: false,
      );
      final field = find.descendant(
        of: box,
        matching: find.byType(TextField, skipOffstage: false),
        skipOffstage: false,
      );

      /// The page at its end, as before this round: the box at the window's
      /// foot, the tabs row scrolled away above (scroll up to reach it).
      void expectAtBox(WidgetTester tester) {
        expect(find.byType(SegmentedButton<bool>), findsNothing);
        expect(
          find.byType(SegmentedButton<bool>, skipOffstage: false),
          findsWidgets,
        );
        expect(tester.getRect(box).bottom, moreOrLessEquals(320));
      }

      /// Two requests sent, each answered.
      Future<void> converse(WidgetTester tester) async {
        for (final request in ['First request', 'Second request']) {
          await tester.runAsync(() => ctlOf(tester).send(request));
          await settle(tester);
        }
      }

      testWidgets('a new session', (tester) async {
        final c = await pumpApp(tester, storedBar: _barWithWorkshop);
        phoneOnItsSide(tester);
        await go(tester, c, '/workshop');
        expectBarShown(tester);
      });

      testWidgets('a session opened from History opens at its latest reply '
          'and the box, as before', (tester) async {
        final c = await pumpApp(tester, storedBar: _barWithWorkshop);
        phoneOnItsSide(tester);
        await go(tester, c, '/workshop');
        await converse(tester);
        await tester.runAsync(() async => ctlOf(tester).start());
        await settle(tester);
        await tester.tap(findTooltip(_en.chatHistory));
        await settle(tester);
        await tester.tap(
          find
              .ancestor(
                of: find.descendant(
                  of: find.byType(Drawer),
                  matching: find.byType(MoreActionsMenu),
                ),
                matching: find.byType(InkWell),
              )
              .last,
        );
        await settle(tester);
        expect(stateOf(tester).messages, hasLength(4), reason: 'reopened');
        expectAtBox(tester);
      });

      testWidgets('a new session opens at the top after the window turns', (
        tester,
      ) async {
        final c = await pumpApp(tester, storedBar: _barWithWorkshop);
        await go(tester, c, '/workshop');
        // A tall window has room: nothing scrolls, the row under the top bar.
        expect(
          tester.getRect(find.byType(SegmentedButton<bool>)).top,
          greaterThanOrEqualTo(
            tester.getRect(find.byType(AppBar).first).bottom,
          ),
        );
        phoneOnItsSide(tester);
        await settle(tester);
        expectBarShown(tester);
      });

      testWidgets('a session with replies stays at its latest reply and the '
          'box after the window turns, as before', (tester) async {
        final c = await pumpApp(tester, storedBar: _barWithWorkshop);
        await go(tester, c, '/workshop');
        await converse(tester);
        phoneOnItsSide(tester);
        await settle(tester);
        expectAtBox(tester);
      });

      /// Drags the page by [dy] from its left edge (beside the rail), clear
      /// of the box.
      Future<void> dragPage(WidgetTester tester, double dy) async {
        final page = tester.getRect(find.byType(WorkshopScreen));
        await tester.dragFrom(Offset(page.left + 4, 200), Offset(0, dy));
        await settle(tester);
      }

      /// From the page's top, as it opens: the box is not whole in the
      /// window. A tap on its field, scrolled partly into view, shows the box
      /// whole; back at the page's top with the field still focused (a
      /// hardware keyboard), a key typed in it shows the box whole again:
      /// nothing is typed into a box out of view.
      Future<void> expectTypingShowsBox(WidgetTester tester) async {
        expectBarShown(tester);
        expect(tester.getRect(box).bottom, greaterThan(320.5));
        for (var i = 0; i < 40 && tester.getRect(field).top > 320 - 12; i++) {
          final top = tester.getRect(field).top;
          await dragPage(tester, -(top - 290).clamp(40.0, 120.0));
        }
        final rect = tester.getRect(field);
        expect(rect.top, lessThan(320));
        expect(tester.getRect(box).bottom, greaterThan(320.5));
        await tester.tapAt(Offset(rect.center.dx, (rect.top + 320) / 2));
        await settle(tester);
        final focus = tester.widget<TextField>(field).focusNode!;
        expect(focus.hasFocus, isTrue);
        expect(tester.getRect(box).bottom, moreOrLessEquals(320));
        // Back to the top with a mouse wheel, which leaves the focus where it
        // is (a touch outside the box would take it away).
        final page = tester.getRect(find.byType(WorkshopScreen));
        for (var i = 0; i < 20; i++) {
          await tester.sendEventToBinding(
            PointerScrollEvent(
              position: Offset(page.left + 4, 200),
              scrollDelta: const Offset(0, -200),
            ),
          );
          await settle(tester);
        }
        expectBarShown(tester);
        expect(tester.getRect(box).bottom, greaterThan(320.5));
        expect(focus.hasFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        await settle(tester);
        expect(tester.getRect(box).bottom, moreOrLessEquals(320));
      }

      testWidgets('a new session: tapping the box or typing in it shows it '
          'whole', (tester) async {
        final c = await pumpApp(tester, storedBar: _barWithWorkshop);
        phoneOnItsSide(tester);
        await go(tester, c, '/workshop');
        await expectTypingShowsBox(tester);
      });
    });

    testWidgets('UNC-287: the Workshop\'s Tools tile is the handyman', (
      tester,
    ) async {
      await pumpApp(tester);
      await tester.tap(barButton('tools'));
      await settle(tester);
      // A tile draws its tool's filled glyph.
      final tile = find.byIcon(Icons.handyman);
      await tester.scrollUntilVisible(
        tile,
        200,
        scrollable: find
            .descendant(
              of: find.byType(ToolsHubScreen),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(tile, findsOneWidget);
      expect(find.byIcon(Icons.auto_awesome), findsNothing);
    });
  });
}
