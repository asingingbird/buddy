import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// One of every kind of block, and the inline widgets prose holds. Each piece
/// of text is on one line at every scale, so its drawn height is its size.
const _doc = '''
Plain paragraph

# Big heading

### Small heading

> Quoted line

- Bullet item

1. Numbered item

* Outer item
  * Nested item

+ [x] Done task

| Head |
|---|
| Cell |

Has `chip` and a source [1] and \$x\$

```text
code line
```
''';

/// Pumps [data] in the app's theme at the OS text size [osScale], with a
/// tooltip of its own under it, as a reply's action buttons have.
Future<void> _pump(
  WidgetTester tester,
  double osScale, {
  String data = _doc,
  bool collapsibleCodeBlocks = false,
}) async {
  tester.platformDispatcher.textScaleFactorTestValue = osScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AppMarkdown(
                data: data,
                fontSize: 14,
                citations: const {
                  1: Citation(title: 'Source', url: 'https://example.com'),
                },
                collapsibleCodeBlocks: collapsibleCodeBlocks,
              ),
              const Tooltip(message: 'Elsewhere', child: Text('Outside')),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

final _pieces = <String, Finder>{
  'paragraph': find.text('Plain paragraph', findRichText: true),
  'heading': find.text('Big heading', findRichText: true),
  'small heading': find.text('Small heading', findRichText: true),
  'quote': find.text('Quoted line', findRichText: true),
  'bullet item': find.text('Bullet item', findRichText: true),
  'numbered item': find.text('Numbered item', findRichText: true),
  'list number': find.text('1.', findRichText: true),
  'nested item': find.text('Nested item', findRichText: true),
  'task item': find.text('Done task', findRichText: true),
  'table head': find.text('Head', findRichText: true),
  'table cell': find.text('Cell', findRichText: true),
  'inline code': find.text('chip', findRichText: true),
  'citation': find.text('1', findRichText: true),
  'math': find.byType(Math),
  'code line': find.text('code line', findRichText: true),
};

/// How tall each piece is drawn, transforms included.
Map<String, double> _heights(WidgetTester tester) => {
  for (final MapEntry(:key, :value) in _pieces.entries)
    key: tester.getRect(value).height,
};

void main() {
  testWidgets('at a larger OS text size every Markdown block is drawn at that '
      'multiple of its default size, as a paragraph is: lists, headings, '
      'quotes, tables, code and inline chips are scaled once', (tester) async {
    await _pump(tester, 1);
    final plain = _heights(tester);
    for (final scale in [1.5, 2.0]) {
      await _pump(tester, scale);
      expect(_heights(tester), {
        for (final MapEntry(:key, :value) in plain.entries)
          key: closeTo(value * scale, 0.5),
      }, reason: 'drawn heights at OS ×$scale; at ×1: $plain');
    }
  });

  testWidgets("at OS text ×2 a citation badge's tooltip is as large as a "
      'tooltip outside the Markdown', (tester) async {
    await _pump(tester, 2, data: 'A source [1]');
    Future<double> tipHeight(String message) async {
      tester
          .state<TooltipState>(
            find.byWidgetPredicate((w) => w is Tooltip && w.message == message),
          )
          .ensureTooltipVisible();
      await tester.pumpAndSettle();
      final height = tester.getRect(find.text(message)).height;
      Tooltip.dismissAllToolTips();
      await tester.pumpAndSettle();
      return height;
    }

    expect(await tipHeight('Source'), await tipHeight('Elsewhere'));
  });

  testWidgets('at OS text ×2 a folded code block still folds between its '
      'tenth and eleventh lines', (tester) async {
    final code = List.generate(20, (i) => 'line ${i + 1}').join('\n');
    await _pump(
      tester,
      2,
      data: '```text\n$code\n```',
      collapsibleCodeBlocks: true,
    );
    final cut = tester.getRect(
      find.byKey(const ValueKey('code-block-collapsed-preview')),
    );
    expect(
      tester.getRect(find.text('line 10')).bottom,
      closeTo(cut.bottom, 0.5),
    );
    expect(tester.getRect(find.text('line 11')).top, closeTo(cut.bottom, 0.5));
  });
}
