import 'package:buddy/domain/search/search.dart';
import 'package:buddy/features/share/share_conversation.dart';
import 'package:buddy/features/share/share_html.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:buddy/ui/widgets/markdown_patch.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html;
import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

const _labels = ShareLabels(
  subtitle: '',
  disclaimer: '',
  footer: '',
  sources: 'Sources',
  codeTitle: 'Code',
  stopped: 'Stopped',
  pictureLeftOut: 'Picture left out',
);
const _citations = {
  1: Citation(title: 'First source', url: 'https://example.com/one'),
  2: Citation(title: 'Second source', url: 'https://example.com/two'),
};

Future<void> _pump(
  WidgetTester tester,
  String source, {
  Map<int, Citation> citations = const {},
}) async {
  await tester.pumpWidget(
    l10nHost(
      Scaffold(
        body: AppMarkdown(data: source, fontSize: 14, citations: citations),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

String _text(WidgetTester tester) => tester
    .widgetList<RichText>(find.byType(RichText))
    .map((widget) => widget.text.toPlainText())
    .join();

void main() {
  for (final source in [
    r'Let $x_1$ and $x_2$ be the roots.',
    r'$$\sum_{i=1}^n a_i$$',
    'https://en.wikipedia.org/wiki/Large_language_model',
    '[report](https://example.com/q3_final_v2.pdf)',
    'Set MAX_RETRY_COUNT to 3.',
    'Set snake_case and other_name.',
    r'\(x_1 + x_2\) and \[a_i + b_i\]',
    '<https://example.com/a_b_c>',
    '[report](https://example.com/a_(b_c)_d "a_b_c")',
    '[report][ref]\n\n[ref]: https://example.com/a_b_c',
    '    x_1 = y_2\n    **中文** _a_b_',
    r'中文\_not emphasis\_中文',
    r'中文\**not bold\**中文',
    '中文snake_case_name中文',
    '_ASCII_ and __bold__',
    '`中文_x_y_` and ``**中文**``',
    '```\nx_1 = y_2\n```\n~~~\n__init__\n~~~',
    r'$中文_x_y$ https://example.com/中文_a_b',
  ]) {
    test('keeps protected content unchanged when source is $source', () {
      final patched = patchMarkdown(source);
      expect(patched, source);
    });
  }

  for (final source in [
    '以下是**2026年（星期四）**主导',
    '理解为：**“一场虽然充满挑战，但极其精彩的史诗级征途。”**',
    '英雄**奥德修斯（Odysseus）**的名字',
    '这是__粗体__字',
    '看**用 `x_y` 表示**吧',
    '前__bold__ 后',
    '前 __bold__后',
    'snake_case 这是__粗体__字',
  ]) {
    test('renders emphasis when historical repair is needed in $source', () {
      final rendered = md.markdownToHtml(patchMarkdown(source));
      expect(rendered, contains('<strong>'));
      expect(rendered, isNot(contains('**')));
    });
  }
  test('renders italics when underscores sit between CJK words', () {
    final rendered = md.markdownToHtml(patchMarkdown('这是_斜体_字'));
    expect(rendered, contains('<em>'));
  });

  for (final alt in [
    '<img src=x onerror=alert(1)>',
    '<script>alert(1)</script>',
    'A &amp; B &lt;safe&gt;',
  ]) {
    test('shows alt as text when markdown image alt contains $alt', () {
      final conversation = ShareConversation(
        title: 'Safe share',
        date: DateTime(2026),
        turns: [
          ShareTurn(messageIds: const {'1'}, reply: '![$alt](x)'),
        ],
      );
      final page = html.parse(
        shareHtml(conversation, labels: _labels, images: const {}),
      );
      expect(page.querySelectorAll('.md img, .md script'), isEmpty);
      expect(
        page.querySelector('.md')?.text,
        html
            .parseFragment(alt.replaceAll('<', '&lt;').replaceAll('>', '&gt;'))
            .text,
      );
    });
  }

  for (final source in ['arr[0]', '[2024]', '[1, 2, 3]', '[1-3]']) {
    testWidgets(
      'keeps numeric prose when not all numbers have sources: $source',
      (tester) async {
        await _pump(tester, source, citations: _citations);
        expect(_text(tester), contains(source));
        expect(findTooltip('First source'), findsNothing);
      },
    );
  }
  testWidgets('keeps brackets when reply has no citations', (tester) async {
    await _pump(tester, '[1] and [1, 2]');
    expect(_text(tester), contains('[1] and [1, 2]'));
  });
  for (final source in [
    '[1](https://example.com)',
    '[1][reference]\n\n[reference]: https://example.com',
    '[1]\n\n[1]: https://example.com',
  ]) {
    testWidgets('keeps numeric markdown links when sources exist: $source', (
      tester,
    ) async {
      await _pump(tester, source, citations: _citations);
      expect(findTooltip('First source'), findsNothing);
      expect(_text(tester), isNot(contains('(https://')));
    });
  }
  testWidgets('shows badges when every marker number has a source', (
    tester,
  ) async {
    await _pump(tester, 'Fact [1] and [1, 2].', citations: _citations);
    expect(findTooltip('First source'), findsNWidgets(2));
    expect(findTooltip('Second source'), findsOneWidget);
    expect(_text(tester), isNot(contains('[1')));
  });

  // A range names every source in it: [3-5] is badges 3, 4 and 5, in the
  // reply, in a search of the conversation and on the shared page; a range
  // holding a number with no source stays text (owner, 2026-11-28,
  // CHAT-57.10 A).
  group('a citation range', () {
    final five = {
      for (var n = 1; n <= 5; n++)
        n: Citation(title: 'Source $n', url: 'https://example.com/$n'),
    };
    final noFour = {
      for (final n in [1, 2, 3, 5])
        n: Citation(title: 'Source $n', url: 'https://example.com/$n'),
    };
    List<String> badges(WidgetTester tester) => [
      for (final n in [1, 2, 3, 4, 5])
        if (findTooltip('Source $n').evaluate().isNotEmpty)
          for (final _ in findTooltip('Source $n').evaluate()) '$n',
    ];

    for (final (source, shown) in [
      ('Rates rose in all three regions[3-5].', ['3', '4', '5']),
      ('Rates rose in all three regions [3 - 5].', ['3', '4', '5']),
      ('See [1, 3-5].', ['1', '3', '4', '5']),
      ('See [1-2, 4].', ['1', '2', '4']),
      ('See [3].', ['3']),
      ('See [3, 5].', ['3', '5']),
    ]) {
      testWidgets('$source draws badges ${shown.join(', ')}', (tester) async {
        await _pump(tester, source, citations: five);
        expect(badges(tester), shown);
        expect(_text(tester), isNot(contains('[')));
      });
    }

    for (final source in ['regions[3-5].', 'regions[1-9].', 'regions[2-4].']) {
      testWidgets('$source with no source 4 stays text', (tester) async {
        await _pump(tester, source, citations: noFour);
        expect(_text(tester), contains(source));
        expect(badges(tester), isEmpty);
      });
    }

    test('a search counts the badges as no text, and a range it keeps as '
        'text as text', () {
      expect(
        markdownSearchCount(
          'regions[3-5].',
          '4',
          citationNumbers: {1, 2, 3, 4, 5},
        ),
        0,
      );
      expect(
        markdownSearchCount(
          'regions[3-5].',
          '3-5',
          citationNumbers: {1, 2, 3, 5},
        ),
        1,
      );
    });

    test('the shared page links every source in the range', () {
      final page = shareHtml(
        ShareConversation(
          title: 'Rates',
          date: DateTime(2026),
          turns: [
            ShareTurn(
              messageIds: const {'1'},
              reply: 'Rates rose in all three regions [3-5].',
              citations: five,
            ),
          ],
        ),
        labels: _labels,
        images: const {},
      );
      for (final n in [3, 4, 5]) {
        expect(page, contains('<a class="cite" href="#t1-s$n">$n</a>'));
      }
      expect(page, isNot(contains('[3-5]')));
    });
  });

  testWidgets('uses Objective-C label, grammar and save extension when fenced', (
    tester,
  ) async {
    await _pump(tester, '```objective-c\nBOOL value = YES;\n```');
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('code-block-header')),
        matching: find.text('Objective-C'),
      ),
      findsOneWidget,
    );
    expect(
      tester
          .widget<SaveToFileButton>(find.byType(SaveToFileButton))
          .suggestedName,
      'code.m',
    );
    final code = tester
        .widgetList<RichText>(find.byType(RichText))
        .firstWhere((widget) => widget.text.toPlainText().contains('YES'));
    final keywordColors = <Color?>[];
    void collect(InlineSpan span) {
      if (span is TextSpan && (span.text ?? '').contains('YES')) {
        keywordColors.add(span.style?.color);
      }
      if (span is TextSpan) {
        for (final child in span.children ?? const <InlineSpan>[]) {
          collect(child);
        }
      }
    }

    collect(code.text);
    expect(keywordColors, contains(const Color(0xff008080)));
    await tester.pumpWidget(
      l10nHost(
        Scaffold(
          body: AppMarkdown(
            data:
                '```objective-c\n${List.filled(12, '@interface Thing').join('\n')}\n```',
            fontSize: 14,
            collapsibleCodeBlocks: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Show all'));
    await tester.pumpAndSettle();
    final panelHeader = find.byType(AppPickerHeader);
    expect(tester.widget<AppPickerHeader>(panelHeader).title, 'Objective-C');
    expect(
      tester
          .widget<SaveToFileButton>(
            find.descendant(
              of: panelHeader,
              matching: find.byType(SaveToFileButton),
            ),
          )
          .suggestedName,
      'code.m',
    );
  });
}
