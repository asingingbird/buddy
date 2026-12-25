import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// AGT-42: each of the agent editor's three-way rows (Temperature, Reasoning
/// effort and Web search) is a group named by its row, so a screen reader
/// says which row a "Leave as is", "On" or "Off" is in. Since the owner's
/// request 32 (2026-11-16) each MCP server is a row of the MCP SERVERS
/// section with an on/off switch, not a three-way row: its switch names the
/// server it is for.
void main() {
  late AppDatabase db;
  late ProviderContainer c;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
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
        apiName: 'api-m1',
        displayName: 'Model m1',
        caps: ent.ModelCapabilities(
          tools: true,
          acceptsTemperature: true,
          acceptsReasoningEffort: true,
        ),
      ),
    );
    await c.read(providersControllerProvider.future);
    await c
        .read(mcpServerRepoProvider)
        .upsert(
          McpServerConfig(
            id: 'gh',
            title: 'GitHub',
            url: 'https://api.githubcopilot.com/mcp/',
            createdAt: DateTime(2026),
          ),
        );
    await c
        .read(agentsProvider.notifier)
        .save(
          const Agent(
            id: 'a2',
            name: 'Pinned',
            surface: AgentSurface.chat,
            modelRef: 'p1/m1',
            settings: AgentSettings(
              temperature: 0.3,
              temperatureSet: true,
              tools: {
                AgentToolIds.web: true,
                'mcp:gh': true,
                'mcp:gone': false,
              },
            ),
          ),
        );
    await c.read(agentRegistryProvider.notifier).refresh();
  });

  tearDown(() async {
    await pumpEventQueue();
    c.dispose();
    await db.close();
  });

  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('each segment is in a group named by its row, and each MCP '
        'server switch names its server ($locale)', (tester) async {
      final l10n = lookupAppLocalizations(locale);
      final handle = tester.ensureSemantics();
      tester.view.physicalSize = const Size(390, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          AgentEditorScreen(agent: c.read(agentLibraryProvider).agent('a2')!),
          locale: locale,
          theme: AppTheme.light(),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      final segments = {
        l10n.agentSettingLeave,
        l10n.agentSettingModelDefault,
        l10n.agentSettingSet,
        l10n.agentSettingOn,
        l10n.agentSettingOff,
      };
      // Segments by the first line of the nearest named group around them.
      final byRow = <String, List<String>>{};
      void walk(SemanticsNode node) {
        final d = node.getSemanticsData();
        // A segment's node (its inner node with the same label skipped).
        if (d.flagsCollection.isButton &&
            segments.contains(d.label) &&
            node.parent?.getSemanticsData().label != d.label) {
          var up = node.parent;
          while (up != null && up.getSemanticsData().label.isEmpty) {
            up = up.parent;
          }
          final row = up?.getSemanticsData().label.split('\n').first ?? '';
          byRow.putIfAbsent(row, () => []).add(d.label);
        }
        node.visitChildren((child) {
          walk(child);
          return true;
        });
      }

      walk(tester.getSemantics(find.byType(AgentEditorScreen)));
      final tri = [
        l10n.agentSettingLeave,
        l10n.agentSettingModelDefault,
        l10n.agentSettingSet,
      ];
      final onOff = [
        l10n.agentSettingLeave,
        l10n.agentSettingOn,
        l10n.agentSettingOff,
      ];
      expect(byRow, {
        l10n.chatTemperature: tri,
        l10n.chatReasoningEffort: tri,
        l10n.chatWebToggle: onOff,
      });
      // Each server's switch says which server it is for, and whether it is
      // on (owner, 2026-11-16, request 32).
      final missingName = l10n.mcpAgentServerUnknown('gone');
      for (final (name, on) in [('GitHub', true), (missingName, false)]) {
        final label = l10n.agentUseMcpServer(name);
        final row = find.ancestor(
          of: find.text(name),
          matching: find.byType(ListTile),
        );
        final toggle = find.descendant(
          of: row,
          matching: find.bySemanticsLabel(label),
        );
        expect(toggle, findsOneWidget, reason: name);
        expect(
          tester.getSemantics(toggle),
          isSemantics(label: label, hasToggledState: true, isToggled: on),
          reason: name,
        );
      }
      // The missing server's row says so, under its name (owner,
      // 2026-11-18, REG-276.2).
      expect(
        find.descendant(
          of: find.ancestor(
            of: find.text(missingName),
            matching: find.byType(ListTile),
          ),
          matching: find.text(l10n.mcpAgentServerNotAdded),
        ),
        findsOneWidget,
      );
      handle.dispose();
    });
  }
}
