import 'dart:async';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/weather/weather_aqi_sheet.dart';
import 'package:buddy/features/weather/weather_controller.dart';
import 'package:buddy/features/weather/weather_panel.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/features/weather/weather_screen.dart';
import 'package:buddy/features/weather/weather_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/weather/tool_service_failure.dart';
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:buddy/services/weather/weather_waqi.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/source_attribution.dart';
import 'package:buddy/ui/theme.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/memory_key_store.dart';
import 'support/real_fonts.dart';
import 'support/semantics_stops.dart';
import 'support/tooltip_finder.dart';
import 'support/weather_reports.dart';

/// The owner's Weather requests of 2026-11-20: "in weather report, the
/// pressure card is shorter than the UV index card, and we should show a
/// spining circle when loading if user switched the air quality source";
/// "Wind: today's max gusts" ("Wind tile keeps current speed and direction,
/// with a subtitle like UV's: today's strongest gust (Open-Meteo daily
/// wind_gusts_10m_max)"); "and maybe we should swap the wind and pressure
/// tile, so wind aligns with uv index"; "Add the spinner there too" (on a new
/// WAQI token); and "Cloud cover (Recommended)" ("Ask Open-Meteo for current
/// visibility and cloud cover. Rows: Humidity, Pressure / UV index, Wind /
/// Visibility, Cloud cover / Dew point, Air quality / Sunrise, Sunset").
///
///  * The detail tiles sit two to a row, and UV index's "Max today" line and
///    Air quality's source badge made those two taller than the tile beside
///    them (17 px and 1 px at 390 px in English, 20 and 3 in Chinese, up to
///    107 and 38 px at twice the text size). Now each row is as tall as its
///    taller tile, which keeps its own height; which tiles pair depends on
///    what a place's report has.
///  * The tiles read Humidity, Pressure / UV index, Wind / Visibility, Cloud
///    cover / Dew point, Air quality / Sunrise, Sunset, on screen and to a
///    screen reader; Open-Meteo is asked for visibility (metres, shown in
///    km or mi, fog in m or ft) and cloud cover (%).
///  * Open-Meteo is asked for today's strongest gust, in the wind's unit, and
///    the Wind tile names it under the current wind, as UV index does.
///  * Saving a new air-quality source kept the old source's reading on the
///    tile until the new one came, and a failed fetch kept it for good. Now
///    the tile spins from the switch until the new source's reading arrives,
///    and reads as an air-quality failure does if the fetch fails.
///
/// With the fonts a phone draws with (support/real_fonts.dart).
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  group('each row of detail tiles is as tall as its taller tile', () {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      for (final (width, textScale, textSize) in const [
        (390.0, 1.0, 14.0),
        (1280.0, 1.0, 14.0), // desktop: the report is 600 px wide
        (390.0, 2.0, 14.0),
        (320.0, 2.0, 14.0), // the source badge wraps under the leaf
        (390.0, 1.0, 20.0), // the largest Text size in Settings
      ]) {
        for (final data in _Data.values) {
          testWidgets('${width.toInt()} px, text ×$textScale, Text size '
              '${textSize.toInt()}, ${data.what}, ${locale.languageCode}', (
            tester,
          ) async {
            await _pumpTiles(
              tester,
              locale: locale,
              width: width,
              textScale: textScale,
              textSize: textSize,
              data: data,
            );
            expect(tester.takeException(), isNull, reason: 'no overflow');
            final tiles = [
              for (final e in _tiles.evaluate())
                (
                  label: (e.widget as dynamic).label as String,
                  rect: tester.getRect(find.byElementPredicate((x) => x == e)),
                  content: _contentBottom(tester, e),
                ),
            ];
            expect(
              tiles,
              hasLength(
                data == _Data.noHumidity || data == _Data.noCloud ? 9 : 10,
              ),
            );
            final rows = <double, List<_Tile>>{};
            for (final tile in tiles) {
              rows.putIfAbsent(tile.rect.top, () => []).add(tile);
            }
            // Two a row, as before; the last alone when the count is odd.
            expect(rows.values.map((r) => r.length).toList(), [
              for (var i = 0; i < tiles.length; i += 2)
                i + 1 < tiles.length ? 2 : 1,
            ]);
            for (final row in rows.values) {
              final tallest = row
                  .map((t) => t.content)
                  .reduce((a, b) => a > b ? a : b);
              for (final tile in row) {
                expect(
                  tile.rect.height,
                  closeTo(row.first.rect.height, 0.01),
                  reason: row
                      .map((t) => '${t.label} ${t.rect.height}')
                      .join(' beside '),
                );
                // Nothing is cut, and the row is no taller than its taller
                // tile's content with the 10 px padding and 1 px border.
                expect(tile.content, lessThanOrEqualTo(tile.rect.height));
                expect(tile.rect.height, closeTo(tallest, 0.01));
              }
            }
          });
        }
      }
    }
  });

  group('the tiles read Humidity, Pressure / UV index, Wind / Visibility, '
      'Cloud cover / …', () {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      for (final width in const [390.0, 1280.0]) {
        testWidgets('on screen and to a screen reader, ${width.toInt()} px, '
            '${locale.languageCode}', (tester) async {
          final semantics = tester.ensureSemantics();
          await _pumpTiles(
            tester,
            locale: locale,
            width: width,
            textScale: 1,
            textSize: 14,
            data: _Data.full,
          );
          final l10n = await AppLocalizations.delegate.load(locale);
          final order = [
            l10n.weatherHumidity,
            l10n.weatherPressure,
            l10n.weatherUvIndex,
            l10n.weatherWind,
            l10n.weatherVisibility,
            _cloudCover[locale.languageCode]!,
            l10n.weatherDewPoint,
            l10n.weatherAirQuality,
            l10n.weatherSunrise,
            l10n.weatherSunset,
          ];
          final tiles =
              [
                for (final e in _tiles.evaluate())
                  (
                    label: (e.widget as dynamic).label as String,
                    rect: tester.getRect(
                      find.byElementPredicate((x) => x == e),
                    ),
                  ),
              ]..sort(
                (a, b) => a.rect.top != b.rect.top
                    ? a.rect.top.compareTo(b.rect.top)
                    : a.rect.left.compareTo(b.rect.left),
              );
          expect(tiles.map((t) => t.label), order);
          // UV index and Wind share a row, and Visibility and Cloud cover.
          expect(tiles[3].rect.top, tiles[2].rect.top);
          expect(tiles[5].rect.top, tiles[4].rect.top);
          final spoken = [
            for (final node in semanticsStops(tester))
              for (final label in order)
                if (spokenName(node).startsWith('$label\n')) label,
          ];
          expect(spoken, order);
          semantics.dispose();
        });
      }
    }
  });

  group('the Wind tile names today\'s strongest gust', () {
    for (final unit in WeatherUnit.values) {
      test(
        'Open-Meteo is asked for it in the wind\'s unit, ${unit.name}',
        () async {
          final (_, query) = await _openMeteo(unit: unit);
          expect(
            (query['daily'] as String).split(','),
            contains('wind_gusts_10m_max'),
          );
          // The metric request names no unit: km/h is Open-Meteo's default.
          expect(
            query['wind_speed_unit'],
            unit == WeatherUnit.imperial ? 'mph' : isNull,
          );
        },
      );
    }

    test(
      'each day keeps its own UV and gust maxima and sun times, so a '
      'report reused past midnight reads the new day\'s (TOOLS-47 line 2)',
      () async {
        final (report, _) = await _openMeteo(unit: WeatherUnit.metric);
        final days = report.daily;
        expect([for (final d in days) d.maxUv], [3.1, 2.0]);
        expect([for (final d in days) d.maxGust], [38.4, 50]);
        // The place's wall clock, flagged UTC (TOOLS-54 line 4).
        expect(days[1].sun!.sunriseAt, DateTime.utc(2026, 11, 21, 7, 14));
        expect(days[1].sun!.sunsetAt, DateTime.utc(2026, 11, 21, 16, 4));
        // Today's are the first day's, as before.
        expect(report.current!.maxUvToday, 3.1);
        expect(report.current!.maxGustToday, 38.4);
        expect(report.sun!.sunriseAt, DateTime.utc(2026, 11, 20, 7, 12));
      },
    );

    for (final (locale, unit, gusts, subtitle) in const [
      (Locale('en'), WeatherUnit.metric, 38.4, 'Max gust 38 km/h today'),
      (Locale('zh'), WeatherUnit.metric, 38.4, '今日最大阵风 38 km/h'),
      (Locale('en'), WeatherUnit.imperial, 23.9, 'Max gust 24 mph today'),
      (Locale('zh'), WeatherUnit.imperial, 23.9, '今日最大阵风 24 mph'),
      // Rounded as the wind is: one decimal under 10.
      (Locale('en'), WeatherUnit.metric, 7.46, 'Max gust 7.5 km/h today'),
    ]) {
      testWidgets('under the current wind: "$subtitle"', (tester) async {
        final (report, _) = (await tester.runAsync(
          () => _openMeteo(unit: unit, gusts: [gusts, 50]),
        ))!;
        await _pumpTiles(
          tester,
          locale: locale,
          width: 390,
          textScale: 1,
          textSize: 14,
          report: report,
        );
        expect(_windTexts(tester), [
          locale.languageCode == 'en' ? 'Wind' : '风速',
          unit == WeatherUnit.metric ? '14 km/h SW' : '14 mph SW',
          subtitle,
        ]);
      });
    }

    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('a °C/°F tap shows the °F answer\'s, '
          '${locale.languageCode}', (tester) async {
        // The °F request's own 30 mph: 38.4 km/h converted would read 24.
        final (reports, _) = (await tester.runAsync(
          () => _openMeteoBoth(imperialGusts: const [30.0, 31.1]),
        ))!;
        final en = locale.languageCode == 'en';
        final h = await _pumpReport(
          tester,
          locale: locale,
          openMeteo: _Answers(reports),
        );
        expect(
          _windTexts(tester).last,
          en ? 'Max gust 38 km/h today' : '今日最大阵风 38 km/h',
        );
        await tester.tap(findTooltip(h.l10n.weatherToggleUnits));
        await _settle(tester);
        expect(
          _windTexts(tester).last,
          en ? 'Max gust 30 mph today' : '今日最大阵风 30 mph',
        );
      });
    }

    for (final (what, gusts) in const [
      ('a payload without it, as before this build', null),
      ('a null for today', [null, 40.0]),
      ('an empty list', <double>[]),
    ]) {
      testWidgets('no subtitle from $what', (tester) async {
        final (report, _) = (await tester.runAsync(
          () => _openMeteo(
            unit: WeatherUnit.metric,
            gusts: gusts,
            omitGusts: gusts == null,
          ),
        ))!;
        await _pumpTiles(
          tester,
          locale: const Locale('en'),
          width: 390,
          textScale: 1,
          textSize: 14,
          report: report,
        );
        expect(_windTexts(tester), ['Wind', '14 km/h SW']);
      });
    }
  });

  group('Visibility and Cloud cover', () {
    for (final unit in WeatherUnit.values) {
      test('Open-Meteo is asked for both, ${unit.name}', () async {
        final (_, query) = await _openMeteo(unit: unit);
        expect(
          (query['current'] as String).split(','),
          containsAll(['visibility', 'cloud_cover']),
        );
      });
    }

    // Open-Meteo sends metres in both unit systems.
    for (final (locale, unit, metres, shown) in const [
      (Locale('en'), WeatherUnit.metric, 24140.0, '24 km'),
      (Locale('zh'), WeatherUnit.metric, 4500.0, '4.5 km'),
      (Locale('en'), WeatherUnit.metric, 200.0, '200 m'),
      (Locale('zh'), WeatherUnit.metric, 50.0, '50 m'),
      (Locale('en'), WeatherUnit.imperial, 24140.0, '15 mi'),
      (Locale('zh'), WeatherUnit.imperial, 4500.0, '2.8 mi'),
      (Locale('en'), WeatherUnit.imperial, 200.0, '0.1 mi'),
      (Locale('en'), WeatherUnit.imperial, 50.0, '160 ft'),
      // Feet up to where miles read 0.1, with no jump: 0.095 mi is 153 m.
      (Locale('en'), WeatherUnit.imperial, 120.0, '390 ft'),
      (Locale('zh'), WeatherUnit.imperial, 150.0, '490 ft'),
      (Locale('en'), WeatherUnit.imperial, 155.0, '0.1 mi'),
    ]) {
      testWidgets('${metres.toInt()} m reads "$shown" in ${unit.name}, '
          'cloud cover "75%", ${locale.languageCode}', (tester) async {
        final (report, _) = (await tester.runAsync(
          () => _openMeteo(unit: unit, visibility: metres),
        ))!;
        await _pumpTiles(
          tester,
          locale: locale,
          width: 390,
          textScale: 1,
          textSize: 14,
          report: report,
        );
        final l10n = await AppLocalizations.delegate.load(locale);
        expect(_visibilityTexts(), [l10n.weatherVisibility, shown]);
        expect(_cloudTexts(), [_cloudCover[locale.languageCode], '75%']);
      });
    }

    testWidgets('each unit reads visibility from its own answer and keeps '
        'cloud cover', (tester) async {
      final (reports, _) = (await tester.runAsync(
        () => _openMeteoBoth(visibility: 4500),
      ))!;
      for (final (shown, unit) in const [
        ('2.8 mi', WeatherUnit.imperial),
        ('4.5 km', WeatherUnit.metric),
      ]) {
        await _pumpTiles(
          tester,
          locale: const Locale('en'),
          width: 390,
          textScale: 1,
          textSize: 14,
          report: reports[unit],
        );
        expect(_visibilityTexts(), ['Visibility', shown]);
        expect(_cloudTexts(), ['Cloud cover', '75%']);
      }
    });

    testWidgets('a payload in feet still reads in km', (tester) async {
      final (report, _) = (await tester.runAsync(
        () => _openMeteo(
          unit: WeatherUnit.metric,
          visibility: 4500 / 0.3048,
          visibilityUnit: 'ft',
        ),
      ))!;
      await _pumpTiles(
        tester,
        locale: const Locale('en'),
        width: 390,
        textScale: 1,
        textSize: 14,
        report: report,
      );
      expect(_visibilityTexts(), ['Visibility', '4.5 km']);
    });

    for (final (what, omitVisibility, visibility, omitCloud, cloud) in const [
      ('no visibility', true, null, false, 75),
      ('a null visibility', false, null, false, 75),
      ('no cloud cover', false, 16000.0, true, null),
      ('a null cloud cover', false, 16000.0, false, null),
      ('neither', true, null, true, null),
    ]) {
      testWidgets('$what hides its tile, and the rows stay even', (
        tester,
      ) async {
        final (report, _) = (await tester.runAsync(
          () => _openMeteo(
            unit: WeatherUnit.metric,
            omitVisibility: omitVisibility,
            visibility: visibility,
            omitCloud: omitCloud,
            cloudCover: cloud,
          ),
        ))!;
        await _pumpTiles(
          tester,
          locale: const Locale('en'),
          width: 390,
          textScale: 1,
          textSize: 14,
          report: report,
        );
        expect(
          _visibilityTexts(),
          visibility == null ? isEmpty : ['Visibility', '16 km'],
        );
        expect(_cloudTexts(), cloud == null ? isEmpty : ['Cloud cover', '75%']);
        final tiles = [
          for (final e in _tiles.evaluate())
            tester.getRect(find.byElementPredicate((x) => x == e)),
        ];
        expect(
          tiles,
          hasLength(8 + (visibility == null ? 0 : 1) + (cloud == null ? 0 : 1)),
        );
        for (var i = 0; i + 1 < tiles.length; i += 2) {
          expect(tiles[i + 1].top, tiles[i].top);
          expect(tiles[i + 1].height, closeTo(tiles[i].height, 0.01));
        }
      });
    }
  });

  group('switching the air-quality source', () {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      final lang = locale.languageCode;

      testWidgets('to WAQI: the tile spins, named Stations and read as '
          'loading, until the station reading comes, $lang', (tester) async {
        final semantics = tester.ensureSemantics();
        final h = await _pumpReport(tester, locale: locale);
        final l10n = h.l10n;
        expect(_reading(55), findsOneWidget);
        h.station.gates[1] = Completer<void>();

        await _choose(tester, l10n, AirQualitySource.waqi, token: 'token');
        expect(h.om.calls, 2, reason: 'saved and fetched again');
        expect(_spinner, findsOneWidget, reason: 'spins after the switch');
        expect(_reading(55), findsNothing, reason: 'not the old reading');
        expect(_inTile(find.text(l10n.weatherAqiSourceStations)), findsOne);
        final data = tester.getSemantics(_aqiTile).getSemanticsData();
        expect(data.label, l10n.weatherAirQuality);
        expect(data.value, l10n.commonLoading);

        h.station.gates[1]!.complete();
        await _settle(tester);
        expect(_spinner, findsNothing);
        expect(_reading(25), findsOneWidget);
        expect(_inTile(find.text(l10n.weatherAqiSourceStations)), findsOne);
        final done = tester.getSemantics(_aqiTile).getSemanticsData();
        expect(done.label, startsWith('${l10n.weatherAirQuality}\n25'));
        expect(done.value, isEmpty);
        semantics.dispose();
      });

      testWidgets('to Open-Meteo: the tile spins, named Estimate, until the '
          'estimate comes, $lang', (tester) async {
        final h = await _pumpReport(
          tester,
          locale: locale,
          token: 'token',
          source: AirQualitySource.waqi,
        );
        final l10n = h.l10n;
        expect(_reading(25), findsOneWidget);
        h.om.gates[2] = Completer<void>();

        await _choose(tester, l10n, AirQualitySource.openMeteo);
        expect(_spinner, findsOneWidget);
        expect(_reading(25), findsNothing);
        expect(_inTile(find.text(l10n.weatherAqiSourceModel)), findsOne);

        h.om.gates[2]!.complete();
        await _settle(tester);
        expect(_spinner, findsNothing);
        expect(_reading(62), findsOneWidget);
        expect(_inTile(find.text(l10n.weatherAqiSourceModel)), findsOne);
      });
    }

    testWidgets('the same source changes nothing: WAQI without a token is '
        'Open-Meteo, a token typed for Open-Meteo leaves it Open-Meteo, and '
        'the same token again, spaces around it or not, keeps WAQI', (
      tester,
    ) async {
      final h = await _pumpReport(tester, locale: const Locale('en'));
      final l10n = h.l10n;
      h.om.gates[2] = Completer<void>();
      // WAQI chosen without a token saves Open-Meteo, the source in use.
      await _choose(tester, l10n, AirQualitySource.waqi);
      expect(h.om.calls, 2, reason: 'saved and fetched again, as before');
      expect(_spinner, findsNothing);
      expect(_reading(55), findsOneWidget);
      h.om.gates[2]!.complete();
      await _settle(tester);
      expect(_reading(62), findsOneWidget);

      // Open-Meteo again.
      h.om.gates[3] = Completer<void>();
      await _choose(tester, l10n, AirQualitySource.openMeteo);
      expect(h.om.calls, 3);
      expect(_spinner, findsNothing);
      expect(_reading(62), findsOneWidget);
      h.om.gates[3]!.complete();
      await _settle(tester);

      // Open-Meteo, with a token typed in WAQI's field: still Open-Meteo.
      h.om.gates[4] = Completer<void>();
      await _choose(tester, l10n, AirQualitySource.openMeteo, token: 'other');
      expect(h.om.calls, 4);
      expect(_spinner, findsNothing);
      expect(_reading(63), findsOneWidget);
      h.om.gates[4]!.complete();
      await _settle(tester);

      // On WAQI, the same token again.
      await _choose(tester, l10n, AirQualitySource.waqi, token: 'one');
      await _settle(tester);
      expect(_reading(25), findsOneWidget);
      h.station.gates[2] = Completer<void>();
      await _choose(tester, l10n, AirQualitySource.waqi, token: 'one');
      expect(h.station.calls, 2);
      expect(_spinner, findsNothing);
      expect(_reading(25), findsOneWidget);
      h.station.gates[2]!.complete();
      await _settle(tester);

      // The same token with spaces around it: saved trimmed, the same.
      h.station.gates[3] = Completer<void>();
      await _choose(tester, l10n, AirQualitySource.waqi, token: ' one ');
      expect(h.station.calls, 3);
      expect(_spinner, findsNothing);
      expect(_reading(25), findsOneWidget);
      h.station.gates[3]!.complete();
      await _settle(tester);
    });

    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('a new token on WAQI spins as a switch does, then shows the '
          'station reading, or the estimate with the red dot if rejected '
          'again, ${locale.languageCode}', (tester) async {
        final h = await _pumpReport(
          tester,
          locale: locale,
          token: 'bad',
          source: AirQualitySource.waqi,
          stationMode: _StationMode.rejected,
        );
        final l10n = h.l10n;
        final red = _inTile(_dot(AppTheme.light().colorScheme.error));
        final stations = _inTile(find.text(l10n.weatherAqiSourceStations));
        expect(_reading(55), findsOneWidget);
        expect(red, findsOneWidget);

        // The owner's case: a rejected token replaced by a good one.
        h.station.mode = _StationMode.reading;
        h.station.gates[2] = Completer<void>();
        await _choose(tester, l10n, AirQualitySource.waqi, token: 'good');
        expect(_spinner, findsOneWidget, reason: 'spins on a new token');
        expect(_reading(55), findsNothing);
        expect(red, findsNothing);
        expect(stations, findsOne);
        h.station.gates[2]!.complete();
        await _settle(tester);
        expect(_spinner, findsNothing);
        expect(_reading(25), findsOneWidget);
        expect(stations, findsOne);

        // A new token rejected again: the estimate with the red dot.
        h.station.mode = _StationMode.rejected;
        h.station.gates[3] = Completer<void>();
        await _choose(tester, l10n, AirQualitySource.waqi, token: 'worse');
        expect(_spinner, findsOneWidget);
        expect(_reading(25), findsNothing);
        expect(stations, findsOne);
        h.station.gates[3]!.complete();
        await _settle(tester);
        expect(_spinner, findsNothing);
        expect(_reading(63), findsOneWidget);
        expect(_inTile(find.text(l10n.weatherAqiSourceModel)), findsOne);
        expect(red, findsOneWidget);
      });
    }

    for (final (locale, fails) in const [
      (Locale('en'), true),
      (Locale('zh'), true),
      (Locale('en'), false),
    ]) {
      testWidgets('a fetch that ${fails ? 'fails' : 'finds nothing'} leaves '
          'the tile as an air-quality failure reads, not the old reading, '
          'through a °C/°F tap, ${locale.languageCode}', (tester) async {
        final h = await _pumpReport(tester, locale: locale);
        final l10n = h.l10n;
        h.om.gates[2] = Completer<void>();
        (fails ? h.om.failing : h.om.empty).add(2);

        await _choose(tester, l10n, AirQualitySource.waqi, token: 'token');
        expect(_spinner, findsOneWidget);
        if (fails) {
          // A °C/°F tap while it loads keeps it loading.
          await tester.tap(findTooltip(l10n.weatherToggleUnits));
          await tester.pump();
          expect(_spinner, findsOneWidget);
        }

        h.om.gates[2]!.complete();
        await _settle(tester);
        expect(find.text(l10n.actionRetry), findsOneWidget);
        expect(_spinner, findsNothing);
        expect(_reading(55), findsNothing, reason: 'the old source');
        expect(_inTile(find.text('—')), findsOneWidget);
        // As a report without air quality reads: the estimate badge.
        expect(_inTile(find.text(l10n.weatherAqiSourceModel)), findsOne);

        await tester.tap(findTooltip(l10n.weatherToggleUnits));
        await _settle(tester);
        expect(_reading(55), findsNothing, reason: 'not back on a °C/°F tap');
        expect(_inTile(find.text('—')), findsOneWidget);
      });
    }

    testWidgets('a rejected token or no station reading ends the spinner on '
        'the estimate, as before', (tester) async {
      final h = await _pumpReport(tester, locale: const Locale('en'));
      final l10n = h.l10n;
      final scheme = AppTheme.light().colorScheme;

      h.station.mode = _StationMode.rejected;
      h.station.gates[1] = Completer<void>();
      await _choose(tester, l10n, AirQualitySource.waqi, token: 'bad');
      expect(_spinner, findsOneWidget);
      h.station.gates[1]!.complete();
      await _settle(tester);
      expect(_spinner, findsNothing);
      expect(_reading(62), findsOneWidget);
      expect(_inTile(find.text(l10n.weatherAqiSourceModel)), findsOne);
      expect(_inTile(_dot(scheme.error)), findsOneWidget);

      // Back to Open-Meteo, then WAQI with a station that has no reading.
      await _choose(tester, l10n, AirQualitySource.openMeteo);
      await _settle(tester);
      h.station.mode = _StationMode.none;
      h.station.gates[2] = Completer<void>();
      await _choose(tester, l10n, AirQualitySource.waqi, token: 'good');
      expect(_spinner, findsOneWidget);
      h.station.gates[2]!.complete();
      await _settle(tester);
      expect(_spinner, findsNothing);
      expect(_reading(64), findsOneWidget);
      expect(_inTile(find.text(l10n.weatherAqiSourceModel)), findsOne);
      expect(_inTile(_dot(scheme.error)), findsNothing);
    });

    testWidgets('away from WAQI, a failed fetch leaves no WAQI credit and '
        'the estimate badge, while it loads and after', (tester) async {
      final h = await _pumpReport(
        tester,
        locale: const Locale('en'),
        token: 'token',
        source: AirQualitySource.waqi,
      );
      final l10n = h.l10n;
      final waqi = find.textContaining('WAQI');
      expect(_reading(25), findsOneWidget);
      expect(waqi, findsOneWidget, reason: 'the Sources footer credits it');
      h.om.gates[2] = Completer<void>();
      h.om.failing.add(2);

      await _choose(tester, l10n, AirQualitySource.openMeteo);
      expect(_spinner, findsOneWidget);
      expect(waqi, findsNothing, reason: 'no credit while it loads');
      expect(_inTile(find.text(l10n.weatherAqiSourceModel)), findsOne);

      h.om.gates[2]!.complete();
      await _settle(tester);
      expect(find.text(l10n.actionRetry), findsOneWidget);
      expect(_inTile(find.text('—')), findsOneWidget);
      expect(waqi, findsNothing, reason: 'no credit after the failure');
      expect(_inTile(find.text(l10n.weatherAqiSourceModel)), findsOne);
      expect(_inTile(find.text(l10n.weatherAqiSourceStations)), findsNothing);
    });

    testWidgets('away from a rejected token, a failed fetch leaves no red '
        'dot and no rejected token', (tester) async {
      final h = await _pumpReport(
        tester,
        locale: const Locale('en'),
        token: 'bad',
        source: AirQualitySource.waqi,
        stationMode: _StationMode.rejected,
      );
      final l10n = h.l10n;
      final red = _inTile(_dot(AppTheme.light().colorScheme.error));
      expect(red, findsOneWidget);
      expect(
        h.c.read(weatherControllerProvider).report!.waqiTokenRejected,
        isTrue,
      );
      h.om.gates[2] = Completer<void>();
      h.om.failing.add(2);

      await _choose(tester, l10n, AirQualitySource.openMeteo);
      expect(_spinner, findsOneWidget);
      expect(red, findsNothing);

      h.om.gates[2]!.complete();
      await _settle(tester);
      expect(find.text(l10n.actionRetry), findsOneWidget);
      expect(_inTile(find.text('—')), findsOneWidget);
      expect(red, findsNothing, reason: 'no red dot after the failure');
      expect(
        h.c.read(weatherControllerProvider).report!.waqiTokenRejected,
        isFalse,
      );
    });

    for (final stale in ['before', 'after']) {
      testWidgets('a second switch while it loads shows the latest source '
          'only, the first one\'s reading coming $stale', (tester) async {
        final h = await _pumpReport(tester, locale: const Locale('en'));
        final l10n = h.l10n;
        h.station.gates[1] = Completer<void>();
        await _choose(tester, l10n, AirQualitySource.waqi, token: 'token');
        expect(_spinner, findsOneWidget);

        h.om.gates[3] = Completer<void>();
        await _choose(tester, l10n, AirQualitySource.openMeteo);
        expect(_spinner, findsOneWidget);
        expect(_inTile(find.text(l10n.weatherAqiSourceModel)), findsOne);

        if (stale == 'before') {
          h.station.gates[1]!.complete();
          await _settle(tester);
          expect(_spinner, findsOneWidget, reason: 'still waits for the 2nd');
          expect(_reading(25), findsNothing);
          h.om.gates[3]!.complete();
          await _settle(tester);
        } else {
          h.om.gates[3]!.complete();
          await _settle(tester);
          h.station.gates[1]!.complete();
          await _settle(tester);
        }
        expect(_spinner, findsNothing);
        expect(_reading(63), findsOneWidget);
        expect(_reading(25), findsNothing);
        expect(_inTile(find.text(l10n.weatherAqiSourceModel)), findsOne);
      });
    }
  });
}

