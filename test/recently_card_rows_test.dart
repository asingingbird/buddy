import 'dart:convert';

import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/ui/widgets/recently_card.dart';
import 'package:buddy/ui/widgets/tag_pill.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/layer_spacing_app.dart';

/// The Recently cards of Lookup and Weather (`RecentlyCard`): once their
/// pills wrap, the rows' outlines stand 8 px apart, as the pills in a row
/// do (owner, 2026-11-24, as the model picker's chips), at any text size,
/// with a two-line place among them too, whose outline the next row's
/// touch areas stop short of.

const _words = [
  'serendipity',
  'luminous',
  'ephemeral',
  'tranquil',
  'meander',
  'cascade',
  'harbour',
  'compose',
  'ripple',
  'water',
  'quintessential',
  'labyrinthine',
];

Map<String, Object> _place(String name) => {
  'name': name,
  'countryCode': 'ES',
  'lat': 40.4,
  'lon': -3.7,
};

const _longPhrase = 'the quick brown fox jumps over the lazy dog by the river';

const _longPlace =
    'Santa Maria de Jesus del Monte Alto de los Caballeros de la Sierra';

const _places = [
  'Paris',
  'Tokyo',
  'Reykjavik',
  'Buenos Aires',
  'San Francisco',
  'Ho Chi Minh City',
  'Wellington',
  'Copenhagen',
];

final _any = find.byWidgetPredicate((_) => true);

Finder _named(String name) =>
    find.byWidgetPredicate((w) => w.runtimeType.toString() == name);

/// The drawn outlines of the card's pills, top to bottom.
List<Rect> _outlines(WidgetTester tester, {required bool weather}) {
  final pills = weather ? _named('_RecentChip') : find.byType(RecentlyPill);
  return [
    for (var i = 0; i < pills.evaluate().length; i++)
      tester.getRect(
        find.descendant(of: pills.at(i), matching: find.byType(Material)).first,
      ),
  ]..sort((a, b) => a.top.compareTo(b.top));
}

/// The rows of [rects], each as one rect around its pills.
List<Rect> _rows(List<Rect> rects) {
  final rows = <Rect>[];
  for (final r in rects) {
    if (rows.isNotEmpty && r.top < rows.last.bottom) {
      rows.last = rows.last.expandToInclude(r);
    } else {
      rows.add(r);
    }
  }
  return rows;
}

void _expectRowGaps(List<Rect> rows, String what) {
  expect(rows.length, greaterThan(1), reason: '$what: the pills wrap');
  for (var i = 1; i < rows.length; i++) {
    expect(
      rows[i].top - rows[i - 1].bottom,
      moreOrLessEquals(8, epsilon: layerTolerance),
      reason: '$what: row $i to row ${i + 1}',
    );
  }
}

