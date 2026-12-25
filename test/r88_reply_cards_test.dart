import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/mcp_tool_widgets.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/searches_block.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// The owner's REPLY-1 A (2026-11-20): the cards at a reply's top, Web
/// access and MCP tools, look alike. Each keeps its own icon; every row is
/// one 24 px line of a status icon, the text and, at the end in one shared
/// column, the source; an MCP row also has a chevron, whose slot a web row
/// keeps empty. An MCP row shows its tool and, at the end, its server, a
/// declined or stopped call saying so first ("Declined · GitHub"). The words
/// are written out, so a test can't pass through the keys.
void main() {
  // The app's fonts, so the rows wrap as they do for a user.
  setUpAll(() => loadRealFonts(materialIcons: true));

  const searches = [
    SearchEntry(query: 'riverpod 3 migration', ok: true, engine: 'tavily'),
    SearchEntry(
      query: 'https://riverpod.dev/docs/whats_new',
      ok: true,
      engine: 'web_fetch',
    ),
  ];
  const steps = [
    ToolStep(
      serverId: 'c7',
      server: 'Context7',
      tool: 'query-docs',
      ok: true,
      input: {'query': 'ref.mounted'},
      output: '{}',
    ),
    ToolStep(
      serverId: 'gh',
      server: 'GitHub',
      tool: 'search_issues',
      ok: false,
      declined: true,
    ),
    ToolStep(
      serverId: 'fs',
      server: 'Files',
      tool: 'read_file',
      ok: false,
      stopped: true,
    ),
  ];

  Future<void> pump(WidgetTester tester, String lang) async {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nHost(
        const Padding(
          padding: EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              SearchesBlock(searches: searches, fontSize: 13),
              McpToolStepsBlock(
                steps: steps,
                fontSize: 13,
                replyFontSize: 15,
                initiallyExpanded: true,
              ),
            ],
          ),
        ),
        locale: Locale(lang),
        theme: AppTheme.light(),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    // Open the web card too.
    await tester.tap(find.byType(ExpansionTile).first);
    await tester.pumpAndSettle();
  }

  for (final (lang, header, declined, stopped, engine) in [
    (
      'en',
      'MCP tools · 3 calls',
      'Declined · GitHub',
      'Stopped · Files',
      'Tavily',
    ),
    ('zh', 'MCP 工具 · 3 次调用', '已拒绝 · GitHub', '已停止 · Files', 'Tavily'),
  ]) {
    group(lang, () {
      testWidgets('the MCP card is named and counted as the web card is, '
          'each with its own icon', (tester) async {
        await pump(tester, lang);
        expect(find.text(header), findsOneWidget);
        expect(find.byIcon(AppIcons.webSearch), findsOneWidget);
        expect(find.byIcon(AppIcons.mcpServers), findsOneWidget);
      });

      testWidgets('an MCP row is its tool, then its server at the end; a '
          'declined or stopped call says so first', (tester) async {
        await pump(tester, lang);
        for (final (tool, source) in [
          ('query-docs', 'Context7'),
          ('search_issues', declined),
          ('read_file', stopped),
        ]) {
          final name = tester.getRect(find.text(tool));
          final end = tester.getRect(find.text(source));
          expect(end.left, greaterThan(name.right), reason: source);
          expect(end.center.dy, closeTo(name.center.dy, 2), reason: source);
        }
        expect(find.textContaining('Context7 ·'), findsNothing);
        expect(find.textContaining('GitHub · search'), findsNothing);
      });

      testWidgets('every row is a 24 px line; an MCP row is its whole '
          'target', (tester) async {
        await pump(tester, lang);
        for (final text in [
          'riverpod 3 migration',
          'query-docs',
          'search_issues',
          'read_file',
        ]) {
          final row = find
              .ancestor(of: find.text(text), matching: find.byType(Align))
              .first;
          expect(tester.getSize(row).height, 24, reason: text);
        }
        for (final tool in ['query-docs', 'search_issues', 'read_file']) {
          final target = find.ancestor(
            of: find.text(tool),
            matching: find.byType(InkWell),
          );
          expect(tester.getSize(target.first).height, 24, reason: tool);
        }
      });

      testWidgets("the sources line up in one column, before the MCP rows' "
          'chevrons', (tester) async {
        await pump(tester, lang);
        final webEnd = tester.getRect(find.text(engine)).right;
        for (final source in ['Context7', declined, stopped]) {
          expect(
            tester.getRect(find.text(source)).right,
            closeTo(webEnd, 0.5),
            reason: source,
          );
        }
        final chevrons = find.byIcon(AppIcons.chevron);
        expect(chevrons, findsNWidgets(3));
        for (final i in [0, 1, 2]) {
          expect(tester.getRect(chevrons.at(i)).left, greaterThan(webEnd));
        }
      });
    });
  }
}