typedef _Tile = ({String label, Rect rect, double content});

final _tiles = find.byWidgetPredicate(
  (w) => w.runtimeType.toString() == '_DetailChip',
);

/// How tall [tile]'s content is: its lowest text, icon or badge, with the
/// 10 px padding and the 1 px border under it; the Air quality tile, which
/// opens something, draws its outline on its own Material, which pads
/// nothing (owner, 2026-11-25, TOOLS-48 line 8 A).
double _contentBottom(WidgetTester tester, Element tile) {
  final of = find.byElementPredicate((x) => x == tile);
  final top = tester.getRect(of).top;
  final tappable = (tile.widget as dynamic).onTap != null;
  var bottom = top;
  for (final part in [
    find.descendant(of: of, matching: find.byType(Text)),
    find.descendant(of: of, matching: find.byType(Icon)),
  ]) {
    for (final e in part.evaluate()) {
      final rect = tester.getRect(find.byElementPredicate((x) => x == e));
      if (rect.bottom > bottom) bottom = rect.bottom;
    }
  }
  return bottom + (tappable ? 10 : 11) - top;
}

Future<void> _pumpTiles(
  WidgetTester tester, {
  required Locale locale,
  required double width,
  required double textScale,
  required double textSize,
  _Data? data,
  WeatherReport? report,
}) async {
  // Dio's futures need the real clock.
  report ??= (await tester.runAsync(
    () => _openMeteo(
      unit: WeatherUnit.metric,
      gusts: data == _Data.noGust ? null : const [38.4, 50],
      omitGusts: data == _Data.noGust,
      humidity: data != _Data.noHumidity,
      omitCloud: data == _Data.noCloud,
    ),
  ))!.$1;
  final size = Size(width, 1400);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    l10nHost(
      Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: Scaffold(
            body: WeatherPanel(
              report: report!,
              onRefresh: () {},
              onToggleUnit: () {},
              hasWaqiToken: true,
            ),
          ),
        ),
      ),
      locale: locale,
      theme: AppTheme.light(
        themeSize: textSize,
        font: const AppFont(family: 'Roboto'),
      ),
    ),
  );
  await tester.pump();
}

