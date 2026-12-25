import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/services/mcp/mcp_providers.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:buddy/ui/widgets/min_row_height.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// XC-72.1 A (owner, 2026-11-28): every library row's press, hover and
/// focus highlight fills its 72 px row, as MCP servers' rows' do: the agent
/// editor's MCP rows too (XC-61.4 A's third place). Agents' and Skills'
/// rows: test/layer_spacing_libraries_test.dart.
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  testWidgets("the agent editor's MCP row shorter than 72 px highlights its "
      'whole 72 px row; a tap there still turns the server on or off', (
    tester,
  ) async {
    // As r80_agents_layout_test's IMP-45 row beside its switch: Chinese in
    // a 600 px window at the largest text size, where the row's title and
    // line take ListTile's compact branch, 71 px tall.
    tester.view.physicalSize = const Size(600, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        mcpServersProvider.overrideWith(
          (ref) => Stream.value([
            McpServerConfig(
              id: 'one',
              title: '笔记',
              url: 'https://notes.invalid/mcp',
              createdAt: DateTime(2026),
            ),
          ]),
        ),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const AgentEditorScreen(
          agent: Agent(
            id: 'a',
            name: 'Researcher',
            surface: AgentSurface.chat,
            settings: AgentSettings(tools: {'mcp:one': true}),
          ),
        ),
        locale: const Locale('zh'),
        theme: AppTheme.light(
          themeSize: 20,
          font: const AppFont(family: 'Roboto'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final tile = find.ancestor(
      of: find.text('笔记'),
      matching: find.byType(ListTile),
    );
    final slot = tester.getRect(
      find.ancestor(of: tile, matching: find.byType(MinRowHeight)),
    );
    expect(tester.getSize(tile).height, lessThan(72));
    expect(slot.height, 72);
    // The InkWell a tap on the row goes to: the tile's own when it has an
    // onTap, else the row's around it.
    final own = find.descendant(of: tile, matching: find.byType(InkWell)).first;
    final InkWell row;
    final Rect highlight;
    if (tester.widget<InkWell>(own).onTap != null) {
      row = tester.widget<InkWell>(own);
      highlight = tester.getRect(own);
    } else {
      final around = find
          .ancestor(
            of: tile,
            matching: find.byWidgetPredicate(
              (w) => w is InkWell && w.onTap != null,
            ),
          )
          .first;
      row = tester.widget<InkWell>(around);
      highlight = tester.getRect(around);
    }
    expect(highlight, slot);
    // The row keeps its own focus, out of Tab's way (REG-275 A).
    expect(row.focusNode, isNotNull);
    expect(row.focusNode!.skipTraversal, isTrue);
    // The 0.5 px above the tile now answers too: the server goes off.
    bool on() => tester
        .widget<AppSwitch>(
          find.descendant(of: tile, matching: find.byType(AppSwitch)),
        )
        .value;
    expect(on(), isTrue);
    await tester.tapAt(Offset(slot.left + 40, slot.top + 0.25));
    await tester.pumpAndSettle();
    expect(on(), isFalse);
    await tester.pumpWidget(const SizedBox());
  });
}
