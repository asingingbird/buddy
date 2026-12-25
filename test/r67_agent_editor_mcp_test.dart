import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/workshop/changes_pane.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/mcp/mcp_providers.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// UNC-318: the agent editor opened before the MCP server list has loaded (a
/// cold start straight into Settings › Agents) doesn't mark the agent's
/// servers missing while it waits; once the list arrives it shows each one by
/// name, and only a server that really isn't here as missing. Since the
/// owner's request 32 (2026-11-16) those are the rows of the editor's MCP
/// SERVERS section (a ListTile per server), not rows under Web search. The
/// Workshop's changes pane (REG-263 line 40) leaves the servers out of a
/// proposal's settings until then, rather than naming them "MCP server".
void main() {
  testWidgets('UNC-318: no missing MCP server rows while the list loads', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final servers = StreamController<List<McpServerConfig>>();
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        mcpServersProvider.overrideWith((ref) => servers.stream),
      ],
    );
    final agent = await tester.runAsync(() async {
      await c.read(providersControllerProvider.future);
      await c.read(agentRegistryProvider.future);
      // The names servers deleted here had, which a missing row waits for
      // (REG-276.2).
      await c.read(mcpDeletedServerNamesProvider.future);
      return c
          .read(agentLoaderProvider)
          .saveAgent(
            const Agent(
              id: 'a',
              name: 'A',
              surface: AgentSurface.chat,
              systemPrompt: 'Take notes.',
              settings: AgentSettings(tools: {'mcp:n': true, 'mcp:gone': true}),
            ),
          );
    });
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(c, AgentEditorScreen(agent: agent)),
    );
    final l10n = lookupAppLocalizations(const Locale('en'));
    // The MCP SERVERS section's card (the one with its add button) and the
    // server rows in it.
    final section = find.ancestor(
      of: find.text(l10n.agentAddMcpServer).last,
      matching: find.byType(SettingsCard),
    );
    final rows = find.descendant(of: section, matching: find.byType(ListTile));
    Finder row(String title) => find.ancestor(
      of: find.text(title),
      matching: find.descendant(of: section, matching: find.byType(ListTile)),
    );
    for (var i = 0; i < 5; i++) {
      expect(find.text(l10n.chatWebToggle), findsWidgets, reason: 'frame $i');
      expect(
        find.text(l10n.mcpChatTools.toUpperCase()),
        findsOneWidget,
        reason: 'frame $i',
      );
      expect(rows, findsNothing, reason: 'frame $i');
      expect(find.textContaining(l10n.mcpAgentServerUnknown('')), findsNothing);
      expect(find.text(l10n.mcpAgentServerNotAdded), findsNothing);
      await tester.pump();
    }

    servers.add([
      McpServerConfig(
        id: 'n',
        title: 'Notes',
        url: 'https://notes.invalid/mcp',
        createdAt: DateTime(2026),
      ),
    ]);
    await tester.pump();
    await tester.pump();
    expect(rows, findsNWidgets(2));
    expect(row('Notes'), findsOneWidget);
    expect(
      find.descendant(
        of: row('Notes'),
        matching: find.text(l10n.agentMcpServerOn),
      ),
      findsOneWidget,
    );
    expect(row(l10n.mcpAgentServerUnknown('gone')), findsOneWidget);
    // Greyed, "Not added" (owner, 2026-11-18, REG-276.2).
    expect(
      find.descendant(
        of: row(l10n.mcpAgentServerUnknown('gone')),
        matching: find.text(l10n.mcpAgentServerNotAdded),
      ),
      findsOneWidget,
    );
    expect(find.text(l10n.mcpAgentServerNotAdded), findsOneWidget);
    // Settings keeps one three-way row of its own (Web search); none per
    // server (owner, 2026-11-16, request 32).
    expect(find.byType(SegmentedButton<int>), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      c.dispose();
      await servers.close();
      await db.close();
    });
  });

  testWidgets('REG-263 line 40: the Workshop changes pane names no MCP '
      'server "MCP server" while the list loads', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final servers = StreamController<List<McpServerConfig>>();
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        mcpServersProvider.overrideWith((ref) => servers.stream),
      ],
    );
    const tools = {'mcp:n': true};
    final agent = (await tester.runAsync(() async {
      await c.read(providersControllerProvider.future);
      await c.read(agentRegistryProvider.future);
      return c
          .read(agentLoaderProvider)
          .saveAgent(
            const Agent(
              id: 'a',
              name: 'A',
              surface: AgentSurface.chat,
              systemPrompt: 'Take notes.',
              settings: AgentSettings(tools: tools),
            ),
          );
    }))!;
    c.listen(workshopControllerProvider, (_, _) {});
    final snapshot = AgentSchema.emitAgent(agent, includeModel: false);
    final proposal = ProposalPart(
      id: 'p',
      summary: 'Warmer',
      baseSnapshot: snapshot,
      document: {
        ...snapshot,
        'agent': {
          ...(snapshot['agent']! as Map).cast<String, Object?>(),
          'settings': {'temperature': 0.9, 'tools': tools},
        },
      },
    );
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        Scaffold(
          body: ChangesPane(
            proposal: proposal,
            onApply: (_) async {},
            onDiscard: () {},
            onOpenInEditor: (_) {},
          ),
        ),
      ),
    );
    final l10n = lookupAppLocalizations(const Locale('en'));
    final serverLine = find.textContaining('${l10n.agentTools} ·');
    for (var i = 0; i < 5; i++) {
      expect(
        find.textContaining(l10n.chatTemperature),
        findsWidgets,
        reason: 'frame $i',
      );
      expect(find.textContaining(l10n.mcpAgentServerUnknown('')), findsNothing);
      expect(serverLine, findsNothing, reason: 'frame $i');
      await tester.pump();
    }

    servers.add([
      McpServerConfig(
        id: 'n',
        title: 'Notes',
        url: 'https://notes.invalid/mcp',
        createdAt: DateTime(2026),
      ),
    ]);
    await tester.pump();
    await tester.pump();
    // Unchanged, so shown once as context beside the changed temperature.
    expect(find.textContaining('${l10n.agentTools} · Notes'), findsWidgets);
    expect(find.textContaining(l10n.mcpAgentServerUnknown('')), findsNothing);
    // Let the Workshop controller's first reads finish, in both clocks,
    // before the database closes under them.
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      c.dispose();
      // Nothing listens any more, so the close is never delivered.
      unawaited(servers.close());
      await db.close();
    });
  });
}
