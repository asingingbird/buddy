import 'package:buddy/features/weather/weather_panel.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/semantics_stops.dart';

/// TOOLS-34 line 6: TalkBack read the whole Weather report as one node, about a
/// hundred parts from the city to the sources, and no card or forecast day
/// could be read alone. Each card, hour and day must be a stop of its own.
void main() {
  final localNow = DateTime(2026, 8, 3, 15, 7);

  WeatherReport report() => WeatherReport(
    city: 'Mountain View',
    resolvedName: 'Mountain View, California',
    localTime: '3:07 PM',
    localTimeAt: localNow,
    current: const CurrentWeather(
      temp: 21,
      feelsLike: 20,
      condition: WeatherCondition.partlyCloudyDay,
      humidity: 55,
      windSpeed: 12,
      windDir: 'NW',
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
        date: 'Wed',
        at: DateTime(2026, 8, 5),
        high: 25,
        low: 16,
        condition: WeatherCondition.rain,
        precipProb: 60,
      ),
    ],
    airQuality: const AirQuality(aqi: 40, scale: AqiScale.us),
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

  Future<List<String>> pumpStops(
    WidgetTester tester, {
    Locale locale = const Locale('en'),
  }) async {
    // Tall enough that every section is built (the panel is a ListView).
    await tester.binding.setSurfaceSize(const Size(500, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      l10nHost(
        WeatherPanel(report: report(), onRefresh: () {}, onToggleUnit: () {}),
        locale: locale,
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    // Clocks are formatted with a narrow no-break space before "PM".
    return semanticsStops(
      tester,
    ).map((n) => spokenName(n).replaceAll('\u202f', ' ')).toList();
  }

  String only(List<String> stops, bool Function(String) test, String what) {
    final hits = stops.where(test).toList();
    expect(hits, hasLength(1), reason: '$what: one stop, in $stops');
    return hits.single;
  }

  testWidgets('each card, hour and day of the report is its own stop', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final stops = await pumpStops(tester);

    // The hero reads the place, time, temperature, condition, feels-like and
    // today's named high and low, and nothing from the cards below it.
    final hero = only(
      stops,
      (s) => s.contains('Mountain View'),
      'the hero card',
    );
    for (final part in [
      '3:07 PM',
      '21°',
      'Partly cloudy',
      'Feels like 20°',
      'High 24°',
      'Low 15°',
    ]) {
      expect(hero, contains(part));
    }
    expect(hero, isNot(contains('Humidity')));
    expect(hero, isNot(contains('·')));

    // Detail cards: their name, then their value.
    only(stops, (s) => s == 'Humidity\n55%', 'Humidity');
    only(stops, (s) => s == 'Wind\n12 km/h NW', 'Wind');
    only(stops, (s) => s.startsWith('Air quality\n40'), 'Air quality');

    // Section headings are stops of their own.
    only(stops, (s) => s == 'Hourly forecast', 'the Hourly heading');
    only(stops, (s) => s == 'Daily forecast', 'the Daily heading');

    // An hour: its time, condition, chance of rain (said in full, TOOLS-38
    // line 12) and temperature.
    only(
      stops,
      (s) => s == '3 PM\nPartly cloudy\nChance of precipitation\n10%\n21°',
      'the 3 PM hour',
    );
    only(stops, (s) => s == '4 PM\nCloudy / overcast\n22°', 'the 4 PM hour');

    // A day: its name, condition, chance of rain and named low and high.
    only(
      stops,
      (s) => s.startsWith('Today\n') && s.endsWith('\nLow 15°\nHigh 24°'),
      'today',
    );
    only(
      stops,
      (s) => s.endsWith(
        '\nRain / showers\nChance of precipitation\n60%\nLow 16°\nHigh 25°',
      ),
      'Wednesday',
    );

    // Nothing reads a second card along with the first.
    expect(
      stops.where((s) => s.contains('Humidity') && s.contains('Daily')),
      isEmpty,
    );
    semantics.dispose();
  });

  testWidgets('the Air quality card is a button that opens its settings', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpStops(tester);
    final node = semanticsStops(
      tester,
    ).firstWhere((n) => spokenName(n).startsWith('Air quality\n'));
    final data = node.getSemanticsData();
    expect(data.flagsCollection.isButton, isTrue);
    expect(data.hasAction(SemanticsAction.tap), isTrue);
    semantics.dispose();
  });

  testWidgets('a day names its high and low in Chinese', (tester) async {
    final semantics = tester.ensureSemantics();
    final stops = await pumpStops(tester, locale: const Locale('zh'));
    only(
      stops,
      (s) => s.endsWith('\n降水概率\n60%\n最低 16°\n最高 25°'),
      'Wednesday in Chinese',
    );
    semantics.dispose();
  });
}
