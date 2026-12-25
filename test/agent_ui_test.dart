import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/agents/agent_avatar.dart';
import 'package:buddy/features/agents/agent_bar_button.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agent_picker.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/chat/chat_options.dart';
import 'package:buddy/features/chat/chat_options_bar.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// Drives the agent screens the way a user does: typing into the fields,
/// tapping the surface toggle, saving, and picking from the sheet.
///
/// The behaviour tests next door assert what reaches the provider; these assert
/// that the screens can actually GET there — a correct pipeline behind a form
/// that never saves is still a broken feature.
void main() {
  late AppDatabase db;
  late ProviderContainer container;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> pump(WidgetTester tester, Widget screen) async {
    await tester.pumpWidget(l10nProviderHost(container, screen));
    await tester.pumpAndSettle();
  }

  testWidgets('writing an agent through the form saves it', (tester) async {
    await pump(tester, const AgentEditorScreen());

    await tester.enterText(
      find.widgetWithText(TextField, 'Name'),
      'Grammar coach',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'System prompt'),
      'Correct my grammar.',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final saved = await container.read(agentRepoProvider).all();
    expect(saved, hasLength(1));
    expect(saved.single.name, 'Grammar coach');
    expect(saved.single.surface, AgentSurface.chat);
    expect(saved.single.systemPrompt, 'Correct my grammar.');
  });

  testWidgets('a nameless agent is refused, with a reason', (tester) async {
    await pump(tester, const AgentEditorScreen());

    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(find.text('Give the agent a name.'), findsOneWidget);
    expect(await container.read(agentRepoProvider).all(), isEmpty);
  });

  testWidgets('choosing Draw stores the text as a prompt prefix', (
    tester,
  ) async {
    await pump(tester, const AgentEditorScreen());

    await tester.tap(find.text('Draw'));
    await tester.pumpAndSettle();
    // The label follows the surface, so the user is never typing into a field
    // the chosen surface does not read.
    expect(find.widgetWithText(TextField, 'Prompt prefix'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'System prompt'), findsNothing);

    await tester.enterText(
      find.widgetWithText(TextField, 'Name'),
      'Watercolor',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Prompt prefix'),
      'soft watercolor',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final saved = (await container.read(agentRepoProvider).all()).single;
    expect(saved.surface, AgentSurface.draw);
    expect(saved.promptPrefix, 'soft watercolor');
    expect(saved.systemPrompt, isEmpty);
  });

  testWidgets('editing an existing agent opens filled and updates in place', (
    tester,
  ) async {
    await container
        .read(agentsProvider.notifier)
        .save(
          const Agent(
            id: 'a1',
            name: 'Tutor',
            surface: AgentSurface.chat,
            systemPrompt: 'Be patient.',
          ),
        );
    final existing = (await container.read(agentRepoProvider).all()).single;

    await pump(tester, AgentEditorScreen(agent: existing));
    expect(find.text('Be patient.'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Tutor II');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final all = await container.read(agentRepoProvider).all();
    expect(all, hasLength(1), reason: 'an edit must not create a second agent');
    expect(all.single.name, 'Tutor II');
  });

  testWidgets('the list shows an empty state before anything is written', (
    tester,
  ) async {
    await pump(tester, const AgentsScreen());

    expect(
      find.text('No agents yet. Create one to give a model a specific job.'),
      findsOneWidget,
    );
  });

  testWidgets('the list shows saved agents and deletes on confirm', (
    tester,
  ) async {
    await container
        .read(agentsProvider.notifier)
        .save(const Agent(id: 'a1', name: 'Tutor', surface: AgentSurface.chat));
    await pump(tester, const AgentsScreen());
    expect(find.text('Tutor'), findsOneWidget);

    // Delete is in the row's ⋮ (owner, 2026-11-19, MENU-1 A).
    await tester.tap(findTooltip('More actions for Tutor'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete agent'));
    await tester.pumpAndSettle();
    expect(await container.read(agentRepoProvider).all(), hasLength(1));
    expect(find.text('Tutor'), findsNothing);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(find.text('Tutor'), findsOneWidget);
    // Delete is in the row's ⋮ (owner, 2026-11-19, MENU-1 A).
    await tester.tap(findTooltip('More actions for Tutor'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete agent'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();

    expect(await container.read(agentRepoProvider).all(), isEmpty);
    expect(find.text('Tutor'), findsNothing);
  });

  testWidgets('cancelling the delete keeps the agent', (tester) async {
    await container
        .read(agentsProvider.notifier)
        .save(const Agent(id: 'a1', name: 'Tutor', surface: AgentSurface.chat));
    await pump(tester, const AgentsScreen());

    // Delete is in the row's ⋮ (owner, 2026-11-19, MENU-1 A).
    await tester.tap(findTooltip('More actions for Tutor'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();

    // A confirmed delete hides the row at once and stays in the database
    // for its eight-second Undo, so check both, past that window too
    // (AGT-59 line 11).
    expect(find.text('Tutor'), findsOneWidget);
    expect(find.text('Undo'), findsNothing);
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
    expect(find.text('Tutor'), findsOneWidget);
    expect(await container.read(agentRepoProvider).all(), hasLength(1));
  });

  group('the picker', () {
    /// A bare screen whose only job is to open the sheet, so the test drives
    /// the REAL picker rather than a stand-in.
    Widget host(AgentSurface surface, void Function(String?) onSelected) =>
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAgentPicker(
                context,
                surface: surface,
                selectedId: null,
                onSelected: onSelected,
              ),
              child: const Text('open'),
            ),
          ),
        );

    testWidgets('offers this surface\'s agents and reports the choice', (
      tester,
    ) async {
      await container
          .read(agentsProvider.notifier)
          .save(
            const Agent(id: 'c1', name: 'Tutor', surface: AgentSurface.chat),
          );
      await container
          .read(agentsProvider.notifier)
          .save(
            const Agent(
              id: 'd1',
              name: 'Watercolor',
              surface: AgentSurface.draw,
            ),
          );
      String? picked;
      await pump(tester, host(AgentSurface.chat, (id) => picked = id));

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text('Tutor'), findsOneWidget);
      expect(
        find.text('Watercolor'),
        findsNothing,
        reason: 'a draw agent cannot steer a chat turn, so it is not offered',
      );

      await tester.tap(find.text('Tutor'));
      await tester.pumpAndSettle();
      expect(picked, 'c1');
    });

    testWidgets('always offers a way back to no agent', (tester) async {
      await container
          .read(agentsProvider.notifier)
          .save(
            const Agent(id: 'c1', name: 'Tutor', surface: AgentSurface.chat),
          );
      var called = false;
      String? picked = 'c1';
      await pump(
        tester,
        host(AgentSurface.chat, (id) {
          called = true;
          picked = id;
        }),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('No agent'));
      await tester.pumpAndSettle();

      expect(called, isTrue);
      expect(picked, isNull);
    });

    testWidgets('marks every agent with the robot head', (tester) async {
      await container
          .read(agentsProvider.notifier)
          .save(
            const Agent(id: 'c1', name: 'Tutor', surface: AgentSurface.chat),
          );
      await container
          .read(agentsProvider.notifier)
          .save(
            const Agent(id: 'c2', name: 'Editor', surface: AgentSurface.chat),
          );
      await pump(tester, host(AgentSurface.chat, (_) {}));

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      for (final name in ['Tutor', 'Editor']) {
        expect(
          find.descendant(
            of: find.widgetWithText(ListTile, name),
            matching: find.byIcon(AppIcons.agent),
          ),
          findsOneWidget,
          reason: name,
        );
      }
    });

    testWidgets('quick add writes an agent on this surface and selects it', (
      tester,
    ) async {
      String? picked;
      await pump(tester, host(AgentSurface.draw, (id) => picked = id));

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(findTooltip('New agent'));
      await tester.pumpAndSettle();

      // Opened already on Draw: the user added it from Draw.
      expect(find.widgetWithText(TextField, 'Prompt prefix'), findsOneWidget);

      await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Ink');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      final saved = (await container.read(agentRepoProvider).all()).single;
      expect(saved.surface, AgentSurface.draw);
      expect(picked, saved.id);
    });

    testWidgets('quick add does not select an agent moved to the other '
        'surface', (tester) async {
      var called = false;
      await pump(tester, host(AgentSurface.chat, (_) => called = true));

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(findTooltip('New agent'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Ink');
      await tester.tap(find.text('Draw'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(await container.read(agentRepoProvider).all(), hasLength(1));
      expect(called, isFalse, reason: 'a draw agent cannot act on chat');
    });

    testWidgets('an unpinned agent reads as any model', (tester) async {
      await container
          .read(agentsProvider.notifier)
          .save(
            const Agent(id: 'c1', name: 'Tutor', surface: AgentSurface.chat),
          );
      await pump(tester, host(AgentSurface.chat, (_) {}));

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text('Any model'), findsOneWidget);
    });
  });

  /// A pinned model is stored as `providerId/modelId`, and BOTH halves are
  /// opaque ids — a model id is a creation-microsecond timestamp. Showing a
  /// stored ref raw therefore puts a long number where a name belongs, which is
  /// what these pin.
  group('a pinned model reads as its name, never its id', () {
    /// A model whose id is the kind of timestamp the app really generates, so
    /// a regression shows up as the digits a user would actually see.
    const modelId = '1743198420000000';
    const modelRef = 'p1/$modelId';

    setUp(() async {
      final repo = ProviderRepo(db);
      await repo.upsertProvider(
        const ent.Provider(
          id: 'p1',
          name: 'OpenAI',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://api.openai.com',
          keyRef: 'k1',
        ),
      );
      await repo.upsertModel(
        const ent.Model(
          id: modelId,
          providerId: 'p1',
          apiName: 'gpt-4o',
          displayName: 'GPT-4o',
        ),
      );
      await container.read(providersControllerProvider.future);
    });

    Future<void> savePinned() => container
        .read(agentsProvider.notifier)
        .save(
          const Agent(
            id: 'a1',
            name: 'Tutor',
            surface: AgentSurface.chat,
            modelRef: modelRef,
          ),
        );

    testWidgets('in the editor', (tester) async {
      await savePinned();
      final existing = (await container.read(agentRepoProvider).all()).single;
      await pump(tester, AgentEditorScreen(agent: existing));

      expect(find.text('GPT-4o · OpenAI'), findsOneWidget);
      expect(find.textContaining(modelId), findsNothing);
    });

    testWidgets('in the agents list', (tester) async {
      await savePinned();
      await pump(tester, const AgentsScreen());

      expect(find.text('GPT-4o'.characters.join('\u2060')), findsOneWidget);
      expect(find.textContaining(modelId), findsNothing);
    });

    testWidgets('in the picker', (tester) async {
      await savePinned();
      await pump(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAgentPicker(
                context,
                surface: AgentSurface.chat,
                selectedId: null,
                onSelected: (_) {},
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text('GPT-4o'), findsOneWidget);
      expect(find.textContaining(modelId), findsNothing);
    });

    testWidgets('a pin whose model was removed falls back to any model', (
      tester,
    ) async {
      await container
          .read(agentsProvider.notifier)
          .save(
            const Agent(
              id: 'a1',
              name: 'Tutor',
              surface: AgentSurface.chat,
              modelRef: 'p1/gone',
            ),
          );
      await pump(tester, const AgentsScreen());

      // The library label describes the missing pin, not the test-chat fallback.
      expect(
        find.text(
          'Any model'.characters
              .map((c) => c == ' ' ? '\u00a0' : c)
              .join('\u2060'),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('p1/gone'), findsNothing);
    });
  });

  test('agents and models never share a glyph', () {
    // Side by side in the top bar, one icon for both made "as who" and "with
    // what" read as the same control.
    expect(AppIcons.agent, isNot(AppIcons.model));
  });

  group('the options bar agent cell', () {
    /// The light under a cell is a 6px round container; its colour is the
    /// state being asserted.
    Color lightColor(WidgetTester tester) {
      final dot = tester.widget<Container>(
        find
            .descendant(
              of: find.byType(CapabilityBar),
              matching: find.byWidgetPredicate(
                (w) =>
                    w is Container &&
                    w.decoration is BoxDecoration &&
                    (w.decoration! as BoxDecoration).shape == BoxShape.circle,
              ),
            )
            .first,
      );
      return (dot.decoration! as BoxDecoration).color!;
    }

    ColorScheme barScheme(WidgetTester tester) =>
        Theme.of(tester.element(find.byType(CapabilityBar))).colorScheme;

    const tutor = Agent(id: 'c1', name: 'Tutor', surface: AgentSurface.chat);

    /// Chat's own options bar, its agent cell first, with [tutor] picked or
    /// no agent.
    Future<Widget> bar(bool picked) async {
      await container.read(agentsProvider.notifier).save(tutor);
      return ChatOptionsBar(
        options: ChatOptions(agentId: picked ? tutor.id : null),
        activeAgent: picked ? tutor : null,
        agentOverridden: false,
        onAgent: (_) {},
        onSkill: (_, _) {},
        onResetSkills: () {},
        onMcpServer: (_, _) {},
        onKeepContext: (_) {},
        onReasoningEffort: (_) {},
        onTemperature: (_) {},
        onWebEnabled: (_) {},
      );
    }

    testWidgets('uses the theme accent when an agent is picked', (
      tester,
    ) async {
      await pump(tester, Scaffold(body: await bar(true)));
      expect(lightColor(tester), barScheme(tester).primary);
    });

    testWidgets('uses the theme inactive colour when no agent is picked', (
      tester,
    ) async {
      await pump(tester, Scaffold(body: await bar(false)));
      expect(lightColor(tester), barScheme(tester).outlineVariant);
    });
  });

  group('the dropdown agent row', () {
    Widget host(
      String? selectedId,
      void Function(String?) onSelected, {
      VoidCallback? onPickerClosed,
    }) => Scaffold(
      body: AgentOptionRow(
        surface: AgentSurface.chat,
        selectedId: selectedId,
        onSelected: onSelected,
        onPickerClosed: onPickerClosed ?? () {},
      ),
    );

    testWidgets('reports when the picker closes, after the choice', (
      tester,
    ) async {
      await container
          .read(agentsProvider.notifier)
          .save(
            const Agent(id: 'c1', name: 'Tutor', surface: AgentSurface.chat),
          );
      final events = <String>[];
      await pump(
        tester,
        host(
          null,
          (id) => events.add('picked $id'),
          onPickerClosed: () => events.add('closed'),
        ),
      );

      await tester.tap(find.text('No agent'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tutor'));
      await tester.pumpAndSettle();

      // The dropdown reopens only after the choice has been applied.
      expect(events, ['picked c1', 'closed']);
    });

    testWidgets('shows the picked agent', (tester) async {
      await container
          .read(agentsProvider.notifier)
          .save(
            const Agent(id: 'c1', name: 'Tutor', surface: AgentSurface.chat),
          );
      await pump(tester, host('c1', (_) {}));

      expect(find.text('Tutor'), findsOneWidget);
      // The selected agent leads with its avatar (initial or emoji), not the
      // generic agent glyph the row showed before an agent was chosen.
      expect(
        find.descendant(
          of: find.byType(AgentOptionRow),
          matching: find.byType(AgentAvatar),
        ),
        findsOneWidget,
      );
      expect(find.byIcon(AppIcons.agentNone), findsNothing);
    });

    testWidgets('reads no agent when none is picked', (tester) async {
      await pump(tester, host(null, (_) {}));

      expect(find.text('No agent'), findsOneWidget);
    });

    testWidgets('opens the picker and reports the choice', (tester) async {
      await container
          .read(agentsProvider.notifier)
          .save(
            const Agent(id: 'c1', name: 'Tutor', surface: AgentSurface.chat),
          );
      String? picked;
      await pump(tester, host(null, (id) => picked = id));

      await tester.tap(find.text('No agent'));
      await tester.pumpAndSettle();
      expect(find.text('Choose agent'), findsOneWidget);

      await tester.tap(find.text('Tutor'));
      await tester.pumpAndSettle();
      expect(picked, 'c1');
    });
  });

  testWidgets('the picker header glyphs share one top line', (tester) async {
    await pump(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showAgentPicker(
              context,
              surface: AgentSurface.chat,
              selectedId: null,
              onSelected: (_) {},
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final tops = [
      for (final icon in [AppIcons.add, AppIcons.settingsAgents])
        tester.getTopLeft(find.byIcon(icon)).dy,
    ];
    expect(tops.toSet(), hasLength(1), reason: 'add/edit: $tops');
  });
}
