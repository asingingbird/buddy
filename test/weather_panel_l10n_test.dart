import 'package:buddy/features/weather/weather_labels.dart';
import 'package:buddy/features/weather/weather_panel.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// The weather panel, measured on the rendered tree in Chinese.
///
/// Everything else in this panel was already catalog-driven, so the section
/// headings and the chip labels read Chinese — and the four values a user
/// actually looks at read English, because they arrived as English STRINGS from
/// the backend and were printed verbatim:
///
///   * the hero condition, from Open-Meteo's WMO table ("Partly cloudy")
///   * the air-quality band, from WAQI's own category ("Unhealthy")
///   * the daily headings, from the mapper's `'Today'` / `_weekdays` literals
///   * every clock — the hero's local time, the hourly strip, sunrise/sunset —
///     from a hand-rolled 12-hour formatter ("3 PM", "6:59 PM")
///
/// A hardcoded-literal scanner cannot see any of these: not one English word is
/// written in `weather_panel.dart`. They are DATA, formatted one layer down in
/// the mapper. So the guard has to be a rendered-tree assertion in both
/// directions: the Chinese words appear, AND the English shapes that used to
/// ship are absent from the whole panel.
///
/// The report is built with the raw ids and instants a backend supplies (the
/// condition enum, the AQI number, timestamps) — NOT with pre-formatted labels —
/// because that is the contract the fix rests on: rendering resolves the ids at
/// the edge, and the English the vendor sent stays on the model for the cache
/// and the logs.
void main() {
  test(
    'WAQI subtitle uses 令牌 for access credentials, not model Token counts',
    () async {
      final zh = await AppLocalizations.delegate.load(const Locale('zh'));
      expect(zh.weatherAqiWaqiDesc, contains('令牌'));
      expect(zh.weatherAqiWaqiDesc, isNot(contains('Token')));
    },
  );

  /// A fixed "now" on the location's clock, so "Today"/"Tomorrow" and the
  /// weekday of the third row are deterministic. A Monday afternoon: the hero
  /// clock is 15:07, which is 3:07 PM in English — the exact shape the 12-hour
  /// formatter used to print into a Chinese panel.
  final localNow = DateTime(2026, 8, 3, 15, 7);

  WeatherReport report() => WeatherReport(
    // The city is what the user typed and what the geocoder resolved —
    // never copy, so it stays Latin in a Chinese panel.
    city: 'Mountain View',
    resolvedName: 'Mountain View, Santa Clara, California, United States',
    // Both spellings of the same instant, exactly as the mapper produces
    // them: the English label it has always carried for the cache/log, and
    // the instant the panel is required to format instead.
    localTime: '3:07 PM',
    localTimeAt: localNow,
    current: const CurrentWeather(
      temp: 21,
      feelsLike: 20,
      // The vendor's own sentence, in English. Preserved on the model and
      // required NOT to reach the screen.
      conditionText: 'Partly cloudy',
      condition: WeatherCondition.partlyCloudyDay,
      humidity: 55,
    ),
    hourly: [
      HourlyEntry(
        time: '3 PM',
        at: localNow,
        temp: 21,
        condition: WeatherCondition.partlyCloudyDay,
        precipProb: 10,
      ),
      HourlyEntry(
        time: '4 PM',
        at: localNow.add(const Duration(hours: 1)),
        temp: 22,
        condition: WeatherCondition.cloudy,
      ),
    ],
    daily: [
      DailyEntry(
        date: 'Today',
        at: DateTime(2026, 8, 3),
        high: 24,
        low: 15,
        condition: WeatherCondition.partlyCloudyDay,
      ),
      DailyEntry(
        date: 'Tue',
        at: DateTime(2026, 8, 4),
        high: 26,
        low: 16,
        condition: WeatherCondition.clearDay,
      ),
      DailyEntry(
        date: 'Wed',
        at: DateTime(2026, 8, 5),
        high: 25,
        low: 16,
        condition: WeatherCondition.rain,
        precipProb: 60,
      ),
    ],
    // 175 on the US EPA scale is the "Unhealthy" band — the English word
    // WAQI sends, kept on the model, and the one that must not be rendered.
    airQuality: const AirQuality(
      aqi: 175,
      category: 'Unhealthy',
      scale: AqiScale.us,
      dominantPollutant: 'PM2.5',
    ),
    sun: SunTimes(
      sunrise: '6:11 AM',
      sunset: '8:59 PM',
      sunriseAt: DateTime(2026, 8, 3, 6, 11),
      sunsetAt: DateTime(2026, 8, 3, 20, 59),
    ),
    sources: const [
      WeatherSource(title: 'Open-Meteo', url: 'https://open-meteo.com'),
    ],
  );

  Future<AppLocalizations> pumpPanel(
    WidgetTester tester, {
    required String locale,
  }) async {
    // Tall enough that the daily forecast and the detail chips are laid out —
    // the panel is a ListView, so an off-screen row is never built and an
    // absence assertion on it would pass vacuously.
    await tester.binding.setSurfaceSize(const Size(500, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      l10nHost(
        WeatherPanel(report: report(), onRefresh: () {}, onToggleUnit: () {}),
        locale: Locale(locale),
        theme: l10nTheme(),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    return AppLocalizations.delegate.load(Locale(locale));
  }

  testWidgets('temperature text scales while its weather icon stays fixed', (
    tester,
  ) async {
    Size? initialIcon;
    double? initialTextSize;
    final weather = WeatherReport(
      city: 'City',
      current: const CurrentWeather(
        temp: 57,
        condition: WeatherCondition.clearDay,
      ),
    );
    for (final width in [390.0, 1280.0]) {
      await tester.binding.setSurfaceSize(Size(width, 2400));
      for (final textSize in [10.0, 20.0]) {
        for (final osScale in [1.0, 2.0]) {
          await tester.pumpWidget(
            l10nHost(
              MediaQuery(
                data: MediaQueryData(textScaler: TextScaler.linear(osScale)),
                child: WeatherPanel(
                  report: weather,
                  onRefresh: () {},
                  onToggleUnit: () {},
                ),
              ),
              theme: l10nTheme(themeSize: textSize),
              scaffold: true,
            ),
          );
          await tester.pumpAndSettle();
          final temperature = tester.widget<Text>(
            find.text('${weather.current!.temp}°').first,
          );
          initialTextSize ??= temperature.style!.fontSize!;
          if (textSize == 20) {
            expect(temperature.style!.fontSize, greaterThan(initialTextSize));
          }
          final icon = tester.getSize(find.byType(WeatherConditionIcon).first);
          initialIcon ??= icon;
          expect(icon, initialIcon);
          expect(tester.takeException(), isNull);
        }
      }
    }
    await tester.binding.setSurfaceSize(null);
  });

  /// Every string the panel actually rendered.
  List<String> renderedText(WidgetTester tester) => [
    for (final t in tester.widgetList<Text>(find.byType(Text)))
      t.data ?? t.textSpan?.toPlainText() ?? '',
  ];

  /// CLDR's `en` time pattern separates the clock from AM/PM with a NARROW
  /// NO-BREAK SPACE, not an ASCII one — so an English expectation written with a
  /// plain space fails on an invisible difference. Spelled out here once, and
  /// used by every English clock assertion below.
  const nnbsp = '\u202f';

  group('the zh panel', () {
    testWidgets('renders no English value the backend sent', (tester) async {
      await pumpPanel(tester, locale: 'zh');
      final shown = renderedText(tester).join('\n');

      // The four regressions, spelled out as the literal strings that shipped.
      for (final english in [
        'Partly cloudy', // hero condition, from conditionText
        'Unhealthy', // AQI band, from category
        'Today', // first daily heading
        'Tue', // and the weekday form of the others
        'Wed',
        'PM', // every 12-hour clock: hero, hourly strip, sunset
        'AM', // sunrise
      ]) {
        expect(
          shown.contains(english),
          isFalse,
          reason:
              '"$english" is the backend\'s English, rendered in a Chinese '
              'panel — it must be resolved from the id/instant instead.\n'
              'Rendered:\n$shown',
        );
      }
    });

    testWidgets('renders the Chinese value for each of them', (tester) async {
      final zh = await pumpPanel(tester, locale: 'zh');

      // Asserting the ABSENCE above would also pass if the panel rendered
      // nothing at all, so each value is pinned present and spelled out.
      expect(find.text(zh.weatherPartlyCloudy), findsWidgets);
      expect(zh.weatherPartlyCloudy, '多云');

      // 175 → the US EPA "Unhealthy" band, named in Chinese, beside the number
      // (which is a measurement and stays a number).
      expect(find.text('175 · ${zh.weatherAqiUnhealthy}'), findsOneWidget);
      expect(zh.weatherAqiUnhealthy, '中度污染');

      // The first two forecast rows are relative; the third is the weekday, from
      // the date, formatted by the locale.
      expect(find.text('今天'), findsOneWidget);
      expect(find.text('明天'), findsOneWidget);
      expect(find.text('周三'), findsOneWidget);

      // Chinese writes the time on a 24-hour clock: the hero's local time with
      // minutes, the hourly strip by the hour, and the sun times with minutes.
      expect(find.text('15:07'), findsOneWidget); // hero local time
      expect(find.text('15时'), findsOneWidget); // hourly strip
      expect(find.text('16时'), findsOneWidget);
      expect(find.text('06:11'), findsOneWidget); // sunrise
      expect(find.text('20:59'), findsOneWidget); // sunset
    });

    testWidgets('keeps the place name and the measurements as they are', (
      tester,
    ) async {
      await pumpPanel(tester, locale: 'zh');

      // The resolved place is what the geocoder returned — translating it would
      // name somewhere else.
      expect(
        find.text('Mountain View, Santa Clara, California, United States'),
        findsOneWidget,
      );
      // Temperatures, humidity and the AQI number are measurements.
      expect(find.text('21°'), findsWidgets);
      expect(find.text('55%'), findsOneWidget);
      // The source is a product name.
      expect(find.text('Open-Meteo'), findsOneWidget);
    });
  });

  group('the en panel', () {
    testWidgets('still reads as English, from the same ids', (tester) async {
      final en = await pumpPanel(tester, locale: 'en');
      final shown = renderedText(tester).join('\n');

      // The English panel is produced by the SAME resolvers — so this is the
      // half of the fix that proves the resolvers are keyed correctly rather
      // than that English happened to survive being printed verbatim.
      expect(find.text(en.weatherPartlyCloudy), findsWidgets);
      expect(en.weatherPartlyCloudy, 'Partly cloudy');
      expect(find.text('175 · ${en.weatherAqiUnhealthy}'), findsOneWidget);
      expect(en.weatherAqiUnhealthy, 'Unhealthy');
      expect(find.text('Today'), findsOneWidget);
      expect(find.text('Tomorrow'), findsOneWidget);
      expect(find.text('Wed'), findsOneWidget);
      expect(find.text('3:07${nnbsp}PM'), findsOneWidget); // hero local time
      expect(find.text('3${nnbsp}PM'), findsOneWidget); // hourly strip
      expect(find.text('6:11${nnbsp}AM'), findsOneWidget);
      expect(find.text('8:59${nnbsp}PM'), findsOneWidget);
      // Not a Han character anywhere in an English panel.
      expect(
        RegExp(r'[\u4e00-\u9fff]').hasMatch(shown),
        isFalse,
        reason: 'Rendered:\n$shown',
      );
    });
  });

  group('the model keeps the raw values behaviour depends on', () {
    test('the English the backend sent is still on the report', () {
      // The panel not showing these is the fix; the model not LOSING them is the
      // constraint — the cache stores this payload and the logs quote it.
      final r = report();
      expect(r.current!.conditionText, 'Partly cloudy');
      expect(r.airQuality!.category, 'Unhealthy');
      expect(r.daily.first.date, 'Today');
      expect(r.hourly.first.time, '3 PM');
      expect(r.localTime, '3:07 PM');
      expect(r.sun!.sunset, '8:59 PM');
    });
  });

  group('a report with no instants falls back to the label it was given', () {
    // A model-authored report (search-snippet shape) carries formatted strings
    // and no timestamps. Showing the backend's own label then beats showing
    // nothing — and it is why the fields stayed on the model.
    testWidgets('the zh panel shows the raw label rather than a blank', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(500, 2400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        l10nHost(
          WeatherPanel(
            report: const WeatherReport(
              city: 'Tokyo',
              localTime: '2:26 PM',
              current: CurrentWeather(
                temp: 34,
                condition: WeatherCondition.rain,
              ),
              hourly: [HourlyEntry(time: '3 PM', temp: 33)],
              daily: [DailyEntry(date: 'Mon', high: 35, low: 28)],
            ),
            onRefresh: () {},
            onToggleUnit: () {},
          ),
          locale: const Locale('zh'),
          theme: l10nTheme(),
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('2:26 PM'), findsOneWidget);
      expect(find.text('3 PM'), findsOneWidget);
      expect(find.text('Mon'), findsOneWidget);
      // The condition still resolves, because it is an id rather than a label.
      final zh = await AppLocalizations.delegate.load(const Locale('zh'));
      expect(find.text(zh.weatherRain), findsWidgets);
    });
  });

  group('the resolvers themselves', () {
    // Exhaustive, so a new band or a new condition cannot ship unnamed. The
    // rendered-tree tests above cover one value each; these cover all of them.
    testWidgets('every AQI band on both scales is named in both locales', (
      tester,
    ) async {
      // A pumped host initializes the intl date symbols the day/hour resolvers
      // need, and hands back both catalogs.
      final zh = await pumpPanel(tester, locale: 'zh');
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      bool isChinese(String t) => RegExp(r'[\u4e00-\u9fff]').hasMatch(t);

      for (final band in UsAqiBand.values) {
        final label = usAqiBandLabel(zh, band);
        expect(isChinese(label), isTrue, reason: '$band → "$label"');
        expect(label, isNot(band.name), reason: '$band');
      }
      for (final band in EuAqiBand.values) {
        final label = euAqiBandLabel(zh, band);
        expect(isChinese(label), isTrue, reason: '$band → "$label"');
        expect(label, isNot(band.name), reason: '$band');
      }
      // The two scales genuinely differ where they must: 90 is "Moderate" on the
      // US scale and the European scale's worst-but-one band. A resolver that
      // ignored the scale would pass every check above.
      expect(usAqiBandLabel(en, UsAqiBand.of(90)), en.weatherAqiModerate);
      expect(euAqiBandLabel(en, EuAqiBand.of(90)), en.weatherAqiVeryPoor);
      expect(
        aqiBandLabel(en, const AirQuality(aqi: 90, scale: AqiScale.us)),
        'Moderate',
      );
      expect(
        aqiBandLabel(en, const AirQuality(aqi: 90, scale: AqiScale.european)),
        'Very poor',
      );
      // Each band is its OWN word within a scale.
      final us = [for (final b in UsAqiBand.values) usAqiBandLabel(zh, b)];
      expect(us.toSet().length, us.length, reason: '$us');
      final eu = [for (final b in EuAqiBand.values) euAqiBandLabel(zh, b)];
      expect(eu.toSet().length, eu.length, reason: '$eu');
      // The breakpoints are the published ones.
      expect(UsAqiBand.of(50), UsAqiBand.good);
      expect(UsAqiBand.of(51), UsAqiBand.moderate);
      expect(UsAqiBand.of(175), UsAqiBand.unhealthy);
      expect(UsAqiBand.of(301), UsAqiBand.hazardous);
      expect(EuAqiBand.of(20), EuAqiBand.good);
      expect(EuAqiBand.of(21), EuAqiBand.fair);
      expect(EuAqiBand.of(101), EuAqiBand.extremelyPoor);
      // A scale-less AirQuality is treated as US EPA — what both backends
      // default to — rather than rendering nothing.
      expect(aqiBandLabel(en, const AirQuality(aqi: 175)), 'Unhealthy');
      // And no number means no band, not a band for zero.
      expect(aqiBandLabel(en, const AirQuality(category: 'Unhealthy')), isNull);
    });

    testWidgets('every condition is named in both locales', (tester) async {
      final zh = await pumpPanel(tester, locale: 'zh');
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      bool isChinese(String t) => RegExp(r'[\u4e00-\u9fff]').hasMatch(t);

      for (final c in WeatherCondition.values) {
        final label = weatherConditionLabel(zh, c);
        expect(isChinese(label), isTrue, reason: '$c → "$label"');
        expect(label, isNot(c.name), reason: '$c');
      }
      expect(
        weatherConditionLabel(en, WeatherCondition.partlyCloudyDay),
        'Partly cloudy',
      );
    });

    testWidgets('the day heading is relative for two days, then the weekday', (
      tester,
    ) async {
      final zh = await pumpPanel(tester, locale: 'zh');
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      final today = DateTime(2026, 8, 3, 22, 30); // late in the day

      // The time of day within `today` must not shift the boundary: comparing
      // instants rather than dates would make a 22:30 "now" call tomorrow's
      // 00:00 forecast "Today".
      expect(dayLabel(en, DateTime(2026, 8, 3), 'x', today: today), 'Today');
      expect(dayLabel(en, DateTime(2026, 8, 4), 'x', today: today), 'Tomorrow');
      expect(dayLabel(en, DateTime(2026, 8, 5), 'x', today: today), 'Wed');
      expect(dayLabel(zh, DateTime(2026, 8, 3), 'x', today: today), '今天');
      expect(dayLabel(zh, DateTime(2026, 8, 4), 'x', today: today), '明天');
      expect(dayLabel(zh, DateTime(2026, 8, 5), 'x', today: today), '周三');
      // No date → the label the backend gave, untouched.
      expect(dayLabel(zh, null, 'Mon', today: today), 'Mon');
    });

    // This run's own spring-forward: the first day of 2026 that is 23 hours
    // long in its zone, or none in a zone without daylight saving time (UTC,
    // where CI runs, or Asia/Shanghai), where the case is skipped, saying so.
    final springForward = () {
      for (var d = DateTime(2026); d.year == 2026;) {
        final next = DateTime(d.year, d.month, d.day + 1);
        if (next.difference(d) < const Duration(hours: 24)) return d;
        d = next;
      }
      return null;
    }();
    test(
      'the day heading is DST-safe across a spring-forward transition',
      () async {
        final en = await AppLocalizations.delegate.load(const Locale('en'));
        // The day the clocks go forward is 23 hours long: counted in local
        // time, tomorrow's midnight is less than a day away. dayLabel counts
        // calendar days, so it is still Tomorrow.
        final day = springForward!;
        final today = DateTime(day.year, day.month, day.day, 1);
        final tomorrow = DateTime(day.year, day.month, day.day + 1);
        expect(tomorrow.difference(today).inDays, 0, reason: 'a short day');
        expect(dayLabel(en, today, 'x', today: today), 'Today');
        expect(dayLabel(en, tomorrow, 'x', today: today), 'Tomorrow');
      },
      skip: springForward == null
          ? '${DateTime(2026).timeZoneName} keeps no daylight saving time, '
                'so no day is 23 hours long; run it under '
                'TZ=America/New_York or Europe/Berlin'
          : false,
    );

    testWidgets('the clock is 12-hour in English and 24-hour in Chinese', (
      tester,
    ) async {
      final zh = await pumpPanel(tester, locale: 'zh');
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      final afternoon = DateTime(2026, 8, 3, 15, 7);
      final midnight = DateTime(2026, 8, 3, 0, 7);

      expect(hourLabel(en, afternoon, 'x'), '3${nnbsp}PM');
      expect(hourLabel(zh, afternoon, 'x'), '15时');
      expect(clockLabel(en, afternoon, 'x'), '3:07${nnbsp}PM');
      expect(clockLabel(zh, afternoon, 'x'), '15:07');
      // Midnight is the hour the hand-rolled formatter got wrong most often.
      expect(hourLabel(en, midnight, 'x'), '12${nnbsp}AM');
      expect(clockLabel(en, midnight, 'x'), '12:07${nnbsp}AM');
      expect(clockLabel(zh, midnight, 'x'), '00:07');
      // No instant → the backend's own label.
      expect(hourLabel(zh, null, '3 PM'), '3 PM');
      expect(clockLabel(zh, null, '2:26 PM'), '2:26 PM');
    });
  });
}