Future<void> _withScale(WidgetTester tester, double scale) async {
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

void main() {
  setUpAll(setUpLayerApp);

  final phone = layerWindows.last;
  final cases = [
    (layerWindows[1], 1.0),
    (phone, 1.0),
    (phone, 1.3),
    (phone, 2.0),
  ];

  for (final (win, scale) in cases) {
    final name = '${win.name}${scale == 1 ? '' : ' x$scale'}';

    testWidgets('Lookup\'s wrapped rows stand 8 px apart ($name)', (
      tester,
    ) async {
      await _withScale(tester, scale);
      final app = await pumpLayerApp(
        tester,
        win,
        '/tools/dictionary',
        seed: (c, db) => SettingsRepo(
          db,
        ).setString('dictionary.recentLookups', jsonEncode(_words)),
      );
      expect(find.byType(RecentlyCard), findsOneWidget);
      _expectRowGaps(_rows(_outlines(tester, weather: false)), 'Lookup');
      await closeLayerApp(tester, app);
    });
  }

  for (final (win, scale) in cases.where((c) => c.$1 == phone)) {
    final name = '${win.name}${scale == 1 ? '' : ' x$scale'}';

    testWidgets('Weather\'s wrapped rows stand 8 px apart ($name)', (
      tester,
    ) async {
      await _withScale(tester, scale);
      final app = await pumpLayerApp(
        tester,
        win,
        '/tools/weather',
        seed: (c, db) => SettingsRepo(db).setString(
          'weather.recentCities',
          jsonEncode([for (final p in _places) _place(p)]),
        ),
      );
      expect(find.byType(RecentlyCard), findsOneWidget);
      _expectRowGaps(_rows(_outlines(tester, weather: true)), 'Weather');
      await closeLayerApp(tester, app);
    });
  }

  // A two-line place keeps the others' room above and below its outline at
  // every Text size: at the default one its pill is taller than its 48 px
  // touch area; at 10 and 11 it is still inside it, and was given no room
  // (owner, 2026-11-25, REG-312 line 8 A: ROWS-1 B as written).
  for (final textSize in <double?>[null, 10, 11, 12]) {
    final size = textSize == null ? '' : ' at Text size ${textSize.toInt()}';
    testWidgets('a two-line place keeps the next row 8 px off, and its own '
        'outline to itself (${phone.name}$size)', (tester) async {
      final app = await pumpLayerApp(
        tester,
        phone,
        '/tools/weather',
        seed: (c, db) async {
          if (textSize != null) {
            await SettingsRepo(db).setDouble('ui.textSize', textSize);
          }
          await SettingsRepo(db).setString(
            'weather.recentCities',
            jsonEncode([
              _place(_longPlace),
              for (final p in _places) _place(p),
            ]),
          );
        },
      );
      final tall = find.ancestor(
        of: find.text(_longPlace),
        matching: _named('_RecentChip'),
      );
      final tallRect = tester.getRect(
        find.descendant(of: tall, matching: find.byType(Material)).first,
      );
      final rows = _rows(_outlines(tester, weather: true));
      expect(rows.first, tallRect, reason: 'the long name heads row 1 alone');
      // Two lines: taller than the one-line pills of the next row, and at
      // the default size taller than its touch area too.
      expect(tallRect.height, greaterThan(rows[1].height + 8));
      if (textSize == null) {
        expect(tallRect.height, greaterThan(kMinInteractiveDimension));
      } else if (textSize < 12) {
        expect(tallRect.height, lessThan(kMinInteractiveDimension));
      }
      _expectRowGaps(rows, 'Weather with a two-line place$size');

      // A tap just inside the tall pill's bottom edge lands on it, not on the
      // touch area of a pill in the row below.
      final tallBoxes = {
        for (final e
            in find
                .descendant(of: tall, matching: _any, matchRoot: true)
                .evaluate())
          e.renderObject,
      };
      final below = Offset(tallRect.left + 24, tallRect.bottom - 2);
      final hits = tester.hitTestOnBinding(below).path.map((e) => e.target);
      expect(hits.any(tallBoxes.contains), isTrue);
      final nextRow = find.descendant(
        of: _named('_RecentChip'),
        matching: find.text(_places.first),
      );
      final otherBoxes = {
        for (final e
            in find
                .ancestor(of: nextRow, matching: _named('_RecentChip'))
                .evaluate())
          e.renderObject,
      };
      expect(hits.any(otherBoxes.contains), isFalse);
      // The next row's touch areas stop short of the tall outline.
      final nextTargets = tester.getRect(
        find.ancestor(of: nextRow, matching: _named('_RecentChip')).first,
      );
      expect(nextTargets.top, greaterThanOrEqualTo(tallRect.bottom));
      await closeLayerApp(tester, app);
    });
  }

  // A phrase wider than the card wraps between words, its pill growing
  // taller, as Weather's places do, the rows still 8 px apart, at the
  // default size and at Text size 10, where the two-line pill is still
  // inside its touch area (owner, 2026-11-25, TOOLS-48 line 4 A and
  // REG-312 line 8 A).
  for (final (textSize, phrase) in <(double?, String)>[
    (null, _longPhrase),
    (10, '$_longPhrase and back again'),
  ]) {
    final size = textSize == null ? '' : ' at Text size ${textSize.toInt()}';
    testWidgets('Lookup: a long phrase is drawn whole on two lines, the rows '
        '8 px apart (${phone.name}$size)', (tester) async {
      final app = await pumpLayerApp(
        tester,
        phone,
        '/tools/dictionary',
        seed: (c, db) async {
          if (textSize != null) {
            await SettingsRepo(db).setDouble('ui.textSize', textSize);
          }
          await SettingsRepo(db).setString(
            'dictionary.recentLookups',
            jsonEncode([phrase, ..._words.take(6)]),
          );
        },
      );
      final text = tester.renderObject<RenderParagraph>(find.text(phrase));
      expect(text.didExceedMaxLines, isFalse);
      final lines = text
          .getBoxesForSelection(
            TextSelection(baseOffset: 0, extentOffset: phrase.length),
          )
          .map((box) => box.top.round())
          .toSet();
      expect(lines, hasLength(2), reason: 'the whole phrase, on two lines');
      final rows = _rows(_outlines(tester, weather: false));
      final tall = tester.getRect(
        find
            .descendant(
              of: find.ancestor(
                of: find.text(phrase),
                matching: find.byType(RecentlyPill),
              ),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(rows.first, tall, reason: 'the phrase heads row 1 alone');
      expect(tall.height, greaterThan(rows[1].height + 8));
      _expectRowGaps(rows, 'Lookup with a two-line phrase$size');
      // Its own outline to itself: a tap just inside its bottom edge
      // reaches it.
      final mine = {
        for (final e
            in find
                .descendant(
                  of: find.ancestor(
                    of: find.text(phrase),
                    matching: find.byType(RecentlyPill),
                  ),
                  matching: _any,
                  matchRoot: true,
                )
                .evaluate())
          e.renderObject,
      };
      final hits = tester
          .hitTestOnBinding(Offset(tall.left + 24, tall.bottom - 2))
          .path
          .map((e) => e.target);
      expect(hits.any(mine.contains), isTrue);
      await closeLayerApp(tester, app);
    });
  }

  // Lookup's pills are Weather's grey ones (owner, 2026-11-25, the
  // follow-up to TOOLS-48 line 4 A: "make Lookup's pills match Weather's
  // grey ones"): the same pill widget, fill, outline, corners, insets and
  // label style, and no chip left.
  testWidgets("Lookup's recent pills draw as Weather's (${phone.name})", (
    tester,
  ) async {
    /// A one-line pill's look in the open card: its Material, its outline,
    /// its label's style and where the label starts in it.
    Future<(Material, Rect, TextStyle, double)> look(String label) async {
      final pill = find.ancestor(
        of: find.text(label),
        matching: find.byType(RecentlyPill),
      );
      expect(pill, findsOneWidget, reason: label);
      final material = find.descendant(
        of: pill,
        matching: find.byType(Material),
      );
      final outline = tester.getRect(material.first);
      final text = tester.renderObject<RenderParagraph>(find.text(label));
      return (
        tester.widget<Material>(material.first),
        outline,
        text.text.style!,
        tester.getRect(find.text(label)).left - outline.left,
      );
    }

    var app = await pumpLayerApp(
      tester,
      phone,
      '/tools/dictionary',
      seed: (c, db) => SettingsRepo(db).setString(
        'dictionary.recentLookups',
        jsonEncode(_words.take(4).toList()),
      ),
    );
    final card = find.byType(RecentlyCard);
    expect(
      find.descendant(of: card, matching: find.byType(RecentlyPill)),
      findsNWidgets(4),
    );
    expect(
      find.descendant(of: card, matching: find.byType(ActionChip)),
      findsNothing,
    );
    expect(
      find.descendant(of: card, matching: find.byType(TagPill)),
      findsNothing,
    );
    final (lookupMaterial, lookupOutline, lookupStyle, lookupInset) =
        await look(_words.first);
    await closeLayerApp(tester, app);

    app = await pumpLayerApp(
      tester,
      phone,
      '/tools/weather',
      seed: (c, db) => SettingsRepo(db).setString(
        'weather.recentCities',
        jsonEncode([for (final p in _places.take(4)) _place(p)]),
      ),
    );
    expect(
      find.descendant(
        of: _named('_RecentChip'),
        matching: find.byType(RecentlyPill),
      ),
      findsNWidgets(4),
    );
    final (weatherMaterial, weatherOutline, weatherStyle, weatherInset) =
        await look(_places.first);
    await closeLayerApp(tester, app);

    // The grey fill, not the chip's white.
    expect(lookupMaterial.color, weatherMaterial.color);
    expect(lookupMaterial.color, isNot(const Color(0xFFFFFFFF)));
    expect(lookupMaterial.shape, weatherMaterial.shape);
    expect(lookupOutline.height, weatherOutline.height);
    expect(lookupInset, closeTo(weatherInset, 0.01));
    expect(lookupStyle.fontSize, weatherStyle.fontSize);
    expect(lookupStyle.fontWeight, weatherStyle.fontWeight);
    expect(lookupStyle.color, weatherStyle.color);
  });
}
