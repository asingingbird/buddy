// Round 83: the owner's REG-270 answer (A, 2026-11-18). Test this agent
// closes its own editor as before (asking "Save changes?" for its own
// unsaved edits), then, where the chat's `go` would close the pages under it
// (the router's own navigator), goes back through each as Back would: an
// editor there with unsaved changes asks its own "Save changes?" over its
// own page; Save saves it, Discard drops its changes, and tapping outside
// stops there, on that editor, with no chat opened. Then the new chat opens.
// A tab's pages, which `go` keeps, stay as they were (the coordinator's
// ruling).
// On the router test/r82_agents_editor_test.dart uses: Chat ('/') and Draw
// pages that only say which they are, and '/start' that opens the first
// page.
import 'dart:async';
import 'dart:convert';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

class _Background implements StreamBackgroundCoordinator {
  final timeOut = StreamController<void>.broadcast(sync: true);
  @override
  Stream<void> get expired => timeOut.stream;
  @override
  Stream<void> get backgrounded => const Stream.empty();
  @override
  Future<void> updateActiveStreams(
    StreamSource source,
    int activeStreams,
  ) async {}
  @override
  Future<void> dispose() => timeOut.close();
}

/// The Workshop's helper: proposes Coach's instructions as "Be patient.",
/// reading Coach's version first; titles answer "Title".
class _Llm extends Fake implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    if (req.extraTools.isEmpty) {
      yield const TextDelta('Title');
      yield const StreamDone(FinishReason.stop);
      return;
    }
    final read = req.extraTools.singleWhere(
      (t) => t.name.endsWith('__agent_get'),
    );
    final got = await read.run({'id': 'a1'}, const ToolContext());
    final propose = req.extraTools.singleWhere(
      (t) => t.name.endsWith('__document_propose'),
    );
    final result = await propose.run({
      'document': {
        'format': AgentSchema.agentFormat,
        'agent': {
          'id': 'a1',
          'identity': {'name': 'Coach'},
          'instructions': 'Be patient.',
          'skills': [
            {'ref': 's1'},
          ],
        },
      },
      'summary': 'Patient',
      'baseVersion': (jsonDecode(got.text) as Map)['version'],
    }, const ToolContext());
    expect(result.ok, isTrue, reason: result.text);
    yield ToolRan(
      propose.name,
      query: '',
      ok: result.ok,
      engineId: '',
      detail: result.text,
    );
    yield const TextDelta('Ready.');
    yield const StreamDone(FinishReason.stop);
  }
}

/// The registry, whose explicit reads from the [holdFrom]th on wait for
/// [gate]: in the app the store answers from its own isolate, so a read
/// can end after the next frame.
class _HeldRegistry extends AgentRegistry {
  var calls = 0;
  int? holdFrom;
  final gate = Completer<void>();

  @override
  Future<void> refresh() async {
    calls++;
    if (holdFrom case final from? when calls >= from) await gate.future;
    return super.refresh();
  }
}

const _ink = Skill(id: 's1', name: 'Ink', instructions: 'Use ink.');
const _notes = Agent(
  id: 'n1',
  name: 'Notes',
  surface: AgentSurface.chat,
  systemPrompt: 'Take notes.',
  skillIds: ['s1'],
);
const _coach = Agent(
  id: 'a1',
  name: 'Coach',
  surface: AgentSurface.chat,
  systemPrompt: 'Be kind.',
  skillIds: ['s1'],
);

