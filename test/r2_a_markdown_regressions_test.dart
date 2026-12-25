import 'package:buddy/domain/search/search.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/markdown_patch.dart';
import 'package:buddy/ui/widgets/text_search.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

const _sources = {
  1: Citation(title: 'First source', url: 'https://example.com/one'),
  2: Citation(title: 'Second source', url: 'https://example.com/two'),
  4: Citation(title: 'Fourth source', url: 'https://example.com/four'),
};

void main() {
  for (final source in ['October 2025[4].', 'models[1]', 'Fact [1][2].']) {
    testWidgets('shows attached citation badges when source is $source', (
      tester,
    ) async {
      await tester.pumpWidget(
        l10nHost(
          Scaffold(
            body: AppMarkdown(data: source, fontSize: 14, citations: _sources),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final expected = source.contains('[4]')
          ? 'Fourth source'
          : 'First source';
      expect(findTooltip(expected), findsOneWidget);
      if (source.contains('[2]')) {
        expect(findTooltip('Second source'), findsOneWidget);
      }
    });
  }

  test('counts numeric prose when no matching source exists', () {
    const source = 'Year [2024] and 2024.';
    final count = markdownSearchText(source).count('2024');
    expect(count, 2);
  });

  for (final source in [
    'Year [2024].',
    '[1][2]\n\n[2]: https://example.com/reference',
    '[1][Ref Label]\n\n[ref label]: https://example.com/reference',
    '[1](https://example.com/inline)',
  ]) {
    testWidgets('keeps numeric text or links without false badges in $source', (
      tester,
    ) async {
      await tester.pumpWidget(
        l10nHost(
          Scaffold(
            body: AppMarkdown(data: source, fontSize: 14, citations: _sources),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(findTooltip('First source'), findsNothing);
      expect(findTooltip('Second source'), findsNothing);
      if (source.contains('[2024]')) {
        final text = tester
            .widgetList<RichText>(find.byType(RichText))
            .map((widget) => widget.text.toPlainText())
            .join();
        expect(text, contains('[2024]'));
      }
    });
  }

  testWidgets('search counts match highlights with actual citation numbers', (
    tester,
  ) async {
    const source = 'Year [2024] and 2024. Fact[1][2].';
    await tester.pumpWidget(
      l10nHost(
        const Scaffold(
          body: SearchHighlight(
            query: '2024',
            child: AppMarkdown(data: source, fontSize: 14, citations: _sources),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final marked = <TextSpan>[];
    void collect(InlineSpan span) {
      if (span is TextSpan) {
        if (span.style?.backgroundColor == SearchMarks.match ||
            span.style?.backgroundColor == SearchMarks.current) {
          marked.add(span);
        }
        for (final child in span.children ?? const <InlineSpan>[]) {
          collect(child);
        }
      }
    }

    for (final widget in tester.widgetList<RichText>(find.byType(RichText))) {
      collect(widget.text);
    }
    expect(marked, hasLength(2));
    expect(
      markdownSearchText(
        source,
        citationNumbers: _sources.keys.toSet(),
      ).count('2024'),
      marked.length,
    );
    expect(
      markdownSearchCount(source, '1', citationNumbers: _sources.keys.toSet()),
      0,
    );
  });

  for (final source in [
    '参见[维基百科](https://zh.wikipedia.org/wiki/月球)的介绍。\n\n'
        '英雄**奥德修斯（Odysseus）**的名字',
    '[链接](https://example.com) 这是__粗体__文字',
    '请访问https://example.com，这是__粗体__文字',
    '(https://example.com)这是__粗体__文字',
    '- 一级\n    - 以下是**2026年（星期四）**主导',
    '- 一级\n\t- 以下是**2026年（星期四）**主导',
    '- 一级\n\n    以下是**2026年（星期四）**主导',
    'a<b 后文这是__粗体__文字 c>d',
    '[链接](unfinished\n\n这是__粗体__文字',
    '(https://example.com) `这是__code__文字` 这是__粗体__文字',
  ]) {
    test('repairs CJK emphasis after protected content in $source', () {
      final rendered = md.markdownToHtml(patchMarkdown(source));
      expect(rendered, contains('<strong>'));
      expect(rendered, isNot(contains('**')));
      expect(rendered, isNot(contains('__粗体__')));
    });
  }

  for (final source in ['Python的__init__方法', '变量_count_的值']) {
    test('preserves ASCII identifiers when surrounded by CJK in $source', () {
      final patched = patchMarkdown(source);
      expect(patched, source);
    });
  }

  test('repairs Chinese underscore emphasis when surrounded by CJK', () {
    final rendered = md.markdownToHtml(patchMarkdown('这是__粗体__文字'));
    expect(rendered, contains('<strong>粗体</strong>'));
  });

  for (final source in [
    '- 一级\n\n      这是__code__文字',
    '[report](https://example.com/a_(b_c)_d "a_b_c")',
    '[report](https://example.com/a_\\)_b_c)',
  ]) {
    test('preserves protected text when nested in $source', () {
      expect(patchMarkdown(source), source);
    });
  }

  test('restores 1000 spans within the reply preprocessing budget', () {
    final source = List.generate(
      1000,
      (i) => '`a_${i}_b` 这是__粗体__文字',
    ).join('\n');
    patchMarkdown('`warm_up` 这是__粗体__文字');
    final timer = Stopwatch()..start();
    final patched = patchMarkdown(source);
    timer.stop();
    expect(timer.elapsedMilliseconds, lessThan(100));
    expect(RegExp('`a_\\d+_b`').allMatches(patched), hasLength(1000));
    expect(md.markdownToHtml(patched), isNot(contains('__粗体__')));
  });
}
