import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show ToolApprovalPolicy;
import 'package:buddy/features/agents/agents_search_row.dart';
import 'package:buddy/features/settings/mcp/mcp_widgets.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:buddy/services/settings/ui_font_provider.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/side_app.dart';

/// Round 75, the owner's answers of 2026-11-16:
///
/// * REG-267 line 17 A: Settings' approval hints speak of "the chat" (no
///   chat is open there), and a tool Buddy reviewed as read-only, on Ask
///   when risky, has one line saying it never asks instead of two.
/// * REG-267 line 16 A and the owner's note: the Skills texts name Draw,
///   and the MCP servers texts say what an MCP server is ("mcp servers are
///   not just context7, github"), in words that fit the Settings row at
///   320 px.
/// * XC-58 line 1 A: on a phone on its side, the library pages' sentences
///   and the MCP servers intro keep clear of a side button bar, as the
///   search row does.
void main() {
  setUpAll(loadRealFonts);

  const locales = [Locale('en'), Locale('zh')];

  /// The app's text in Roboto, as an Android phone draws it (the cards'
  /// renders did the same); the theme's own font is the test font here.
  final roboto = [
    appFontProvider.overrideWithValue(const AppFont(family: 'Roboto')),
  ];

  group('REG-267.17: the approval hints', () {
    final tool = McpToolInfo(
      name: 'query-docs',
      title: 'Query Documentation',
      description: 'Looks up library documentation.',
      inputSchema: const {'type': 'object'},
    );

    /// The approval help under the tool's Approval picker: its lines.
    Future<List<String>> help(
      WidgetTester tester, {
      required Locale locale,
      required ToolApprovalPolicy approval,
      required bool reviewed,
    }) async {
      await tester.pumpWidget(
        l10nHost(
          ListView(
            children: [
              McpToolTile(
                tool: tool,
                policy: tool.policy(on: true, approval: approval),
                reviewedReadOnly: reviewed,
                onChanged: (_) {},
              ),
            ],
          ),
          locale: locale,
          theme: AppTheme.light(),
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
      final l10n = lookupAppLocalizations(locale);
      final lines = [
        l10n.mcpSettingsApprovalAskWhenRiskyHint,
        l10n.mcpSettingsApprovalAlwaysAllowHint,
        l10n.mcpSettingsReviewedReadOnly,
        l10n.mcpSettingsReviewedNeverAsks,
      ];
      // The help is one text, its lines joined.
      final shown = [
        for (final text in tester.widgetList<Text>(find.byType(Text)))
          if (text.data case final data?
              when lines.any((line) => data.split('\n').contains(line)))
            data,
      ];
      expect(shown, hasLength(lessThanOrEqualTo(1)));
      return shown.isEmpty ? const [] : shown.single.split('\n');
    }

    for (final locale in locales) {
      final l10n = lookupAppLocalizations(locale);

      testWidgets('a reviewed tool on Ask when risky has one line: it never '
          'asks ($locale)', (tester) async {
        // Before: the Ask when risky line ("…then asks first. Tools Buddy
        // reviewed as read-only never ask.") over "Buddy reviewed this tool
        // as read-only."
        expect(
          await help(
            tester,
            locale: locale,
            approval: ToolApprovalPolicy.askWhenRisky,
            reviewed: true,
          ),
          [l10n.mcpSettingsReviewedNeverAsks],
        );
      });

      testWidgets('a reviewed tool keeps "reviewed as read-only" on Always ask '
          'and Always allow ($locale)', (tester) async {
        expect(
          await help(
            tester,
            locale: locale,
            approval: ToolApprovalPolicy.alwaysAsk,
            reviewed: true,
          ),
          [l10n.mcpSettingsReviewedReadOnly],
        );
        expect(
          await help(
            tester,
            locale: locale,
            approval: ToolApprovalPolicy.alwaysAllow,
            reviewed: true,
          ),
          [
            l10n.mcpSettingsApprovalAlwaysAllowHint,
            l10n.mcpSettingsReviewedReadOnly,
          ],
        );
      });

      testWidgets('a tool not reviewed reads only what is true of it '
          '($locale)', (tester) async {
        expect(
          await help(
            tester,
            locale: locale,
            approval: ToolApprovalPolicy.askWhenRisky,
            reviewed: false,
          ),
          [l10n.mcpSettingsApprovalAskWhenRiskyHint],
        );
      });
    }

    test('the card\'s words', () {
      final en = lookupAppLocalizations(const Locale('en'));
      final zh = lookupAppLocalizations(const Locale('zh'));
      // With the Custom-server case (owner, 2026-11-18, REG-276.7 A) and an
      // attached file (owner, 2026-11-25, SET-48 A).
      expect(
        en.mcpSettingsApprovalAskWhenRiskyHint,
        'Runs without asking until the chat reads a web page, a search '
        "result, a tool's output or an attached file; then asks first. While "
        "another Custom server's tools are on, it asks from the first "
        'message.',
      );
      expect(
        en.mcpSettingsApprovalAlwaysAllowHint,
        'Runs without asking, even after the chat reads outside content.',
      );
      expect(
        en.mcpSettingsReviewedNeverAsks,
        'Buddy reviewed this tool as read-only, so it never asks.',
      );
      // Word joiners keep each word on one line, as before.
      expect(zh.mcpSettingsApprovalAskWhenRiskyHint, contains('\u2060'));
      expect(
        zh.mcpSettingsApprovalAskWhenRiskyHint.replaceAll('\u2060', ''),
        '在对话读取网页、搜索结果、工具输出或附件之前不询问；之后会先询问。'
        '开着其他自定义服务器的工具时，从第一条消息起就会询问。',
      );
      expect(zh.mcpSettingsApprovalAlwaysAllowHint, contains('\u2060'));
      expect(
        zh.mcpSettingsApprovalAlwaysAllowHint.replaceAll('\u2060', ''),
        '运行前不询问，即使对话已读取外部内容。',
      );
      // Its words kept whole too (owner, 2026-11-18, REG-276.11 A).
      expect(zh.mcpSettingsReviewedNeverAsks, contains('\u2060'));
      expect(
        zh.mcpSettingsReviewedNeverAsks.replaceAll('\u2060', ''),
        'Buddy 已将此工具审核为只读，因此它从不询问。',
      );
    });
  });

  group('REG-267.16: what skills and MCP servers are', () {
    final en = lookupAppLocalizations(const Locale('en'));
    final zh = lookupAppLocalizations(const Locale('zh'));

    test('the Skills texts name Draw, in the card\'s words', () {
      expect(en.skillsSubtitle, 'Know-how for chats, drawings and agents');
      expect(zh.skillsSubtitle, '用于对话、画图和智能体的专业知识');
      expect(
        en.skillsEmpty,
        'No skills yet. A skill is know-how you write once and turn on in a '
        'chat or in Draw, or add to an agent.',
      );
      expect(zh.skillsEmpty, '还没有技能。技能是写一次即可在对话或画图中开启、或者添加到智能体的专业知识。');
    });

    test('the MCP texts say what an MCP server is, naming no server', () {
      expect(
        en.mcpSettingsSubtitle,
        'Online services with tools for chats and agents',
      );
      expect(zh.mcpSettingsSubtitle, '为对话和智能体提供工具的在线服务');
      const what =
          'An MCP server is an online service that gives your chats and '
          'agents tools to use, such as looking up documentation or working '
          'with your apps and files online.';
      const whatZh = 'MCP 服务器是一种在线服务，为你的对话和智能体提供可用的工具，例如查阅文档，或使用你的应用和在线文件。';
      expect(en.mcpSettingsEmpty, 'No MCP servers yet. $what');
      expect(zh.mcpSettingsEmpty, '还没有 MCP 服务器。$whatZh');
      // The intro starts with the same words, then where a chat turns a
      // server on and what Approval does, as before.
      expect(en.mcpSettingsIntro, startsWith('$what A chat uses a server'));
      expect(zh.mcpSettingsIntro, startsWith('$whatZh在对话的“MCP 服务器”中'));
      for (final l10n in [en, zh]) {
        for (final text in [
          l10n.mcpSettingsSubtitle,
          l10n.mcpSettingsIntro,
          l10n.mcpSettingsEmpty,
        ]) {
          expect(text, isNot(contains('Context7')));
          expect(text, isNot(contains('GitHub')));
        }
      }
    });

    /// How many lines [paragraph] draws: runs whose middles share a line
    /// count once, whatever font each is in.
    int lineCount(RenderParagraph paragraph) {
      final boxes =
          paragraph
              .getBoxesForSelection(
                TextSelection(
                  baseOffset: 0,
                  extentOffset: paragraph.text.toPlainText().length,
                ),
              )
              .map((b) => b.toRect())
              .toList()
            ..sort((a, b) => a.center.dy.compareTo(b.center.dy));
      var lines = 0;
      var bottom = double.negativeInfinity;
      for (final box in boxes) {
        if (box.center.dy > bottom) {
          lines++;
          bottom = box.bottom;
        }
      }
      return lines;
    }

    for (final width in [320.0, 390.0]) {
      for (final locale in locales) {
        testWidgets('the Settings rows at $width px fit their subtitles '
            '($locale)', (tester) async {
          final l10n = lookupAppLocalizations(locale);
          final c = await pumpApp(
            tester,
            size: Size(width, 640),
            padding: FakeViewPadding.zero,
            locale: locale,
            overrides: roboto,
          );
          await go(tester, c, '/settings');
          final lines = <String, int>{};
          for (final (name, text) in [
            ('Skills', l10n.skillsSubtitle),
            ('MCP servers', l10n.mcpSettingsSubtitle),
          ]) {
            await tester.scrollUntilVisible(
              find.text(text),
              100,
              scrollable: find.byType(Scrollable).first,
            );
            final paragraph = tester.renderObject<RenderParagraph>(
              find.text(text),
            );
            expect(paragraph.didExceedMaxLines, isFalse, reason: name);
            lines[name] = lineCount(paragraph);
          }
          // The card's counts for Skills (A: English two lines at 320 px,
          // one at 390; Chinese one); MCP servers no more than the two
          // lines its English took at 320 px before, Chinese one.
          final en = locale.languageCode == 'en';
          expect(lines, {
            'Skills': en && width == 320 ? 2 : 1,
            'MCP servers': en && width == 320 ? 2 : 1,
          });
        });
      }
    }
  });

  group('XC-58.1: beside a side button bar, a phone on its side', () {
    const size = Size(844, 390);
    const bar = threeButtonBar;
    const sides = {
      'left': FakeViewPadding(top: 24, left: bar),
      'right': FakeViewPadding(top: 24, right: bar),
    };

    final context7 = McpServerConfig(
      id: 'c7',
      title: 'Context7',
      url: 'https://mcp.context7.com/mcp',
      galleryId: 'context7',
      createdAt: DateTime(2026),
    );

    Rect field(WidgetTester tester) => tester.getRect(
      find.descendant(
        of: find.byType(AgentsSearchRow),
        matching: find.byType(TextField),
      ),
    );

    /// [text] centres under the search field and lies within its span.
    void expectUnderField(WidgetTester tester, String text, String reason) {
      final f = field(tester);
      final rect = tester.getRect(find.text(text));
      expect(
        rect.center.dx,
        moreOrLessEquals(f.center.dx, epsilon: 0.5),
        reason: reason,
      );
      expect(rect.left, greaterThanOrEqualTo(f.left - 0.5), reason: reason);
      expect(rect.right, lessThanOrEqualTo(f.right + 0.5), reason: reason);
    }

    /// Each [McpServerTile]'s marks (its server's logo or glyph, and its ⋮,
    /// which holds Share and Delete since the owner's MENU-1 A, 2026-11-19)
    /// are clear of the bar on [side]: each row built, Context7's and the
    /// built-in GitHub's. A built-in server leads with its logo, an
    /// [SvgPicture]; any other server with an [Icon].
    void expectRowsClear(WidgetTester tester, String side) {
      final icons = find.descendant(
        of: find.byType(McpServerTile),
        matching: find.byWidgetPredicate((w) => w is Icon || w is SvgPicture),
      );
      final rows = find.byType(McpServerTile).evaluate().length;
      expect(rows, greaterThan(0));
      expect(icons, findsNWidgets(2 * rows));
      for (final icon in icons.evaluate()) {
        final r = tester.getRect(find.byWidget(icon.widget));
        if (side == 'left') {
          expect(r.left, greaterThanOrEqualTo(bar), reason: '$icon');
        } else {
          expect(r.right, lessThanOrEqualTo(size.width - bar), reason: '$icon');
        }
      }
    }

    for (final MapEntry(key: side, value: padding) in sides.entries) {
      for (final locale in locales) {
        final l10n = lookupAppLocalizations(locale);

        testWidgets('the library pages\' sentences centre under the search '
            'field, bar on the $side ($locale)', (tester) async {
          final c = await pumpApp(
            tester,
            size: size,
            padding: padding,
            locale: locale,
            overrides: roboto,
          );
          // The field is clear of the bar (XC-46): 64-828 or 16-780.
          await go(tester, c, '/settings/agents');
          final f = field(tester);
          expect((
            f.left,
            f.right,
          ), side == 'left' ? (bar + 16, 828.0) : (16.0, 844 - bar - 16));
          // Before: centred at 422, the window's middle.
          expectUnderField(tester, l10n.agentsEmpty, 'no agents');
          await go(tester, c, '/settings/skills');
          expectUnderField(tester, l10n.skillsEmpty, 'no skills');
          // MCP servers is never empty: Context7 and GitHub are built in
          // (owner, 2026-11-21). Its "No matches" is checked below.
        });

        testWidgets('the MCP servers intro spans the search field, and "No '
            'matches" centres under it, bar on the $side ($locale)', (
          tester,
        ) async {
          final c = await pumpApp(
            tester,
            size: size,
            padding: padding,
            locale: locale,
            overrides: roboto,
            seed: (c) => c.read(mcpServerRepoProvider).upsert(context7),
          );
          await go(tester, c, '/settings/mcp');
          final f = field(tester);
          // Before: 16-828, under the bar on either side.
          final banner = tester.getRect(find.byType(SettingsInfoBanner));
          expect(banner.left, moreOrLessEquals(f.left, epsilon: 0.5));
          expect(banner.right, moreOrLessEquals(f.right, epsilon: 0.5));
          // The row since request 29 (Share and Delete in place of the
          // switch, in a ⋮ since MENU-1 A) stays clear of the bar, as before.
          expectRowsClear(tester, side);
          // The Agents and Skills pages' "No matches", in the same slot.
          await tester.enterText(find.byType(TextField).first, 'zzzz');
          await tester.pumpAndSettle();
          expectUnderField(tester, l10n.historyNoMatches, 'no match');
        });

        testWidgets('at OS text ×2 the MCP server row stays clear of the bar '
            'on the $side ($locale)', (tester) async {
          tester.platformDispatcher.textScaleFactorTestValue = 2;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          final c = await pumpApp(
            tester,
            size: size,
            padding: padding,
            locale: locale,
            overrides: roboto,
            seed: (c) => c.read(mcpServerRepoProvider).upsert(context7),
          );
          await go(tester, c, '/settings/mcp');
          final banner = tester.getRect(find.byType(SettingsInfoBanner));
          expect(
            side == 'left' ? banner.left : size.width - banner.right,
            bar + 16,
          );
          await tester.scrollUntilVisible(
            find.byType(McpServerTile),
            100,
            // The list's, the banner's nearest (the field has its own).
            scrollable: find
                .ancestor(
                  of: find.byType(SettingsInfoBanner),
                  matching: find.byType(Scrollable),
                )
                .first,
          );
          expectRowsClear(tester, side);
        });
      }
    }
  });
}
