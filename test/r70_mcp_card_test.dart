import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/mcp_chat_tools.dart';
import 'package:buddy/features/chat/mcp_tool_widgets.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/first_line_icon.dart';
import 'package:buddy/ui/widgets/searches_block.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// The fourteenth review's MCP card choices (owner, 2026-11-15): C67-2 B
/// (Show all under cut arguments), C67-3 A (the waiting line starts where the
/// title does), C67-6 A (a declined page reads Declined in the sources card)
/// and C67-7 A (a row off for a tool-less model: its name, greyed, the reason
/// in a tooltip).
void main() {
  Future<PendingToolApproval> pumpCard(
    WidgetTester tester,
    Map<String, dynamic> input, {
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final pending = PendingToolApproval(
      ToolApprovalRequest.thirdParty(_Tool(), input),
    );
    await tester.pumpWidget(
      l10nHost(
        ListView(children: [McpApprovalCard(pending: pending, fontSize: 16)]),
        locale: locale,
        theme: AppTheme.light(),
        scaffold: true,
      ),
    );
    // The waiting spinner never settles.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    return pending;
  }

  // One line, 19 blank ones, then the private line: 21 drawn lines, 15 cut.
  final body = ['Hi', for (var i = 0; i < 19; i++) '', 'PRIVATE: ghp_x'];
  // Ten labels as indented JSON: 12 lines, 6 cut.
  final labels = [for (var i = 0; i < 10; i++) 'l$i'];
  final long = {'body': body.join('\n'), 'labels': labels};

  Finder valueText(String key) => find.text(mcpArgumentText(long[key]));

  group('C67-2 B: Show all under cut arguments', () {
    testWidgets('says how many lines are cut; a tap shows them all and Show '
        'less folds them again', (tester) async {
      await pumpCard(tester, long);
      final folded = tester.getSize(valueText('body')).height;
      expect(tester.widget<Text>(valueText('body')).maxLines, 6);
      expect(find.text('Show all (21 more lines)'), findsOne);
      expect(find.text('Show less'), findsNothing);

      await tester.tap(find.text('Show all (21 more lines)'));
      await tester.pump();
      expect(tester.widget<Text>(valueText('body')).maxLines, isNull);
      expect(tester.widget<Text>(valueText('labels')).maxLines, isNull);
      final whole = tester.getSize(valueText('body')).height;
      expect(whole / folded * 6, closeTo(21, 0.01));
      expect(find.text('Show all (21 more lines)'), findsNothing);
      expect(find.text('Show less'), findsOne);

      await tester.tap(find.text('Show less'));
      await tester.pump();
      expect(tester.widget<Text>(valueText('body')).maxLines, 6);
      expect(find.text('Show all (21 more lines)'), findsOne);
    });

    testWidgets('the button is a text button, a touch target tall, whose '
        'label starts under the arguments', (tester) async {
      await pumpCard(tester, long);
      final button = find.ancestor(
        of: find.text('Show all (21 more lines)'),
        matching: find.byType(TextButton),
      );
      expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
      expect(
        tester.getTopLeft(find.text('Show all (21 more lines)')).dx,
        tester.getTopLeft(find.text('body')).dx,
      );
      expect(
        tester.getTopLeft(button).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(valueText('labels')).dy),
      );
    });

    testWidgets('drawn lines count: a line that wraps counts each line it '
        'takes', (tester) async {
      final text = List.filled(60, 'word').join(' ');
      await pumpCard(tester, {'q': text});
      final value = find.text(text);
      final folded = tester.getSize(value).height;
      final label = find.textContaining(
        RegExp(r'^Show all \(\d+ more lines\)$'),
      );
      expect(label, findsOne);
      final shown = tester.widget<Text>(label).data!;
      await tester.tap(label);
      await tester.pump();
      final total = (tester.getSize(value).height / folded * 6).round();
      expect(total, greaterThan(6));
      expect(shown, 'Show all (${total - 6} more lines)');
    });

    testWidgets('nothing cut, no button', (tester) async {
      await pumpCard(tester, {'q': 'riverpod', 'n': 3});
      expect(find.textContaining('Show all'), findsNothing);
      expect(find.textContaining('Show less'), findsNothing);
    });

    testWidgets('in Chinese', (tester) async {
      await pumpCard(tester, long, locale: const Locale('zh'));
      expect(find.text('显示全部（还有 21 行）'), findsOne);
      await tester.tap(find.text('显示全部（还有 21 行）'));
      await tester.pump();
      expect(find.text('收起'), findsOne);
    });
  });

  group('C67-3 A: the waiting line starts where the title does', () {
    for (final (locale, title, waiting) in [
      (
        const Locale('en'),
        'Allow Context7 to run Query Documentation?',
        'Waiting for your approval',
      ),
      (const Locale('zh'), '允许 Context7 运行 Query Documentation？', '正在等待你的批准'),
    ]) {
      testWidgets(locale.languageCode, (tester) async {
        await pumpCard(tester, {'q': 'riverpod'}, locale: locale);
        final titleLeft = tester.getTopLeft(find.text(title)).dx;
        expect(tester.getTopLeft(find.text(waiting)).dx, titleLeft);
        final icon = find.byWidgetPredicate(
          (w) => w is FirstLineIcon && w.icon == AppIcons.mcpServers,
        );
        expect(
          tester.getCenter(find.byType(CircularProgressIndicator)).dx,
          tester.getCenter(icon).dx,
        );
      });
    }
  });

  group('C67-6 A: a declined page reads Declined', () {
    Future<void> pumpSources(
      WidgetTester tester,
      List<SearchEntry> searches, {
      Locale locale = const Locale('en'),
    }) async {
      await tester.pumpWidget(
        l10nHost(
          SearchesBlock(searches: searches, fontSize: 14),
          locale: locale,
          theme: AppTheme.light(),
          scaffold: true,
        ),
      );
      await tester.tap(find.byType(ExpansionTile));
      await tester.pumpAndSettle();
    }

    // Built from saved JSON: "no" is the declined mark.
    final declined = SearchEntry.fromJson(const {
      'q': 'https://example.org/riverpod-guide',
      'ok': false,
      'e': 'web_fetch',
      'no': true,
    });
    const read = SearchEntry(
      query: 'Riverpod docs',
      ok: true,
      engine: 'web_fetch',
    );
    const failed = SearchEntry(
      query: 'https://example.org/gone',
      ok: false,
      engine: 'web_fetch',
    );

    Color? iconColor(WidgetTester tester, IconData icon) => tester
        .widget<FirstLineIcon>(
          find.byWidgetPredicate((w) => w is FirstLineIcon && w.icon == icon),
        )
        .color;

    test('saved as "no" and read back', () {
      expect(declined.toJson()['no'], isTrue);
      expect(SearchEntry.fromJson(declined.toJson()).toJson()['no'], isTrue);
      expect(read.toJson().containsKey('no'), isFalse);
    });

    testWidgets('a grey no mark, Declined at its end, counted apart, the '
        'header grey', (tester) async {
      await pumpSources(tester, [declined]);
      expect(find.text('Web access · 1 page declined'), findsOne);
      expect(find.textContaining('read'), findsNothing);
      expect(find.text('Declined'), findsOne);
      expect(find.text('Web'), findsNothing);
      final theme = AppTheme.light();
      expect(iconColor(tester, AppIcons.keyBlocked), theme.colorScheme.outline);
      expect(find.byIcon(AppIcons.statusError), findsNothing);
      expect(iconColor(tester, AppIcons.webSearch), theme.colorScheme.outline);
    });

    testWidgets('beside a page read and one that failed', (tester) async {
      await pumpSources(tester, [read, declined, failed]);
      // The failed page is not counted as read (owner, 2026-11-28,
      // CHAT-57.12 A).
      expect(find.text('Web access · 1 page read · 1 page declined'), findsOne);
      final theme = AppTheme.light();
      // The failed page still turns the header red.
      expect(iconColor(tester, AppIcons.webSearch), theme.colorScheme.error);
      expect(find.text('Declined'), findsOne);
    });

    testWidgets('in Chinese', (tester) async {
      await pumpSources(tester, [declined], locale: const Locale('zh'));
      expect(find.text('联网访问 · 已拒绝打开 1 个网页'), findsOne);
      expect(find.text('已拒绝'), findsOne);
    });
  });

  group('C67-7 A: MCP servers off for a tool-less model', () {
    testWidgets('Chat\'s options card', (tester) async {
      await tester.pumpWidget(
        l10nHost(
          Column(
            children: [
              McpToolsOptionRow(
                servers: [
                  McpServerConfig(
                    id: 'ctx',
                    title: 'Context7',
                    url: 'https://mcp.example',
                    createdAt: DateTime(2026),
                  ),
                ],
                selected: const {},
                toolsOk: false,
                incognito: false,
                onChanged: (_, _) {},
              ),
            ],
          ),
          theme: AppTheme.light(),
          scaffold: true,
        ),
      );
      const reason = "MCP servers (this model can't use tools)";
      final tile = find.byType(ListTile);
      expect(tester.widget<ListTile>(tile).enabled, isFalse);
      expect(tester.widget<ListTile>(tile).subtitle, isNull);
      expect(find.text('MCP servers'), findsOne);
      expect(find.text(reason), findsNothing);
      expect(
        find.ancestor(
          of: tile,
          matching: find.byWidgetPredicate(
            (w) => w is Tooltip && w.message == reason,
          ),
        ),
        findsOne,
      );
      await tester.longPress(tile);
      await tester.pumpAndSettle();
      expect(find.text(reason), findsOne);
    });
  });
}

class _Tool implements ThirdPartyTool {
  @override
  ToolApprovalPolicy get approval => ToolApprovalPolicy.alwaysAsk;
  @override
  String get name => 'Context7__query-docs';
  @override
  String get serverId => 'ctx';
  @override
  String get serverTitle => 'Context7';
  @override
  String get mcpName => 'query-docs';
  @override
  String get toolTitle => 'Query Documentation';
  @override
  bool get readOnly => false;
  @override
  bool get destructiveHint => false;
  @override
  ToolNetwork get network => ToolNetwork.thirdParty;
  @override
  ToolSpec spec(ToolContext ctx) =>
      ToolSpec(name: name, description: '', parameters: const {});
  @override
  Future<ToolResult> run(Map<String, dynamic> input, ToolContext ctx) async =>
      const ToolResult('');

  // Getters the interface gained since (none drawn by the card) read as off.
  @override
  Object? noSuchMethod(Invocation invocation) =>
      invocation.isGetter ? false : super.noSuchMethod(invocation);
}