/// What a place's report has: everything Open-Meteo sends; no gust for
/// today; no humidity, which moves every later tile one place on; or no
/// cloud cover, which moves the tiles after Visibility.
enum _Data {
  full('every tile'),
  noGust('no gust'),
  noHumidity('no humidity'),
  noCloud('no cloud cover');

  const _Data(this.what);
  final String what;
}

/// The report Open-Meteo's client gives for [unit] and that unit's forecast
/// request's query; see [_openMeteoBoth].
Future<(WeatherReport, Map<String, dynamic>)> _openMeteo({
  required WeatherUnit unit,
  List<double?>? gusts = const [38.4, 50],
  bool omitGusts = false,
  bool humidity = true,
  double? visibility = 16000,
  bool omitVisibility = false,
  String visibilityUnit = 'm',
  int? cloudCover = 75,
  bool omitCloud = false,
}) async {
  final (reports, queries) = await _openMeteoBoth(
    gusts: gusts,
    omitGusts: omitGusts,
    humidity: humidity,
    visibility: visibility,
    omitVisibility: omitVisibility,
    visibilityUnit: visibilityUnit,
    cloudCover: cloudCover,
    omitCloud: omitCloud,
  );
  return (reports[unit]!, queries[unit]!);
}

/// Both units' reports from Open-Meteo's client, each request answered with
/// a payload with today's strongest gust first in [gusts] ([imperialGusts]
/// for the °F request, when given; none at all when [omitGusts]), the
/// current [visibility] in metres (or in [visibilityUnit]) and [cloudCover]
/// (each left out when omitted), and each unit's forecast request's query.
Future<(WeatherReports, Map<WeatherUnit, Map<String, dynamic>>)>
_openMeteoBoth({
  List<double?>? gusts = const [38.4, 50],
  List<double?>? imperialGusts,
  bool omitGusts = false,
  bool humidity = true,
  double? visibility = 16000,
  bool omitVisibility = false,
  String visibilityUnit = 'm',
  int? cloudCover = 75,
  bool omitCloud = false,
}) async {
  final queries = <WeatherUnit, Map<String, dynamic>>{};
  final dio = Dio()
    ..interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (options.uri.host.startsWith('air-quality')) {
            handler.resolve(
              Response(
                requestOptions: options,
                data: <String, dynamic>{
                  'current': {'us_aqi': 42},
                },
              ),
            );
            return;
          }
          final unit =
              options.queryParameters['temperature_unit'] == 'fahrenheit'
              ? WeatherUnit.imperial
              : WeatherUnit.metric;
          queries[unit] = options.queryParameters;
          final dayGusts = unit == WeatherUnit.imperial
              ? imperialGusts ?? gusts
              : gusts;
          handler.resolve(
            Response(
              requestOptions: options,
              data: <String, dynamic>{
                'utc_offset_seconds': 0,
                'current_units': {'visibility': visibilityUnit},
                'current': {
                  'time': '2026-11-20T15:00',
                  'temperature_2m': 12,
                  'relative_humidity_2m': ?(humidity ? 81 : null),
                  'apparent_temperature': 10,
                  'is_day': 1,
                  'weather_code': 2,
                  'wind_speed_10m': 14.2,
                  'wind_direction_10m': 225,
                  'pressure_msl': 1012.4,
                  'dew_point_2m': 8,
                  'uv_index': 2.4,
                  if (!omitVisibility) 'visibility': visibility,
                  if (!omitCloud) 'cloud_cover': cloudCover,
                },
                'daily': {
                  'time': ['2026-11-20', '2026-11-21'],
                  'weather_code': [2, 3],
                  'temperature_2m_max': [14, 13],
                  'temperature_2m_min': [7, 6],
                  'precipitation_probability_max': [10, 20],
                  'sunrise': ['2026-11-20T07:12', '2026-11-21T07:14'],
                  'sunset': ['2026-11-20T16:05', '2026-11-21T16:04'],
                  'uv_index_max': [3.1, 2.0],
                  if (!omitGusts) 'wind_gusts_10m_max': dayGusts,
                },
              },
            ),
          );
        },
      ),
    );
  final reports = await OpenMeteoClient(
    dio,
  ).fetchReports(const GeoCity(name: 'London', lat: 51.5, lon: -0.1));
  return (reports!, queries);
}

