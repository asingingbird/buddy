// One search box (DESIGN.md §4; owner, 2026-12-01: "I noticed the search box
// in different tools have different height, we should fix that", and "in
// the search boxes,maybe we should all use the same text "search""; its
// height the owner's BD-SEARCH-HEIGHT C, 2026-12-01: "36 px for every
// box"): every box a user types into to find something, opened in its
// screen in the whole app with real fonts on a 390×844 phone, draws the
// same outline: `SearchBox.height`, 36 px, at the default text size and one
// height at Text size 20, hinted "Search" unless it asks for a word or a
// city by name; and no field in lib/ draws a magnifier of its own.
import 'dart:io';

import 'package:buddy/ui/widgets/search_box.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/layer_rule_app.dart';
import 'support/search_boxes.dart';

const _phone = LayerWindow(
  '390x844',
  Size(390, 844),
  TargetPlatform.android,
  24,
  16,
);

/// The boxes measured at Text size 20 too: one of each kind there was.
const _atLarger = {
  'Lookup',
  'Saved words',
  'Agents',
  'Model picker',
  'Backup history picker',
  'Chat find bar',
};

void main() {
  setUpAll(setUpLayerFonts);

  /// [box]'s drawn outline (its decorator's box) and its hint.
  Future<(double, String?)> measure(
    WidgetTester tester,
    SearchBoxCase box,
    double textSize,
  ) async {
    final app = await pumpLayerApp(
      tester,
      _phone,
      overrides: searchBoxOverrides(),
      seed: searchBoxSeed(textSize: textSize),
    );
    await app.go(tester, box.route);
    final field = await box.open(tester, app);
    expect(field, findsOneWidget, reason: '${box.name}: its search box');
    expect(
      find.ancestor(of: field, matching: find.byType(SearchBox)),
      findsOneWidget,
      reason: '${box.name}: the shared SearchBox',
    );
    final drawn = searchBoxRect(tester, field);
    final hint = tester.widget<TextField>(field).decoration?.hintText;
    await app.dispose(tester);
    return (drawn.height, hint);
  }

  // The owner's height, 2026-12-01 (BD-SEARCH-HEIGHT C).
  test('the box is 36 px at the default text size', () {
    expect(SearchBox.height, 36);
  });

  group('at the default text size, every box is 36 px', () {
    for (final box in searchBoxes) {
      testWidgets(box.name, (tester) async {
        final (height, hint) = await measure(tester, box, 14);
        expect(height, closeTo(36, 0.5), reason: box.name);
        expect(hint, switch (box.name) {
          'Lookup' => 'Word or phrase',
          'Weather' => 'Enter a city',
          _ => 'Search',
        }, reason: '${box.name}: one hint for every search');
      });
    }
  });

  testWidgets('at Text size 20 the boxes are one height, the line and 4 px '
      'above and below it (XC-40)', (tester) async {
    final heights = <String, double>{};
    for (final box in searchBoxes.where((b) => _atLarger.contains(b.name))) {
      heights[box.name] = (await measure(tester, box, 20)).$1;
    }
    expect(
      heights.values.toSet(),
      hasLength(1),
      reason: 'one height at Text size 20: $heights',
    );
    expect(heights.values.first, closeTo(38, 0.5), reason: '$heights');
  });

  test('no field in lib/ draws a magnifier of its own', () {
    final own = RegExp(
      r'prefixIcon:\s*(const\s+)?Icon\(\s*(AppIcons|Icons)\.search\b',
    );
    final found = <String>[];
    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      if (file.path.endsWith('search_box.dart')) continue;
      if (own.hasMatch(file.readAsStringSync())) found.add(file.path);
    }
    expect(found, isEmpty, reason: 'a search box is the shared SearchBox');
    expect(
      own.hasMatch(File('lib/ui/widgets/search_box.dart').readAsStringSync()),
      isTrue,
      reason: 'the check sees the one magnifier there is',
    );
  });
}
