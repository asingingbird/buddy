import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/skill_choice.dart';
import 'package:buddy/features/chat/chat_skills.dart';
import 'package:buddy/features/chat/mcp_tool_widgets.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// A row of the Skills sheet, and of the MCP servers sheet, is read once by a
/// screen reader: its name, its details and the switch's state, without the
/// name a second time from the switch.
void main() {
  String rowLabel(WidgetTester tester, String name) => tester
      .getSemantics(
        find
            .ancestor(
              of: find.text(name),
              matching: find.byType(MergeSemantics),
            )
            .first,
      )
      .label;

  testWidgets('a Skills sheet row reads the skill\'s name once', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    await tester.runAsync(() async {
      await c
          .read(agentRepoProvider)
          .upsertSkill(
            const Skill(
              id: 'cite',
              name: 'Cite sources',
              description: 'Link every claim',
              instructions: 'Cite.',
            ),
          );
      await c.read(agentRegistryProvider.notifier).refresh();
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: l10nHost(
          SkillsSheet(
            config: SkillsSheetConfig(
              choice: SkillChoice.none,
              hint: 'hint',
              onChanged: (_, _) {},
              onReset: () {},
            ),
          ),
          scaffold: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final label = rowLabel(tester, 'Cite sources');
    expect('Cite sources'.allMatches(label).length, 1, reason: label);
    expect(label, contains('Link every claim'));
    await tester.pumpWidget(const SizedBox());
    handle.dispose();
    await tester.runAsync(() async {
      c.dispose();
      await db.close();
    });
  });

  testWidgets('an MCP servers sheet row reads the server\'s name once', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final c = ProviderContainer(
      overrides: [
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
    addTearDown(c.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: l10nHost(
          McpToolsSheet(
            selected: const <String>{},
            incognito: false,
            onChanged: (_, _) {},
          ),
          scaffold: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final label = rowLabel(tester, 'Context7');
    expect('Context7'.allMatches(label).length, 1, reason: label);
    handle.dispose();
  });
}
