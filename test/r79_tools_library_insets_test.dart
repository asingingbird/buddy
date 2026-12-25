import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/features/agents/skills_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_servers_screen.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/mcp/mcp_providers.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _Library extends AgentRegistry {
  @override
  Future<AgentLibrary> build() async => const AgentLibrary(
    skills: [Skill(id: 'skill', name: 'Tutor', description: 'A skill')],
  );
}

void main() {
  for (final server in [false, true]) {
    for (final left in [false, true]) {
      testWidgets(
        'XC-61.3 ${server ? 'MCP' : 'Skills'} side48 ${left ? 'left' : 'right'} follows field edges',
        (tester) async {
          tester.view.physicalSize = const Size(844, 390);
          tester.view.devicePixelRatio = 1;
          tester.view.padding = FakeViewPadding(
            left: left ? 48 : 0,
            right: left ? 0 : 48,
          );
          tester.view.viewPadding = tester.view.padding;
          addTearDown(tester.view.reset);
          final db = AppDatabase(NativeDatabase.memory());
          final container = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              agentRegistryProvider.overrideWith(_Library.new),
              mcpServersProvider.overrideWith(
                (ref) => Stream.value([
                  McpServerConfig(
                    id: 'server',
                    title: 'Tutor',
                    url: 'https://example.org/mcp',
                    createdAt: DateTime(2026),
                  ),
                ]),
              ),
            ],
          );
          addTearDown(container.dispose);
          addTearDown(db.close);
          await tester.pumpWidget(
            l10nProviderHost(
              container,
              server ? const McpServersScreen() : const SkillsScreen(),
              theme: l10nTheme(),
            ),
          );
          await tester.pumpAndSettle();
          final field = tester.getRect(find.byType(TextField));
          final remove = tester.getRect(
            find.ancestor(
              // The row's last button: its ⋮ since MENU-1 A (owner,
              // 2026-11-19), Delete before.
              of: findTooltip('More actions for Tutor'),
              matching: find.byType(IconButton),
            ),
          );
          final tile = tester.getRect(find.byType(ListTile).first);
          expect(remove.right, closeTo(field.right, 0.1));
          expect(tile.left + 16, closeTo(field.left, 0.1));
          await tester.pumpWidget(const SizedBox());
        },
      );
    }
  }
}