/// The Wind tile's texts, top to bottom.
List<String> _windTexts(WidgetTester tester) => _tileTexts(Icons.air);

/// The texts of the tile with [icon], top to bottom; none when it isn't shown.
List<String> _tileTexts(IconData icon) => [
  for (final e
      in find
          .descendant(
            of: find.ancestor(of: find.byIcon(icon), matching: _tiles),
            matching: find.byType(Text),
          )
          .evaluate())
    (e.widget as Text).data!,
];

/// The Cloud cover tile's label (literal: the key is new in this build).
const _cloudCover = {'en': 'Cloud cover', 'zh': '云量'};

/// The Visibility and Cloud cover tiles' texts.
List<String> _visibilityTexts() => _tileTexts(Icons.visibility_outlined);
List<String> _cloudTexts() => _tileTexts(Icons.cloud_outlined);

const _paris = GeoCity(name: 'Paris', lat: 48.85, lon: 2.35);

/// Open-Meteo: the first report's estimate reads 55, each later one 60 plus
/// its call's number. A call may be held on a gate, fail, or find nothing.
class _OpenMeteo extends OpenMeteoClient {
  _OpenMeteo() : super(Dio());
  int calls = 0;
  final gates = <int, Completer<void>>{};
  final failing = <int>{};
  final empty = <int>{};

