import 'package:buddy/features/weather/weather_panel.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// Weather's report, whole and responsive (owner, 2026-11-25): the place's
/// whole name (TOOLS-48 line 10 A), the air-quality reading wrapping rather
/// than cut (line 9 A), the Air quality tile's hover, focus and press shown
/// on its own Material (line 8 A), and the forecast cards titled as a pair
/// (XC-70.13 A).

const _london = 'London, Greater London, England, United Kingdom';

WeatherReport _report({
  String name = 'London, United Kingdom',
  int aqi = 42,
  AqiScale scale = AqiScale.us,
}) => WeatherReport(
  city: 'London',
  resolvedName: name,
  current: const CurrentWeather(
    temp: 12,
    feelsLike: 9,
    condition: WeatherCondition.rain,
    humidity: 81,
    windSpeed: 23,
    windDir: 'WSW',
    pressure: 1013,
    uvIndex: 1.2,
    dewPoint: 8,
  ),
  hourly: [
    for (var i = 0; i < 4; i++)
      HourlyEntry(time: '${15 + i}:00', temp: 12, precipProb: i * 8),
  ],
  daily: [
    for (var i = 0; i < 3; i++)
      DailyEntry(date: '2026-11-${25 + i}', high: 13, low: 5),
  ],
  airQuality: AirQuality(aqi: aqi, scale: scale),
);

const _shot = ValueKey('shot');

Future<void> _pump(
  WidgetTester tester,
  WeatherReport report, {
  double width = 390,
  Locale locale = const Locale('en'),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 1600);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    l10nHost(
      RepaintBoundary(
        key: _shot,
        child: Scaffold(
          body: WeatherPanel(
            report: report,
            onRefresh: () {},
            onToggleUnit: () {},
            hasWaqiToken: true,
            onOpenAqiSettings: () {},
          ),
        ),
      ),
      locale: locale,
      theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
    ),
  );
  await tester.pumpAndSettle();
}

/// [text]'s paragraph: drawn whole, on how many lines.
(bool, int) _whole(WidgetTester tester, Finder text) {
  final paragraph = tester.renderObject<RenderParagraph>(text);
  final plain = paragraph.text.toPlainText();
  final lines = {
    for (final box in paragraph.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: plain.length),
    ))
      box.top.round(),
  }.length;
  return (!paragraph.didExceedMaxLines && paragraph.maxLines == null, lines);
}

/// The Air quality tile: the one detail tile that opens something.
Finder get _aqiTile => find
    .descendant(
      of: find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_DetailChip',
      ),
      matching: find.byType(InkWell),
    )
    .first;

