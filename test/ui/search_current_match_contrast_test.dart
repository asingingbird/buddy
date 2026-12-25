import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/text_search.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

// The owner's SEARCH-CURRENT B (2026-12-01): the current search match is the
// app's orange at full strength with the dark text, in both themes and
// whatever the text's own colour (a link, a tappable word, inline code, a
// line of code); the other matches keep the light tint and their own ink.

final _orange = AppColors.systemOrange;
final _darkText = AppColors.ink(Brightness.light);

typedef _Run = ({String text, TextStyle style, bool current});

/// Every run of text under [span], in its effective style, and whether it is
/// in the current match.
Iterable<_Run> _runs(
  InlineSpan span,
  TextStyle inherited, {
  bool current = false,
}) sync* {
  if (span is! TextSpan) return;
  final style = inherited.merge(span.style);
  // A link copies its spans as plain TextSpans, keeping their style.
  final here =
      current ||
      span is CurrentMatchSpan ||
      span.style?.backgroundColor == SearchMarks.current;
  if (span.text?.isNotEmpty == true) {
    yield (text: span.text!, style: style, current: here);
  }
  for (final child in span.children ?? const <InlineSpan>[]) {
    yield* _runs(child, style, current: here);
  }
}

List<_Run> _allRuns(WidgetTester tester) => [
  for (final rich in tester.widgetList<RichText>(find.byType(RichText)))
    ..._runs(rich.text, const TextStyle()),
];

Widget _host(Brightness brightness, Widget child) => MaterialApp(
  theme: brightness == Brightness.dark ? AppTheme.dark() : AppTheme.light(),
  localizationsDelegates: appLocalizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(
    body: SearchHighlight(query: 'needle', current: 0, child: child),
  ),
);

/// The current match's runs are the solid orange with the dark text, at
/// 4.5:1 or more; the other match's keep the tint (and, in the dark theme,
/// a light ink of their own).
void _expectMarks(List<_Run> runs, Brightness brightness, String host) {
  final current = runs.where((r) => r.current).toList();
  final others = runs
      .where((r) => !r.current && r.style.backgroundColor != null)
      .toList();
  expect(
    current.map((r) => r.text).join(),
    equalsIgnoringCase('needle'),
    reason: '$host: the current match',
  );
  expect(
    others.map((r) => r.text).join().toLowerCase(),
    contains('needle'),
    reason: '$host: the other match',
  );
  for (final run in current) {
    final fill = run.style.backgroundColor!;
    expect(fill, _orange, reason: '$host: "${run.text}" fill');
    expect(fill.a, 1.0, reason: '$host: a solid fill');
    expect(run.style.color, _darkText, reason: '$host: "${run.text}" ink');
    if (run.style.decorationColor != null) {
      expect(run.style.decorationColor, _darkText, reason: '$host: its line');
    }
    expect(
      contrastRatio(run.style.color!, fill),
      greaterThanOrEqualTo(4.5),
      reason: host,
    );
  }
  for (final run in others) {
    expect(
      run.style.backgroundColor,
      _orange.withValues(alpha: 0.25),
      reason: '$host: "${run.text}" keeps the tint',
    );
    if (brightness == Brightness.dark) {
      expect(
        run.style.color,
        isNot(_darkText),
        reason: '$host: "${run.text}" keeps its own ink',
      );
    }
  }
}

void main() {
  test('the current fill stands apart from the others in both themes', () {
    expect(SearchMarks.current, _orange);
    for (final (brightness, apart) in [
      (Brightness.light, 1.7),
      (Brightness.dark, 6.7),
    ]) {
      final canvas = AppColors.canvas(brightness);
      final match = Color.alphaBlend(SearchMarks.match, canvas);
      final current = Color.alphaBlend(SearchMarks.current, canvas);
      expect(
        contrastRatio(match, current),
        greaterThanOrEqualTo(apart),
        reason: '$brightness',
      );
      expect(contrastRatio(_darkText, current), greaterThanOrEqualTo(8.1));
    }
  });

  for (final brightness in Brightness.values) {
    for (final (host, data) in [
      ('prose', 'A needle and a needle.'),
      ('bold', '**A needle** and a needle.'),
      ('link', '[A needle](https://example.com) and a needle.'),
      ('word', '[[needle]] and a needle.'),
      ('inline code', '`a needle` and a needle.'),
      ('code block', "```python\nneedle = 'needle'\n```"),
    ]) {
      testWidgets('$host: the current match in $brightness', (tester) async {
        await tester.pumpWidget(
          _host(
            brightness,
            AppMarkdown(
              data: data,
              fontSize: 16,
              onWordTap: host == 'word' ? (_) {} : null,
            ),
          ),
        );
        await tester.pumpAndSettle();
        _expectMarks(_allRuns(tester), brightness, host);
      });
    }

    // Plain text, as Chat's own messages, the Workshop's, Draw's prompts and
    // Call's transcript show it: the host's own ink, light in the dark theme.
    testWidgets('plain text: the current match in $brightness', (tester) async {
      await tester.pumpWidget(
        _host(
          brightness,
          Builder(
            builder: (context) => Text.rich(
              searchMarkedSpan(context, 'A needle and a needle.'),
              style: TextStyle(color: AppColors.ink(brightness)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      _expectMarks(_allRuns(tester), brightness, 'plain text');
    });
  }
}