  @override
  Future<WeatherReports?> fetchReports(
    GeoCity place, {
    LlmCancelToken? cancel,
  }) async {
    final call = ++calls;
    if (gates[call] case final gate?) await gate.future;
    if (failing.contains(call)) {
      throw ToolServiceFailure(DioException(requestOptions: RequestOptions()));
    }
    if (empty.contains(call)) return null;
    return bothUnits(
      (unit) => WeatherReport(
        city: place.name,
        unit: unit,
        current: const CurrentWeather(
          temp: 12,
          condition: WeatherCondition.partlyCloudyDay,
          humidity: 81,
          windSpeed: 14,
          windDir: 'SW',
          uvIndex: 2.4,
          maxUvToday: 3.1,
          pressure: 1012,
          dewPoint: 8,
        ),
        airQuality: AirQuality(
          aqi: call == 1 ? 55 : 60 + call,
          scale: AqiScale.us,
        ),
        sun: const SunTimes(sunrise: '07:12', sunset: '16:05'),
        sources: const [
          WeatherSource(title: 'Open-Meteo', url: 'https://open-meteo.com'),
          WeatherSource(
            title: 'Open-Meteo',
            url: 'https://open-meteo.com',
            contribution: SourceContribution.modeledAirQuality,
          ),
        ],
      ),
    );
  }
}