/// The tile's colour at its start edge, half way down, where only its fill
/// is drawn (its content starts 10 px in).
Future<Color> _fillAt(WidgetTester tester) async {
  final tile = tester.getRect(_aqiTile);
  final at = Offset(tile.left + 5, tile.center.dy);
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_shot),
  );
  final origin = boundary.localToGlobal(Offset.zero);
  final bytes = await tester.runAsync(() async {
    final image = await boundary.toImage();
    final data = await image.toByteData();
    final width = image.width;
    image.dispose();
    return (data!, width);
  });
  final (data, width) = bytes!;
  final x = (at.dx - origin.dx).round();
  final y = (at.dy - origin.dy).round();
  final i = (y * width + x) * 4;
  return Color.fromARGB(
    data.getUint8(i + 3),
    data.getUint8(i),
    data.getUint8(i + 1),
    data.getUint8(i + 2),
  );
}

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  group("TOOLS-48 line 10: the report shows the place's whole name", () {
    for (final width in [390.0, 360.0, 320.0]) {
      for (final locale in const [Locale('en'), Locale('zh')]) {
        testWidgets('${width.toInt()} px, ${locale.languageCode}', (
          tester,
        ) async {
          await _pump(
            tester,
            _report(name: _london),
            width: width,
            locale: locale,
          );
          final (whole, lines) = _whole(tester, find.text(_london));
          expect(whole, isTrue, reason: 'the country is drawn');
          expect(lines, greaterThanOrEqualTo(2));
          expect(tester.takeException(), isNull);
        });
      }
    }
  });

  group('TOOLS-48 line 9: the air-quality reading wraps rather than being '
      'cut', () {
    for (final (aqi, scale, width, wraps) in [
      (130, AqiScale.us, 390.0, true),
      (210, AqiScale.us, 360.0, true),
      (210, AqiScale.us, 320.0, true),
      (105, AqiScale.european, 360.0, true),
      // With the outline on the tile's Material the value has 2 px more,
      // and this one fits on one line at 390 px (TOOLS-48 line 8).
      (210, AqiScale.us, 390.0, false),
      (42, AqiScale.us, 390.0, false),
    ]) {
      for (final locale in const [Locale('en'), Locale('zh')]) {
        testWidgets('$aqi (${scale.name}) at ${width.toInt()} px, '
            '${locale.languageCode}', (tester) async {
          await _pump(
            tester,
            _report(aqi: aqi, scale: scale),
            width: width,
            locale: locale,
          );
          final value = find.textContaining('$aqi · ');
          final (whole, lines) = _whole(tester, value);
          expect(whole, isTrue);
          if (locale.languageCode == 'en') {
            expect(lines, wraps ? 2 : 1);
          }
          // The tile holds the whole reading; its row grows to it.
          final tile = tester.getRect(_aqiTile);
          expect(
            tester.getRect(value).bottom,
            lessThanOrEqualTo(tile.bottom - AppSpacing.sm),
          );
          expect(tester.takeException(), isNull);
        });
      }
    }
  });

  group('TOOLS-48 line 8: the Air quality tile shows hover, focus and '
      'press', () {
    testWidgets('its fill and outline are on its own Material', (tester) async {
      await _pump(tester, _report(), width: 1280);
      final material = tester.widget<Material>(
        find.ancestor(of: _aqiTile, matching: find.byType(Material)).first,
      );
      final context = tester.element(_aqiTile);
      expect(material.color, context.appSurfaceSecondary);
      final shape = material.shape! as RoundedRectangleBorder;
      expect(shape.side.color, context.appHairline);
      // Nothing opaque between the InkWell and its content.
      for (final box in tester.widgetList<DecoratedBox>(
        find.descendant(of: _aqiTile, matching: find.byType(DecoratedBox)),
      )) {
        final decoration = box.decoration;
        if (decoration is BoxDecoration && decoration.color != null) {
          final badge = find.descendant(
            of: _aqiTile,
            matching: find.byWidget(box),
          );
          // The source badge sits on its own Material, smaller than the
          // tile; the tile itself has no fill over its ink.
          expect(
            tester.getSize(badge).width,
            lessThan(tester.getSize(_aqiTile).width / 2),
          );
        }
      }
    });

    for (final width in [1280.0, 390.0]) {
      testWidgets('a mouse over it and keyboard focus tint it '
          '(${width.toInt()} px)', (tester) async {
        await _pump(tester, _report(), width: width);
        await tester.ensureVisible(_aqiTile);
        await tester.pumpAndSettle();
        final rest = await _fillAt(tester);
        expect(rest, const Color(0xFFFFFFFF));

        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: tester.getCenter(_aqiTile));
        await tester.pump();
        await mouse.moveTo(tester.getCenter(_aqiTile) + const Offset(1, 1));
        await tester.pumpAndSettle();
        final hovered = await _fillAt(tester);
        expect(hovered, isNot(rest), reason: 'hover shows');
        await mouse.removePointer();
        await tester.pumpAndSettle();

        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.alwaysTraditional;
        addTearDown(
          () => FocusManager.instance.highlightStrategy =
              FocusHighlightStrategy.automatic,
        );
        // The tile's own focus, not its source badge's.
        Focus.of(
          tester.element(
            find
                .descendant(of: _aqiTile, matching: find.byType(Container))
                .first,
          ),
        ).requestFocus();
        await tester.pumpAndSettle();
        final focused = await _fillAt(tester);
        expect(focused, isNot(rest), reason: 'keyboard focus shows');
      });
    }
  });

  group('XC-70.13: the forecast cards are titled as a pair', () {
    for (final (locale, hourly, daily) in const [
      (Locale('en'), 'Hourly forecast', 'Daily forecast'),
      (Locale('zh'), '每小时预报', '每日预报'),
    ]) {
      testWidgets(locale.languageCode, (tester) async {
        await _pump(tester, _report(), locale: locale);
        expect(find.text(hourly), findsOneWidget);
        expect(find.text(daily), findsOneWidget);
        expect(
          tester.getTopLeft(find.text(hourly)).dy,
          lessThan(tester.getTopLeft(find.text(daily)).dy),
        );
      });
    }
  });
}
