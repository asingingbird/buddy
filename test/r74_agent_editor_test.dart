import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/ui/widgets/min_row_height.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'support/tooltip_finder.dart';

/// The owner's requests 31 and 32 (2026-11-16) in the agent editor:
/// - 31: no agent test page; "Test this agent" opens a new chat (or Draw for
///   a Draw agent) with the agent selected and its options applied, asking
///   "Save changes?" first when there are unsaved edits.
/// - 32: the agent's MCP servers are a section of their own right under
///   Skills, drawn as Skills are (a row per server with an on/off switch,
///   Edit and Remove, and an add control), not rows under Web search.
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

  /// The editor on [agent] (on a new agent instead when [fresh]), pushed over
  /// a page under a router whose Chat ('/'), Draw and server pages only say
  /// which they are.
  Future<GoRouter> pumpEditor(
    WidgetTester tester,
    Agent agent, {
    List<McpServerConfig> servers = const [],
    bool fresh = false,
    List<Skill> newSkills = const [],
  }) async {
    final saved = (await tester.runAsync(() async {
      for (final s in servers) {
        await c.read(mcpServerRepoProvider).upsert(s);
      }
      await c.read(providersControllerProvider.future);
      await c.read(agentRegistryProvider.future);
      final saved = await c.read(agentLoaderProvider).saveAgent(agent);
      await c.read(agentsProvider.future);
      return saved;
    }))!;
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
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => AgentEditorScreen(
                      agent: fresh ? null : saved,
                      // As the Workshop opens a proposal with new skills.
                      draft: newSkills.isEmpty
                          ? null
                          : saved.copyWith(
                              skillIds: [
                                ...saved.skillIds,
                                for (final s in newSkills) s.id,
                              ],
                            ),
                      newSkills: newSkills,
                    ),
                  ),
                ),
                child: const Text('open editor'),
              ),
            ),
          ),
        ),
        GoRoute(
          path: '/settings/mcp/server/:id',
          builder: (_, s) => Text('server ${s.pathParameters['id']}'),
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

  Future<void> tapTest(WidgetTester tester) async {
    final button = find.text('Test');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await settle(tester);
  }

  group('REQ-31: Test this agent', () {
    testWidgets('opens a new chat with the agent selected and its options '
        'applied, and no test page', (tester) async {
      final router = await pumpEditor(
        tester,
        const Agent(
          id: 'a',
          name: 'Notes',
          surface: AgentSurface.chat,
          systemPrompt: 'Take notes.',
          settings: AgentSettings(temperatureSet: true, temperature: 1.3),
        ),
      );
      final before = c.read(chatControllerProvider.notifier).currentSessionId;
      await tapTest(tester);
      expect(find.byType(AgentEditorScreen), findsNothing);
      expect(find.text('chat page'), findsOneWidget);
      expect(router.routerDelegate.currentConfiguration.uri.toString(), '/');
      final chat = c.read(chatControllerProvider);
      expect(chat.agentId, 'a');
      expect(chat.temperature, 1.3);
      expect(chat.messages, isEmpty);
      expect(
        c.read(chatControllerProvider.notifier).currentSessionId,
        isNot(before),
      );
      await finish(tester);
    });

    testWidgets('a Draw agent has it too, and it opens Draw with the agent '
        'selected', (tester) async {
      final router = await pumpEditor(
        tester,
        const Agent(
          id: 'd',
          name: 'Sketches',
          surface: AgentSurface.draw,
          promptPrefix: 'Pencil sketch.',
        ),
      );
      await tapTest(tester);
      expect(find.byType(AgentEditorScreen), findsNothing);
      expect(find.text('draw page'), findsOneWidget);
      expect(
        router.routerDelegate.currentConfiguration.uri.toString(),
        '/draw',
      );
      expect(c.read(drawAgentIdProvider), 'd');
      expect(c.read(chatControllerProvider).agentId, isNull);
      await finish(tester);
    });

    testWidgets('with unsaved edits it asks "Save changes?" first; Save saves '
        'them and tests the saved agent, dismissing stays', (tester) async {
      await pumpEditor(
        tester,
        const Agent(
          id: 'a',
          name: 'Notes',
          surface: AgentSurface.chat,
          systemPrompt: 'Take notes.',
        ),
      );
      await tester.enterText(
        find.widgetWithText(TextField, en.agentName),
        'Better notes',
      );
      await tapTest(tester);
      expect(find.text(en.agentUnsavedTitle), findsOneWidget);
      // Dismissed: nothing is saved and the editor stays.
      await tester.tapAt(const Offset(4, 4));
      await settle(tester);
      expect(find.byType(AgentEditorScreen), findsOneWidget);
      expect(c.read(agentLibraryProvider).agent('a')?.name, 'Notes');

      await tapTest(tester);
      await tester.tap(find.widgetWithText(FilledButton, en.actionSave));
      await settle(tester);
      expect(find.text('chat page'), findsOneWidget);
      expect(c.read(agentLibraryProvider).agent('a')?.name, 'Better notes');
      expect(c.read(chatControllerProvider).agentId, 'a');
      await finish(tester);
    });

    testWidgets('Discard tests the last saved version: the edits are dropped '
        'and the saved agent is selected in a new chat', (tester) async {
      await pumpEditor(
        tester,
        const Agent(
          id: 'a',
          name: 'Notes',
          surface: AgentSurface.chat,
          systemPrompt: 'Take notes.',
          settings: AgentSettings(temperatureSet: true, temperature: 1.3),
        ),
      );
      await tester.enterText(
        find.widgetWithText(TextField, en.agentName),
        'Better notes',
      );
      await tapTest(tester);
      await tester.tap(find.widgetWithText(TextButton, en.agentDiscard));
      await settle(tester);
      expect(find.byType(AgentEditorScreen), findsNothing);
      expect(find.text('chat page'), findsOneWidget);
      expect(c.read(agentLibraryProvider).agent('a')?.name, 'Notes');
      final chat = c.read(chatControllerProvider);
      expect(chat.agentId, 'a');
      expect(chat.temperature, 1.3);
      await finish(tester);
    });

    testWidgets('a never-saved agent: Discard closes the editor and tests '
        'nothing', (tester) async {
      final router = await pumpEditor(
        tester,
        const Agent(id: 'a', name: 'Notes', surface: AgentSurface.chat),
        fresh: true,
      );
      await tester.enterText(
        find.widgetWithText(TextField, en.agentName),
        'Draft',
      );
      await tapTest(tester);
      await tester.tap(find.widgetWithText(TextButton, en.agentDiscard));
      await settle(tester);
      // Closed, back on the page it was opened from; nothing selected or saved.
      expect(find.byType(AgentEditorScreen), findsNothing);
      expect(find.text('open editor'), findsOneWidget);
      expect(find.text('chat page'), findsNothing);
      expect(
        router.routerDelegate.currentConfiguration.uri.toString(),
        '/start',
      );
      expect(c.read(chatControllerProvider).agentId, isNull);
      expect(
        c.read(agentLibraryProvider).agents.where((a) => a.name == 'Draft'),
        isEmpty,
      );
      await finish(tester);
    });
  });

  group('REQ-32: the editor\'s MCP servers section', () {
    final notes = McpServerConfig(
      id: 'n',
      title: 'Notes server',
      url: 'https://notes.invalid/mcp',
      createdAt: DateTime(2026),
    );
    final docs = McpServerConfig(
      id: 'g',
      galleryId: 'context7',
      title: 'Context7',
      url: 'https://mcp.context7.com/mcp',
      createdAt: DateTime(2026, 2),
    );

    testWidgets('lists the agent\'s servers right under Skills, not under '
        'Web search', (tester) async {
      await pumpEditor(
        tester,
        const Agent(
          id: 'a',
          name: 'Notes',
          surface: AgentSurface.chat,
          systemPrompt: 'Take notes.',
          settings: AgentSettings(tools: {'mcp:n': true, 'mcp:gone': false}),
        ),
        servers: [notes, docs],
      );
      // Settings keeps one tool row: Web search.
      expect(find.byType(SegmentedButton<int>), findsOneWidget);
      // Section labels are drawn in capitals ("SKILLS").
      final skills = tester
          .getTopLeft(find.text(en.agentSectionSkills.toUpperCase()))
          .dy;
      final section = find.text('MCP SERVERS');
      expect(section, findsOneWidget);
      final header = tester.getTopLeft(section).dy;
      expect(header, greaterThan(skills));
      expect(
        header,
        greaterThan(
          tester.getTopLeft(find.text(en.agentAddFromLibrary).first).dy,
        ),
      );
      // The agent's servers only: Context7 isn't in it.
      expect(find.text('Notes server'), findsOneWidget);
      expect(find.text('Context7'), findsNothing);
      expect(
        tester.getTopLeft(find.text('Notes server')).dy,
        greaterThan(header),
      );
      expect(find.text('On in chats with this agent'), findsOneWidget);
      // One the agent names that isn't on this device: kept, and marked
      // (owner, 2026-11-18, REG-276.2).
      expect(find.text(en.mcpAgentServerUnknown('gone')), findsOneWidget);
      expect(find.text(en.mcpAgentServerNotAdded), findsOneWidget);
      // Both add rows read Add from library (owner, 2026-11-21).
      expect(find.text(en.agentAddFromLibrary), findsNWidgets(2));
      await finish(tester);
    });

    testWidgets('adds a server turned on, turns one off, removes one, and '
        'Edit opens the server\'s page', (tester) async {
      final router = await pumpEditor(
        tester,
        const Agent(
          id: 'a',
          name: 'Notes',
          surface: AgentSurface.chat,
          systemPrompt: 'Take notes.',
          settings: AgentSettings(tools: {'mcp:n': true}),
        ),
        servers: [notes, docs],
      );
      await tester.tap(find.text(en.agentAddFromLibrary).last);
      await settle(tester);
      // The picker lists only what the agent doesn't have.
      final sheet = find.byType(BottomSheet);
      expect(
        find.descendant(of: sheet, matching: find.text('Notes server')),
        findsNothing,
      );
      await tester.tap(
        find.descendant(of: sheet, matching: find.text('Context7')),
      );
      await settle(tester);
      expect(find.text('Context7'), findsOneWidget);
      expect(find.text('On in chats with this agent'), findsNWidgets(2));

      // Off for the agent: Notes stays listed.
      await tester.tap(
        find.bySemanticsLabel('Use Notes server in chats with this agent'),
      );
      await tester.pump();
      expect(find.text('Off in chats with this agent'), findsOneWidget);

      // Removed: back to the chat's own choice.
      final remove = find.descendant(
        of: find.widgetWithText(ListTile, 'Context7'),
        matching: findTooltip(en.agentRemoveSkill),
      );
      await tester.tap(remove);
      await tester.pump();
      expect(find.text('Context7'), findsNothing);

      await tester.tap(
        find.descendant(
          of: find.widgetWithText(ListTile, 'Notes server'),
          matching: findTooltip('Edit server'),
        ),
      );
      await settle(tester);
      expect(find.text('server n'), findsOneWidget);
      router.pop();
      await settle(tester);

      await tester.tap(find.text(en.actionSave).first);
      await settle(tester);
      expect(c.read(agentLibraryProvider).agent('a')?.settings.tools, {
        'mcp:n': false,
      });
      await finish(tester);
    });
  });

  // Each skill and server is a row of the card, divided from the next as in
  // the chat's Skills and MCP servers sheets; a row and an add row highlight
  // across the card, edge to edge, where the pointer rests (owner,
  // 2026-11-21).
  group('rows and add rows across the card', () {
    final notes = McpServerConfig(
      id: 'n',
      title: 'Notes server',
      url: 'https://notes.invalid/mcp',
      createdAt: DateTime(2026),
    );
    final docs = McpServerConfig(
      id: 'd',
      title: 'Docs server',
      url: 'https://docs.invalid/mcp',
      createdAt: DateTime(2026, 2),
    );

    Future<GoRouter> pumpWithRows(WidgetTester tester) async {
      await tester.runAsync(() async {
        final loader = c.read(agentLoaderProvider);
        for (final (id, name) in [('s1', 'Cite sources'), ('s2', 'Be brief')]) {
          await loader.saveSkill(
            Skill(id: id, name: name, instructions: '$name.'),
          );
        }
      });
      return pumpEditor(
        tester,
        const Agent(
          id: 'a',
          name: 'Notes',
          surface: AgentSurface.chat,
          systemPrompt: 'Take notes.',
          skillIds: ['s1', 's2'],
          settings: AgentSettings(tools: {'mcp:n': true, 'mcp:d': false}),
        ),
        servers: [notes, docs],
      );
    }

    Finder cardOf(String row) => find
        .ancestor(of: find.text(row), matching: find.byType(SettingsCard))
        .first;

    /// [row]'s own tap and focus: its ListTile's, or the 72 px row's around
    /// it whose highlight fills the row (a server row's since the owner's
    /// XC-72.1 A, 2026-11-28).
    ({VoidCallback? onTap, FocusNode? focusNode}) rowTap(
      WidgetTester tester,
      String row,
    ) {
      final tile = find.widgetWithText(ListTile, row);
      final filled = find.ancestor(
        of: tile,
        matching: find.byType(FilledMinRow),
      );
      if (filled.evaluate().isNotEmpty) {
        final r = tester.widget<FilledMinRow>(filled.first);
        return (onTap: r.onTap, focusNode: r.focusNode);
      }
      final t = tester.widget<ListTile>(tile);
      return (onTap: t.onTap, focusNode: t.focusNode);
    }

    testWidgets('rows are divided, fill the card and highlight square', (
      tester,
    ) async {
      await pumpWithRows(tester);
      for (final (rows, add) in [
        (['Cite sources', 'Be brief'], 0),
        (['Notes server', 'Docs server'], 1),
      ]) {
        final card = cardOf(rows.first);
        // The card's border is drawn over its rows, not around them.
        final inner = tester.getSize(card).width;
        // A divider between the rows and one above the add row.
        expect(
          find.descendant(of: card, matching: find.byType(Divider)),
          findsNWidgets(rows.length),
          reason: rows.first,
        );
        for (final row in rows) {
          final tile = find.widgetWithText(ListTile, row);
          expect(tester.getSize(tile).width, inner, reason: row);
          expect(rowTap(tester, row).onTap, isNotNull, reason: row);
          expect(
            ListTileTheme.of(tester.element(tile)).shape,
            const RoundedRectangleBorder(),
            reason: row,
          );
        }
        final addRow = find
            .widgetWithText(TextButton, en.agentAddFromLibrary)
            .at(add);
        expect(tester.getSize(addRow).width, inner);
        expect(
          tester.widget<TextButton>(addRow).style?.shape?.resolve({}),
          const RoundedRectangleBorder(),
        );
      }
      await finish(tester);
    });

    testWidgets('a skill row opens the skill; a server row turns it on or '
        'off; Tab still goes to the row\'s controls', (tester) async {
      await pumpWithRows(tester);
      await tester.tap(find.text('Notes server'));
      await tester.pump();
      expect(find.text('Off in chats with this agent'), findsNWidgets(2));
      for (final row in ['Cite sources', 'Notes server']) {
        expect(
          rowTap(tester, row).focusNode?.skipTraversal,
          isTrue,
          reason: row,
        );
      }
      await tester.tap(find.text('Cite sources'));
      await settle(tester);
      expect(find.byType(SkillEditorScreen), findsOneWidget);
      await finish(tester);
    });

    testWidgets('a new skill not saved yet has no editor to open: its row '
        'does nothing, as its Edit is greyed', (tester) async {
      await pumpEditor(
        tester,
        const Agent(
          id: 'a',
          name: 'Notes',
          surface: AgentSurface.chat,
          systemPrompt: 'Take notes.',
        ),
        newSkills: const [
          Skill(id: 'new-1', name: 'Fresh skill', instructions: 'Be fresh.'),
        ],
      );
      final tile = find.widgetWithText(ListTile, 'Fresh skill');
      expect(find.text(en.agentNewSkillDraft), findsOneWidget);
      expect(tester.widget<ListTile>(tile).onTap, isNull);
      await tester.tap(find.text('Fresh skill'));
      await settle(tester);
      expect(find.byType(SkillEditorScreen), findsNothing);
      await finish(tester);
    });
  });
}

/// Lets the route's transition end and what it reads from the database
/// arrive.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
  await tester.pumpAndSettle();
}