enum _StationMode { reading, rejected, none }

/// WAQI's station feed: a reading of 25, a rejected token, or no reading.
class _Station {
  int calls = 0;
  final gates = <int, Completer<void>>{};
  _StationMode mode = _StationMode.reading;

  Future<AirQuality?> fetch() async {
    final call = ++calls;
    if (gates[call] case final gate?) await gate.future;
    return switch (mode) {
      _StationMode.rejected => throw const WaqiTokenRejected(),
      _StationMode.none => null,
      _StationMode.reading => const AirQuality(aqi: 25, scale: AqiScale.us),
    };
  }
}

class _Waqi extends WaqiClient {
  _Waqi(this._token, this._station) : super(Dio(), _token);
  final String _token;
  final _Station _station;

  @override
  bool get isConfigured => _token.trim().isNotEmpty;

  @override
  Future<AirQuality?> fetch(double lat, double lon, {LlmCancelToken? cancel}) =>
      _station.fetch();
}

/// Open-Meteo answering every fetch with [reports], as its client read them.
class _Answers extends OpenMeteoClient {
  _Answers(this.reports) : super(Dio());
  final WeatherReports reports;

  @override
  Future<WeatherReports?> fetchReports(
    GeoCity place, {
    LlmCancelToken? cancel,
  }) async => reports;
}

