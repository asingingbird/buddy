// Round 82: the agent editor's Test this agent and Edit skill (the
// sixteenth review's REG-269 and REG-271), on the router test/r74_agent_editor
// _test.dart uses.
import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/ui/widgets/top_bar.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'support/tooltip_finder.dart';

void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  late AppDatabase db;
  late ProviderContainer c;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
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

  Future<void> seed(
    WidgetTester tester,
    List<Agent> agents, [
    List<Skill> skills = const [],
  ]) async {
    await tester.runAsync(() async {
      await c.read(providersControllerProvider.future);
      await c.read(agentRegistryProvider.future);
      final loader = c.read(agentLoaderProvider);
      for (final s in skills) {
        await loader.saveSkill(s);
      }
      for (final a in agents) {
        await loader.saveAgent(a);
      }
      await c.read(agentRegistryProvider.notifier).refresh();
      await c.read(agentsProvider.future);
    });
  }

  /// [page] pushed over a page under a router whose Chat ('/') and Draw
  /// pages only say which they are; what it closes with goes to [results].
  Future<void> pump(
    WidgetTester tester,
    Widget Function() page,
    List<Object?> results,
  ) async {
    tester.view.physicalSize = const Size(1000, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(
      initialLocation: '/start',
      routes: [
        GoRoute(path: '/', builder: (_, _) => const Text('chat page')),
        GoRoute(path: '/draw', builder: (_, _) => const Text('draw page')),
        GoRoute(
          path: '/start',
          builder: (context, _) => Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async => results.add(
                  await Navigator.of(
                    context,
                  ).push<Object>(MaterialPageRoute(builder: (_) => page())),
                ),
                child: const Text('open editor'),
              ),
            ),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp.router(
          routerConfig: router,
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      ),
    );
    await settle(tester);
    await tester.tap(find.text('open editor'));
    await settle(tester);
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await pumpEventQueue();
      c.dispose();
      await db.close();
    });
  }

  Future<void> tapTest(WidgetTester tester) async {
    final button = find.text(en.agentTest);
    await tester.ensureVisible(button);
    await tester.tap(button);
    await settle(tester);
  }

  String fieldText(WidgetTester tester, String label) => tester
      .widget<TextField>(find.widgetWithText(TextField, label))
      .controller!
      .text;

  group('REG-269: Test this agent on a proposal from Open in editor', () {
    const saved = Agent(
      id: 'a',
      name: 'Notes',
      surface: AgentSurface.chat,
      systemPrompt: 'Take notes.',
      settings: AgentSettings(temperatureSet: true, temperature: 1.3),
    );

    /// The editor as the Workshop's Open in editor opens it: the saved
    /// agent, and the proposal's values as its draft.
    Future<List<Object?>> openProposal(
      WidgetTester tester, {
      bool changed = true,
    }) async {
      await seed(tester, [saved]);
      final agent = c.read(agentLibraryProvider).agent('a')!;
      final draft = changed
          ? agent.copyWith(
              systemPrompt: 'Take notes in bullets.',
              settings: const AgentSettings(
                temperatureSet: true,
                temperature: 0.2,
              ),
            )
          : agent;
      final results = <Object?>[];
      await pump(
        tester,
        () => AgentEditorScreen(agent: agent, draft: draft),
        results,
      );
      expect(
        fieldText(tester, en.agentSystemPrompt),
        changed ? 'Take notes in bullets.' : 'Take notes.',
      );
      return results;
    }

    testWidgets('it asks "Save changes?" first; Save saves the proposal, tests '
        'it, and closes with it for the Workshop', (tester) async {
      final results = await openProposal(tester);
      await tapTest(tester);
      expect(find.text(en.agentUnsavedTitle), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, en.actionSave));
      await settle(tester);
      expect(find.text('chat page'), findsOneWidget);
      final stored = c.read(agentLibraryProvider).agent('a')!;
      expect(stored.instruction, 'Take notes in bullets.');
      final chat = c.read(chatControllerProvider);
      expect(chat.agentId, 'a');
      expect(chat.temperature, 0.2);
      expect(results, hasLength(1));
      expect((results.single as Agent?)?.instruction, 'Take notes in bullets.');
      await finish(tester);
    });

    testWidgets('Discard tests the saved agent and saves nothing', (
      tester,
    ) async {
      final results = await openProposal(tester);
      await tapTest(tester);
      await tester.tap(find.widgetWithText(TextButton, en.agentDiscard));
      await settle(tester);
      expect(find.text('chat page'), findsOneWidget);
      expect(
        c.read(agentLibraryProvider).agent('a')!.instruction,
        'Take notes.',
      );
      expect(c.read(chatControllerProvider).temperature, 1.3);
      expect(results, [null]);
      await finish(tester);
    });

    testWidgets('Back still leaves without asking, as Open in editor saves '
        'nothing', (tester) async {
      final results = await openProposal(tester);
      await tester.tap(find.byType(TopBarBackButton));
      await settle(tester);
      expect(find.text(en.agentUnsavedTitle), findsNothing);
      expect(find.byType(AgentEditorScreen), findsNothing);
      expect(results, [null]);
      await finish(tester);
    });

    testWidgets('a draft equal to the saved agent but for the spaces its '
        'stored texts keep is tested without a question', (tester) async {
      await seed(tester, [
        const Agent(
          id: 'a',
          name: 'Notes ',
          surface: AgentSurface.chat,
          systemPrompt: 'Take notes.\n',
          description: 'Short notes.\n',
        ),
      ]);
      final agent = c.read(agentLibraryProvider).agent('a')!;
      expect(agent.name, 'Notes ');
      expect(agent.instruction, 'Take notes.\n');
      // A description is saved folded to one line, as a skill's (owner,
      // 2026-11-28, AGT-57.1 A); the name and instructions keep theirs.
      expect(agent.description, 'Short notes.');
      await pump(
        tester,
        () => AgentEditorScreen(agent: agent, draft: agent),
        [],
      );
      await tapTest(tester);
      expect(find.text(en.agentUnsavedTitle), findsNothing);
      expect(find.text('chat page'), findsOneWidget);
      await finish(tester);
    });

    testWidgets('a draft the saved agent already holds is tested without a '
        'question', (tester) async {
      await openProposal(tester, changed: false);
      await tapTest(tester);
      expect(find.text(en.agentUnsavedTitle), findsNothing);
      expect(find.text('chat page'), findsOneWidget);
      expect(c.read(chatControllerProvider).temperature, 1.3);
      await finish(tester);
    });
  });

  group('REG-271: Edit skill › Used by › the same agent', () {
    /// Researcher's editor (on a Workshop proposal with [proposal], as Open
    /// in editor opens it); Edit skill on Summarize, its pill Researcher,
    /// and in that second editor the prompt saved as "Inner prompt saved.";
    /// then Back from the skill, to the first editor. Returns what the first
    /// editor closes with.
    Future<List<Object?>> saveInSecondEditor(
      WidgetTester tester, {
      required bool edited,
      bool proposal = false,
    }) async {
      await seed(
        tester,
        [
          const Agent(
            id: 'a1',
            name: 'Researcher',
            surface: AgentSurface.chat,
            systemPrompt: 'Original prompt.',
            skillIds: ['s1'],
          ),
        ],
        [const Skill(id: 's1', name: 'Summarize', instructions: 'Be brief.')],
      );
      final agent = c.read(agentLibraryProvider).agent('a1')!;
      final results = <Object?>[];
      await pump(
        tester,
        () => AgentEditorScreen(
          agent: agent,
          draft: proposal
              ? agent.copyWith(systemPrompt: 'Proposed prompt.')
              : null,
        ),
        results,
      );
      if (edited) {
        await tester.enterText(
          find.widgetWithText(TextField, en.agentDescription),
          'Outer description.',
        );
        await tester.pumpAndSettle();
      }
      await tester.tap(findTooltip(en.skillEdit));
      await settle(tester);
      expect(find.byType(SkillEditorScreen), findsOneWidget);
      final pill = find.widgetWithText(ActionChip, 'Researcher');
      await tester.ensureVisible(pill);
      await tester.pumpAndSettle();
      await tester.tap(pill);
      await settle(tester);
      expect(
        find.byType(AgentEditorScreen, skipOffstage: false),
        findsNWidgets(2),
      );
      await tester.enterText(
        find.widgetWithText(TextField, en.agentSystemPrompt),
        'Inner prompt saved.',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(en.actionSave));
      await settle(tester);
      expect(
        c.read(agentLibraryProvider).agent('a1')!.instruction,
        'Inner prompt saved.',
      );
      expect(find.byType(SkillEditorScreen), findsOneWidget);
      await tester.tap(find.byType(TopBarBackButton));
      await settle(tester);
      expect(find.byType(SkillEditorScreen), findsNothing);
      expect(find.byType(AgentEditorScreen), findsOneWidget);
      return results;
    }

    testWidgets('with unsaved edits, the first editor asks Keep or Reload, '
        'and Reload keeps what the second editor saved', (tester) async {
      await saveInSecondEditor(tester, edited: true);
      expect(find.text(en.agtEditorChangedTitle), findsOneWidget);
      await tester.tap(find.text(en.agtReload));
      await settle(tester);
      expect(fieldText(tester, en.agentSystemPrompt), 'Inner prompt saved.');
      await tester.enterText(
        find.widgetWithText(TextField, en.agentDescription),
        'Outer description.',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(en.actionSave));
      await settle(tester);
      final stored = c.read(agentLibraryProvider).agent('a1')!;
      expect(stored.instruction, 'Inner prompt saved.');
      expect(stored.description, 'Outer description.');
      await finish(tester);
    });

    testWidgets('with none, the first editor shows the saved version, and its '
        'next Save keeps it', (tester) async {
      await saveInSecondEditor(tester, edited: false);
      expect(find.text(en.agtEditorChangedTitle), findsNothing);
      expect(fieldText(tester, en.agentSystemPrompt), 'Inner prompt saved.');
      await tester.enterText(
        find.widgetWithText(TextField, en.agentDescription),
        'Outer description.',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(en.actionSave));
      await settle(tester);
      final stored = c.read(agentLibraryProvider).agent('a1')!;
      expect(stored.instruction, 'Inner prompt saved.');
      expect(stored.description, 'Outer description.');
      await finish(tester);
    });

    // The Workshop records what Open in editor's editor closes with as the
    // proposal's save: a save made in the second editor is not one.
    testWidgets('opened on a proposal, Back closes it with nothing after that '
        'save, so the proposal is not marked as saved', (tester) async {
      final results = await saveInSecondEditor(
        tester,
        edited: false,
        proposal: true,
      );
      expect(fieldText(tester, en.agentSystemPrompt), 'Inner prompt saved.');
      await tester.tap(find.byType(TopBarBackButton));
      await settle(tester);
      expect(find.byType(AgentEditorScreen), findsNothing);
      expect(results, [null]);
      await finish(tester);
    });

    testWidgets('opened on a proposal, Test this agent closes it with nothing '
        'after that save', (tester) async {
      final results = await saveInSecondEditor(
        tester,
        edited: false,
        proposal: true,
      );
      await tapTest(tester);
      expect(find.text(en.agentUnsavedTitle), findsNothing);
      expect(find.text('chat page'), findsOneWidget);
      expect(results, [null]);
      expect(c.read(chatControllerProvider).agentId, 'a1');
      await finish(tester);
    });
  });
}