void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  late AppDatabase db;
  late _Background background;
  late ProviderContainer c;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    background = _Background();
    final providers = ProviderRepo(db);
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
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(_Llm()),
        streamBackgroundCoordinatorProvider.overrideWithValue(background),
        agentRegistryProvider.overrideWith(_HeldRegistry.new),
      ],
    );
  });

  tearDown(() async {
    await background.dispose();
    ActivityRegistry.instance.reset();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
  }

  Future<void> seed(WidgetTester tester) => tester.runAsync(() async {
    await c.read(providersControllerProvider.future);
    await c.read(agentRegistryProvider.future);
    final loader = c.read(agentLoaderProvider);
    await loader.saveSkill(_ink);
    await loader.saveAgent(_notes);
    await loader.saveAgent(_coach);
    await c.read(agentRegistryProvider.notifier).refresh();
    await c.read(agentsProvider.future);
  });

  /// [page] opened over '/start' (in [locale], with [theme]); returns the
  /// router. With [tab], Chat and '/start' are tabs, each with its own
  /// navigator, as the app's Chat and Workshop are: the chat's `go` keeps
  /// what '/start' opened.
  Future<GoRouter> start(
    WidgetTester tester,
    Widget Function() page, {
    Locale locale = const Locale('en'),
    ThemeData? theme,
    bool tab = false,
  }) async {
    await seed(tester);
    tester.view.physicalSize = const Size(1000, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final chat = GoRoute(path: '/', builder: (_, _) => const Text('chat page'));
    final opener = GoRoute(
      path: '/start',
      builder: (context, _) => Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(
              context,
            ).push<Object>(MaterialPageRoute(builder: (_) => page())),
            child: const Text('open'),
          ),
        ),
      ),
    );
    final router = GoRouter(
      initialLocation: '/start',
      routes: [
        if (tab)
          StatefulShellRoute.indexedStack(
            builder: (_, _, shell) => shell,
            branches: [
              StatefulShellBranch(routes: [chat]),
              StatefulShellBranch(routes: [opener]),
            ],
          )
        else ...[
          chat,
          opener,
        ],
        GoRoute(path: '/draw', builder: (_, _) => const Text('draw page')),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp.router(
          routerConfig: router,
          theme: theme,
          locale: locale,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      ),
    );
    await settle(tester);
    await tester.tap(find.text('open'));
    await settle(tester);
    return router;
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await pumpEventQueue();
      c.dispose();
      await db.close();
    });
  }

  Future<void> tapTest(WidgetTester tester, AppLocalizations l) async {
    final button = find.text(l.agentTest);
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await settle(tester);
  }

  Future<void> tapPill(WidgetTester tester, String name) async {
    final pill = find.widgetWithText(ActionChip, name);
    await tester.ensureVisible(pill);
    await tester.pumpAndSettle();
    await tester.tap(pill);
    await settle(tester);
  }

  String fieldText(WidgetTester tester, String label) => tester
      .widget<TextField>(find.widgetWithText(TextField, label))
      .controller!
      .text;

  String? skillName() => c.read(agentLibraryProvider).skill('s1')?.name;

  group('Used by: the skill Ink renamed "Ink v2" and not saved, Used by › '
      'Notes, Test this agent', () {
    /// The skill editor on Ink, renamed, then Notes' editor from its Used
    /// by and Test this agent there.
    Future<GoRouter> testFromUsedBy(
      WidgetTester tester, {
      Locale locale = const Locale('en'),
    }) async {
      final l = lookupAppLocalizations(locale);
      final router = await start(
        tester,
        () =>
            SkillEditorScreen(skill: c.read(agentLibraryProvider).skill('s1')),
        locale: locale,
      );
      await tester.enterText(
        find.widgetWithText(TextField, l.skillName),
        'Ink v2',
      );
      await tester.pumpAndSettle();
      await tapPill(tester, 'Notes');
      expect(find.byType(AgentEditorScreen), findsOneWidget);
      await tapTest(tester, l);
      return router;
    }

    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('${locale.languageCode}: the skill editor asks its own '
          '"Save changes?" over its own page before any chat opens, and '
          'tapping outside stops there, with no chat', (tester) async {
        final l = lookupAppLocalizations(locale);
        final router = await testFromUsedBy(tester, locale: locale);
        expect(find.byType(AgentEditorScreen), findsNothing);
        expect(find.byType(SkillEditorScreen), findsOneWidget);
        expect(find.byType(AlertDialog), findsOneWidget);
        final dialog = find.byType(AlertDialog);
        for (final text in [
          l.agentUnsavedTitle,
          l.agentUnsavedBody,
          l.agentDiscard,
          l.actionSave,
        ]) {
          expect(
            find.descendant(of: dialog, matching: find.text(text)),
            findsOneWidget,
          );
        }
        expect(find.text('chat page'), findsNothing);
        await tester.tapAt(const Offset(4, 4));
        await settle(tester);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.byType(SkillEditorScreen), findsOneWidget);
        expect(fieldText(tester, l.skillName), 'Ink v2');
        expect(find.text('chat page'), findsNothing);
        expect(
          router.routerDelegate.currentConfiguration.uri.toString(),
          '/start',
        );
        expect(c.read(chatControllerProvider).agentId, isNull);
        expect(skillName(), 'Ink');
        await finish(tester);
      });
    }

    testWidgets('Save saves the skill (after its usual "Change it for every '
        'agent?"), then the new chat opens with Notes', (tester) async {
      await testFromUsedBy(tester);
      await tester.tap(find.widgetWithText(FilledButton, en.actionSave));
      await settle(tester);
      // Ink is Notes' and Coach's, so its Save asks this first, as Back's.
      expect(find.text(en.skillSharedSaveTitle), findsOneWidget);
      expect(find.text('chat page'), findsNothing);
      await tester.tap(find.widgetWithText(FilledButton, en.actionSave));
      await settle(tester);
      expect(skillName(), 'Ink v2');
      expect(find.byType(SkillEditorScreen), findsNothing);
      expect(find.text('chat page'), findsOneWidget);
      expect(c.read(chatControllerProvider).agentId, 'n1');
      await finish(tester);
    });

    testWidgets('another navigation while it asks takes its page away: the '
        'test stops there, and no chat is set up', (tester) async {
      final router = await testFromUsedBy(tester);
      expect(find.text(en.agentUnsavedTitle), findsOneWidget);
      router.go('/draw');
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('draw page'), findsOneWidget);
      expect(
        router.routerDelegate.currentConfiguration.uri.toString(),
        '/draw',
      );
      expect(c.read(chatControllerProvider).agentId, isNull);
      expect(skillName(), 'Ink');
      await finish(tester);
    });

    testWidgets('another navigation while Save asks "Change it for every '
        'agent?" takes the page away: nothing is saved, the test stops '
        'there, and no chat is set up', (tester) async {
      final router = await testFromUsedBy(tester);
      await tester.tap(find.widgetWithText(FilledButton, en.actionSave));
      await settle(tester);
      expect(find.text(en.skillSharedSaveTitle), findsOneWidget);
      router.go('/draw');
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('draw page'), findsOneWidget);
      expect(
        router.routerDelegate.currentConfiguration.uri.toString(),
        '/draw',
      );
      expect(c.read(chatControllerProvider).agentId, isNull);
      expect(skillName(), 'Ink');
      await finish(tester);
    });

    testWidgets('in a tab, whose pages the chat\'s go keeps (as the Workshop '
        'tab\'s): the chat opens as before, asking nothing, and the skill '
        'editor stays in its tab with "Ink v2" unsaved', (tester) async {
      final router = await start(
        tester,
        () =>
            SkillEditorScreen(skill: c.read(agentLibraryProvider).skill('s1')),
        tab: true,
      );
      await tester.enterText(
        find.widgetWithText(TextField, en.skillName),
        'Ink v2',
      );
      await tester.pumpAndSettle();
      await tapPill(tester, 'Notes');
      await tapTest(tester, en);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('chat page'), findsOneWidget);
      expect(c.read(chatControllerProvider).agentId, 'n1');
      router.go('/start');
      await settle(tester);
      expect(find.byType(SkillEditorScreen), findsOneWidget);
      expect(fieldText(tester, en.skillName), 'Ink v2');
      expect(skillName(), 'Ink');
      await finish(tester);
    });

    testWidgets('Discard drops its changes, then the new chat opens with '
        'Notes', (tester) async {
      await testFromUsedBy(tester);
      await tester.tap(find.widgetWithText(TextButton, en.agentDiscard));
      await settle(tester);
      expect(skillName(), 'Ink');
      expect(find.byType(SkillEditorScreen), findsNothing);
      expect(find.text('chat page'), findsOneWidget);
      expect(c.read(chatControllerProvider).agentId, 'n1');
      await finish(tester);
    });
  });

  testWidgets('Edit skill › Used by: the skill editor between, with nothing '
      'unsaved, closes as Back closes it, and Coach\'s editor under it asks; '
      'Save saves Coach, then the new chat opens with Notes', (tester) async {
    await start(
      tester,
      () => AgentEditorScreen(agent: c.read(agentLibraryProvider).agent('a1')),
    );
    await tester.enterText(
      find.widgetWithText(TextField, en.agentDescription),
      'Outer.',
    );
    await tester.pumpAndSettle();
    final edit = findTooltip(en.skillEdit);
    await tester.ensureVisible(edit);
    await tester.pumpAndSettle();
    await tester.tap(edit);
    await settle(tester);
    expect(find.byType(SkillEditorScreen), findsOneWidget);
    await tapPill(tester, 'Notes');
    await tapTest(tester, en);
    expect(find.byType(SkillEditorScreen), findsNothing);
    expect(find.byType(AgentEditorScreen), findsOneWidget);
    expect(fieldText(tester, en.agentDescription), 'Outer.');
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text(en.agentUnsavedTitle), findsOneWidget);
    expect(find.text('chat page'), findsNothing);
    await tester.tap(find.widgetWithText(FilledButton, en.actionSave));
    await settle(tester);
    expect(c.read(agentLibraryProvider).agent('a1')!.description, 'Outer.');
    expect(find.text('chat page'), findsOneWidget);
    expect(c.read(chatControllerProvider).agentId, 'n1');
    await finish(tester);
  });

  group('Edit with AI › Open in editor: the Workshop over Coach\'s editor, '
      'which has unsaved edits', () {
    /// Coach's editor with its description "Outer." unsaved, Edit with AI,
    /// a proposal, Open in editor, Test this agent there; that editor asks
    /// about the proposal it shows.
    Future<void> testFromWorkshop(
      WidgetTester tester, {
      ThemeData? theme,
    }) async {
      await start(
        tester,
        () =>
            AgentEditorScreen(agent: c.read(agentLibraryProvider).agent('a1')),
        theme: theme,
      );
      await tester.enterText(
        find.widgetWithText(TextField, en.agentDescription),
        'Outer.',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(en.agentEditWithAi));
      await settle(tester);
      expect(find.byType(WorkshopScreen), findsOneWidget);
      await tester.enterText(
        find.descendant(
          of: find.byType(ChatInputBar),
          matching: find.byType(TextField),
        ),
        'Make the coach patient',
      );
      await tester.pump();
      await tester.tap(findTooltip(en.actionSend));
      await settle(tester);
      await tester.tap(find.text(en.workshopOpenInEditor));
      await settle(tester);
      expect(
        find.byType(AgentEditorScreen, skipOffstage: false),
        findsNWidgets(2),
      );
      await tapTest(tester, en);
      expect(find.text(en.agentUnsavedTitle), findsOneWidget);
    }

    for (final android in [false, true]) {
      testWidgets(
        'Discard there: the Workshop closes as Back closes it, Coach\'s '
        'editor asks its own question, and Discard opens the chat '
        '(android=$android)',
        (tester) async {
          await testFromWorkshop(
            tester,
            theme: android
                ? AppTheme.light(font: const AppFont(family: 'Roboto'))
                : null,
          );
          await tester.tap(find.widgetWithText(TextButton, en.agentDiscard));
          await settle(tester);
          expect(find.byType(WorkshopScreen), findsNothing);
          expect(find.byType(AgentEditorScreen), findsOneWidget);
          expect(fieldText(tester, en.agentDescription), 'Outer.');
          expect(find.byType(AlertDialog), findsOneWidget);
          expect(find.text(en.agentUnsavedTitle), findsOneWidget);
          expect(find.text('chat page'), findsNothing);
          await tester.tap(find.widgetWithText(TextButton, en.agentDiscard));
          await settle(tester);
          final coach = c.read(agentLibraryProvider).agent('a1')!;
          expect(coach.description, '');
          expect(coach.instruction, 'Be kind.');
          expect(find.text('chat page'), findsOneWidget);
          expect(c.read(chatControllerProvider).agentId, 'a1');
          await finish(tester);
        },
        variant: android
            ? TargetPlatformVariant.only(TargetPlatform.android)
            : const DefaultTestVariant(),
      );
    }

    testWidgets('Save there: Coach\'s editor first asks Keep or Reload, on '
        'its own, as Back would; Reload leaves nothing unsaved, so the chat '
        'opens with the proposal saved', (tester) async {
      await testFromWorkshop(tester);
      await tester.tap(find.widgetWithText(FilledButton, en.actionSave));
      await settle(tester);
      expect(find.byType(WorkshopScreen), findsNothing);
      expect(find.byType(AgentEditorScreen), findsOneWidget);
      expect(find.text('chat page'), findsNothing);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text(en.agtEditorChangedTitle), findsOneWidget);
      expect(find.text(en.agentUnsavedTitle), findsNothing);
      await tester.tap(find.text(en.agtReload));
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(
        c.read(agentLibraryProvider).agent('a1')!.instruction,
        'Be patient.',
      );
      expect(find.text('chat page'), findsOneWidget);
      expect(c.read(chatControllerProvider).agentId, 'a1');
      await finish(tester);
    });

    testWidgets('Save there while Coach\'s editor is still reading that save '
        'back: it asks nothing until it has, then Keep or Reload, then its '
        'own Save changes?, one at a time', (tester) async {
      await testFromWorkshop(tester);
      final registry = c.read(agentRegistryProvider.notifier) as _HeldRegistry;
      // The proposal's own save reads once; Coach's editor's read waits.
      registry.holdFrom = registry.calls + 2;
      await tester.tap(find.widgetWithText(FilledButton, en.actionSave));
      await settle(tester);
      expect(find.byType(WorkshopScreen), findsNothing);
      expect(find.byType(AgentEditorScreen), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('chat page'), findsNothing);
      registry.gate.complete();
      await settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text(en.agtEditorChangedTitle), findsOneWidget);
      await tester.tap(find.text(en.agtKeepLocal));
      await settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text(en.agentUnsavedTitle), findsOneWidget);
      expect(find.text('chat page'), findsNothing);
      await tester.tap(find.widgetWithText(TextButton, en.agentDiscard));
      await settle(tester);
      final coach = c.read(agentLibraryProvider).agent('a1')!;
      expect(coach.instruction, 'Be patient.');
      expect(coach.description, '');
      expect(find.text('chat page'), findsOneWidget);
      expect(c.read(chatControllerProvider).agentId, 'a1');
      await finish(tester);
    });
  });
}