/// The Weather screen showing Paris, fetched with [source] and [token], from
/// [openMeteo] when given (else the returned `om`).
Future<
  ({
    ProviderContainer c,
    _OpenMeteo om,
    _Station station,
    AppLocalizations l10n,
  })
>
_pumpReport(
  WidgetTester tester, {
  required Locale locale,
  String token = '',
  AirQualitySource source = AirQualitySource.openMeteo,
  _StationMode stationMode = _StationMode.reading,
  OpenMeteoClient? openMeteo,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 1400);
  addTearDown(tester.view.reset);
  final db = AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final om = _OpenMeteo();
  final station = _Station()..mode = stationMode;
  final c = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      secureKeyStoreProvider.overrideWithValue(MemoryKeyStore.of(db)),
      openMeteoClientProvider.overrideWithValue(openMeteo ?? om),
      waqiClientProvider.overrideWith(
        (ref) => _Waqi(ref.watch(waqiTokenProvider), station),
      ),
    ],
  );
  addTearDown(c.dispose);
  await c.read(weatherUnitProvider.notifier).ready;
  await c.read(weatherUnitProvider.notifier).set(WeatherUnit.metric);
  await c.read(airQualitySourceProvider.notifier).ready;
  if (token.isNotEmpty) await c.read(waqiTokenProvider.notifier).set(token);
  await c.read(airQualitySourceProvider.notifier).set(source);
  await c.read(weatherControllerProvider.notifier).fetchAt(_paris);
  await tester.pumpWidget(
    l10nProviderHost(
      c,
      const WeatherScreen(),
      locale: locale,
      theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
    ),
  );
  await tester.pumpAndSettle();
  return (
    c: c,
    om: om,
    station: station,
    l10n: await AppLocalizations.delegate.load(locale),
  );
}

