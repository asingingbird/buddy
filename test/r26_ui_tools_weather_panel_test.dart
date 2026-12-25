import 'dart:io';

import 'package:buddy/features/weather/weather_panel.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// Weather's panel, measured with the fonts a phone draws with
/// (support/real_fonts.dart) and the bundled Weather Icons font (owner,
/// 2026-11-11, recommended options of the tenth-review page):
///
///  * TOOLS-37 A: each condition glyph's ink is centred in its icon box and
///    fits inside it (the font's tall line and wide glyphs drew rain, storm and
///    snow 0.14 em low and let fog and wind spill out on the right).
///  * TOOLS-38.1 A: the daily low and high columns hold the widest reading, so
///    "-12°" and "104°" stay on one line at Text size 20 and line up.
///  * TOOLS-38.4 A: the detail tiles end where the big card ends.
///  * REG-247.16 A: the air-quality tile's badge sits at the tile's end.
void main() {
  setUpAll(() async {
    await loadRealFonts(materialIcons: true);
    final weather = FontLoader('WeatherIcons')
      ..addFont(
        Future.value(
          ByteData.sublistView(
            File('assets/fonts/weathericons.ttf').readAsBytesSync(),
          ),
        ),
      );
    await weather.load();
  });

  final now = DateTime(2026, 11, 11, 15, 7);

  WeatherReport report() => WeatherReport(
    city: 'London',
    localTimeAt: now,
    current: const CurrentWeather(
      temp: 12,
      feelsLike: 10,
      condition: WeatherCondition.rain,
      humidity: 81,
      windSpeed: 19,
      uvIndex: 1,
      pressure: 1004,
    ),
    hourly: [
      HourlyEntry(
        time: '3 PM',
        at: now,
        temp: 12,
        condition: WeatherCondition.rain,
      ),
    ],
    daily: [
      DailyEntry(
        date: 'Today',
        at: DateTime(2026, 11, 11),
        high: 3,
        low: -12,
        condition: WeatherCondition.snow,
      ),
      DailyEntry(
        date: 'Thu',
        at: DateTime(2026, 11, 12),
        high: 104,
        low: 80,
        condition: WeatherCondition.clearDay,
      ),
    ],
    airQuality: const AirQuality(aqi: 74, scale: AqiScale.us),
  );

  Future<void> pumpPanel(
    WidgetTester tester, {
    required double width,
    double osScale = 1,
    double textSize = 12,
  }) async {
    // Tall enough that every section is laid out (the panel is a ListView).
    tester.view.physicalSize = Size(width, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = osScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      l10nHost(
        WeatherPanel(report: report(), onRefresh: () {}, onToggleUnit: () {}),
        theme: l10nTheme(themeSize: textSize),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  Finder byTypeName(String name) =>
      find.byWidgetPredicate((w) => w.runtimeType.toString() == name);

  group('TOOLS-37 the condition icons', () {
    /// The ink's bounds in a [size] icon drawn centred in a 3×[size] square,
    /// relative to the icon's own box (so ink outside the box is seen too).
    Future<Rect> inkInBox(
      WidgetTester tester,
      WeatherCondition condition,
      double size,
    ) async {
      final key = GlobalKey();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: RepaintBoundary(
              key: key,
              child: SizedBox.square(
                dimension: size * 3,
                child: Center(
                  child: WeatherConditionIcon(
                    condition: condition,
                    size: size,
                    color: const Color(0xFF000000),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      expect(
        tester.getSize(find.byType(WeatherConditionIcon)),
        Size.square(size),
      );
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final bytes = (await tester.runAsync(() async {
        final image = await boundary.toImage();
        final data = await image.toByteData();
        image.dispose();
        return data;
      }))!;
      final side = (size * 3).round();
      var left = side, top = side, right = -1, bottom = -1;
      for (var y = 0; y < side; y++) {
        for (var x = 0; x < side; x++) {
          // RGBA: the ink is the alpha channel of the black glyph.
          if (bytes.getUint8((y * side + x) * 4 + 3) > 96) {
            if (x < left) left = x;
            if (x > right) right = x;
            if (y < top) top = y;
            if (y > bottom) bottom = y;
          }
        }
      }
      expect(right, greaterThanOrEqualTo(0), reason: '$condition drew no ink');
      return Rect.fromLTRB(
        left - size,
        top - size,
        right + 1 - size,
        bottom + 1 - size,
      );
    }

    // The hero's 64, the hourly strip's 22, the daily rows' 20 and the
    // legend's 15.
    for (final size in [64.0, 22.0, 20.0, 15.0]) {
      testWidgets('every glyph is centred and fits its $size px box', (
        tester,
      ) async {
        for (final condition in WeatherCondition.values) {
          final ink = await inkInBox(tester, condition, size);
          final box = Rect.fromLTWH(0, 0, size, size);
          final where = '$condition at $size: ink $ink in $box';
          expect(ink.center.dx, closeTo(size / 2, 1.0), reason: where);
          expect(ink.center.dy, closeTo(size / 2, 1.0), reason: where);
          expect(ink.left, greaterThanOrEqualTo(-1), reason: where);
          expect(ink.top, greaterThanOrEqualTo(-1), reason: where);
          expect(ink.right, lessThanOrEqualTo(size + 1), reason: where);
          expect(ink.bottom, lessThanOrEqualTo(size + 1), reason: where);
        }
      });
    }
  });

  group('TOOLS-38.1 the daily figures', () {
    /// A daily row's figure (the big card names today's low and high too).
    Finder figure(String text) =>
        find.descendant(of: byTypeName('_DayRow'), matching: find.text(text));

    /// Every glyph box of the figure's paragraph, to count its lines.
    List<TextBox> boxes(WidgetTester tester, String text) {
      final paragraph = tester.renderObject<RenderParagraph>(figure(text));
      return paragraph.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: text.length),
      );
    }

    for (final (width, osScale) in [(412.0, 1.0), (360.0, 1.3), (390.0, 2.0)]) {
      testWidgets(
        'readings stay on one line and line up at $width px, OS ×$osScale, '
        'Text size 20',
        (tester) async {
          await pumpPanel(tester, width: width, osScale: osScale, textSize: 20);
          for (final reading in ['-12°', '3°', '80°', '104°']) {
            final tops = {for (final b in boxes(tester, reading)) b.top};
            expect(tops, hasLength(1), reason: '"$reading" took two lines');
          }
          // The low column ends at the same x in both rows, as does the high.
          final lows = [
            tester.getRect(figure('-12°')),
            tester.getRect(figure('80°')),
          ];
          final highs = [
            tester.getRect(figure('3°')),
            tester.getRect(figure('104°')),
          ];
          expect(lows[0].right, lows[1].right);
          expect(highs[0].right, highs[1].right);
          expect(lows[0].width, highs[0].width);
        },
      );
    }

    testWidgets('the columns keep their old width at the default sizes', (
      tester,
    ) async {
      await pumpPanel(tester, width: 390);
      expect(tester.getSize(figure('-12°')).width, 36);
      expect(tester.getSize(figure('104°')).width, 36);
    });
  });

  group('TOOLS-38.4 the detail tiles', () {
    for (final width in [390.0, 320.0, 412.0]) {
      testWidgets('two tiles a row end where the big card ends at $width px', (
        tester,
      ) async {
        await pumpPanel(tester, width: width);
        final hero = tester.getRect(byTypeName('_HeroCard'));
        final tiles = [
          for (final e in byTypeName('_DetailChip').evaluate())
            tester.getRect(find.byElementPredicate((x) => x == e)),
        ];
        expect(tiles.length, greaterThanOrEqualTo(4));
        // Two a row: the second starts on the first one's row.
        expect(tiles[1].top, tiles[0].top);
        expect(tiles[0].left, hero.left);
        for (final tile in tiles) {
          final ends = tile.right > hero.center.dx ? tile.right : null;
          if (ends != null) expect(ends, closeTo(hero.right, 0.05));
        }
      });
    }
  });

  group('REG-247.16 the air-quality tile', () {
    testWidgets('the badge sits at the tile\'s end at 390 px', (tester) async {
      await pumpPanel(tester, width: 390);
      final badge = byTypeName('_AqiSourceBadge');
      final tile = tester.getRect(
        find.ancestor(of: badge, matching: byTypeName('_DetailChip')),
      );
      final badgeRect = tester.getRect(badge);
      final leaf = tester.getRect(
        find.descendant(
          of: find.ancestor(of: badge, matching: byTypeName('_DetailChip')),
          matching: find.byIcon(Icons.eco_outlined),
        ),
      );
      // The tile's 10 px padding; its outline is on its own Material and
      // pads nothing (owner, 2026-11-25, TOOLS-48 line 8 A).
      expect(badgeRect.right, closeTo(tile.right - 10, 0.5));
      expect(badgeRect.top, closeTo(leaf.top, 4));
    });

    testWidgets('it still wraps under the leaf when the two do not fit', (
      tester,
    ) async {
      await pumpPanel(tester, width: 320, osScale: 2);
      final badge = byTypeName('_AqiSourceBadge');
      final leaf = tester.getRect(
        find.descendant(
          of: find.ancestor(of: badge, matching: byTypeName('_DetailChip')),
          matching: find.byIcon(Icons.eco_outlined),
        ),
      );
      expect(tester.getRect(badge).top, greaterThan(leaf.bottom));
    });
  });
}
