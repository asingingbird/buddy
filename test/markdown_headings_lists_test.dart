import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Pumps [data] as Chat shows a reply: in the app's theme at Text size
/// [textSize], prose at that size, at the OS text size [osScale].
Future<void> _pump(
  WidgetTester tester,
  String data, {
  double textSize = 14,
  double osScale = 1,
}) async {
  tester.platformDispatcher.textScaleFactorTestValue = osScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(themeSize: textSize),
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SingleChildScrollView(
          child: AppMarkdown(data: data, fontSize: textSize),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Rect _rect(WidgetTester tester, String text) =>
    tester.getRect(find.text(text, findRichText: true));

/// Short, so each stays on one line at Text size 20 and OS ×2.
const _headings = ['One', 'Two', 'Three', 'Four', 'Five', 'Six'];

/// Each heading level once, then a paragraph.
final _headingDoc = [
  for (final (i, text) in _headings.indexed) '${'#' * (i + 1)} $text',
  'Body text',
].join('\n\n');

/// How tall each heading is drawn.
Map<String, double> _headingHeights(WidgetTester tester) => {
  for (final text in _headings) text: _rect(tester, text).height,
};

/// A bullet list, then a numbered list long enough for a two-digit number.
final _listDoc = [
  '- Bullet item',
  '',
  for (var i = 1; i <= 10; i++) '$i. Item $i',
].join('\n');

/// How far the bullet's dot ends before its item's text.
double _bulletGap(WidgetTester tester) {
  final dot = tester.getRect(
    find.descendant(
      of: find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_UlMarker',
      ),
      matching: find.byType(Container),
    ),
  );
  return _rect(tester, 'Bullet item').left - dot.right;
}

void main() {
  testWidgets('at the default Text size Markdown headings keep their sizes', (
    tester,
  ) async {
    await _pump(tester, _headingDoc);
    // 32, 24, 20 and 16 px type at markdown_widget's line heights, exactly.
    expect(_headingHeights(tester), {
      'One': 40.0,
      'Two': 30.0,
      'Three': 25.0,
      'Four': 20.0,
      'Five': 20.0,
      'Six': 20.0,
    });
  });

  testWidgets('Markdown headings follow the Text size in their default ratio '
      'to it, and the OS text size once on top', (tester) async {
    await _pump(tester, _headingDoc);
    final plain = _headingHeights(tester);
    for (final osScale in [1.0, 2.0]) {
      await _pump(tester, _headingDoc, textSize: 20, osScale: osScale);
      expect(_headingHeights(tester), {
        for (final MapEntry(:key, :value) in plain.entries)
          key: closeTo(value * 20 / 14 * osScale, 1),
      }, reason: 'Text size 20, OS ×$osScale; at the default: $plain');
    }
  });

  for (final textSize in [14.0, 20.0]) {
    testWidgets('at Text size ${textSize.round()} a numbered list sets its '
        "numbers the bullet's gap before the text, on one line and in one "
        'column', (tester) async {
      await _pump(tester, _listDoc, textSize: textSize);
      final gap = _bulletGap(tester);
      final one = _rect(tester, '1.');
      final textLeft = _rect(tester, 'Item 1').left;
      for (var i = 1; i <= 10; i++) {
        final number = _rect(tester, '$i.');
        final item = _rect(tester, 'Item $i');
        expect(item.left, textLeft, reason: 'item $i starts with the others');
        expect(
          item.left - number.right,
          closeTo(gap, 0.5),
          reason: '"$i." ends the bullet\'s $gap px before its text',
        );
        expect(number.height, one.height, reason: '"$i." is one line');
      }
    });
  }
}