/// Opens the source sheet from the AQI tile, chooses [source] (with [token]
/// typed in when given) and saves. Frames are pumped, not settled: a spinner
/// may be turning.
Future<void> _choose(
  WidgetTester tester,
  AppLocalizations l10n,
  AirQualitySource source, {
  String? token,
}) async {
  await tester.tap(_inTile(find.text(l10n.weatherAirQuality)));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  final sheet = find.byType(AqiSettingsSheet);
  await tester.tap(
    find.descendant(
      of: sheet,
      matching: find.text(
        source == AirQualitySource.waqi
            ? AirQualitySource.waqiName
            : AirQualitySource.openMeteoName,
      ),
    ),
  );
  await tester.pump();
  if (token != null) {
    await tester.enterText(
      find.descendant(of: sheet, matching: find.byType(TextField)),
      token,
    );
    await tester.pump();
  }
  final save = find.descendant(of: sheet, matching: find.text(l10n.actionSave));
  await tester.ensureVisible(save);
  await tester.tap(save);
  await _settle(tester);
  expect(sheet, findsNothing, reason: 'saved and closed');
}

/// Lets the sheet close and the fakes' futures run, a spinner or not.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

final _aqiTile = find.ancestor(
  of: find.byIcon(Icons.eco_outlined),
  matching: _tiles,
);

Finder _inTile(Finder finder) =>
    find.descendant(of: _aqiTile, matching: finder);

final _spinner = _inTile(find.byType(CircularProgressIndicator));

/// The tile's value reading [aqi] (and its band).
Finder _reading(int aqi) => _inTile(find.textContaining(RegExp('^$aqi ')));

Finder _dot(Color color) => find.byWidgetPredicate(
  (w) =>
      w is Container &&
      w.decoration is BoxDecoration &&
      (w.decoration as BoxDecoration).color == color,
);
