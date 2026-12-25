import 'package:buddy/features/weather/weather_panel.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/content_palette.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/whole_words_text.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// Weather's Air quality reading takes the colour of the band named beside
/// it, on the reading's own scale: the six European bands take the six inks
/// in order, as the six US ones do (owner, 2026-11-30, TOOLS-54.5 A). It was
/// coloured by the US breakpoints whatever its scale, so a European 90, "Very
/// poor", was drawn in US Moderate's yellow and a European 45, "Moderate", in
/// Good's green.
void main() {
  WeatherReport report(AirQuality aq) => WeatherReport(
    city: 'Berlin',
    current: const CurrentWeather(
      temp: 12,
      condition: WeatherCondition.clearDay,
    ),
    airQuality: aq,
  );

  Future<Color?> readingInk(
    WidgetTester tester,
    AirQuality aq,
    String shown, {
    Locale locale = const Locale('en'),
    Brightness brightness = Brightness.light,
  }) async {
    await tester.binding.setSurfaceSize(const Size(500, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      l10nHost(
        WeatherPanel(report: report(aq), onRefresh: () {}, onToggleUnit: () {}),
        locale: locale,
        theme: brightness == Brightness.dark
            ? AppTheme.dark(themeSize: 12)
            : l10nTheme(),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    final value = find.byWidgetPredicate(
      (w) => w is WholeWordsText && w.data == shown,
    );
    expect(value, findsOneWidget, reason: shown);
    return tester.widget<WholeWordsText>(value).style?.color;
  }

  for (final brightness in Brightness.values) {
    group('$brightness', () {
      Color ink(int band) => AqiReadingPalette.bandInk(band, brightness);

      testWidgets('a European 90, Very poor, takes the fifth band\'s ink', (
        tester,
      ) async {
        expect(
          await readingInk(
            tester,
            const AirQuality(aqi: 90, scale: AqiScale.european),
            '90 · Very poor',
            brightness: brightness,
          ),
          ink(4),
        );
        expect(ink(4), isNot(ink(1)), reason: 'not US Moderate\'s');
      });

      testWidgets('a European 45, Moderate, takes the third band\'s ink', (
        tester,
      ) async {
        expect(
          await readingInk(
            tester,
            const AirQuality(aqi: 45, scale: AqiScale.european),
            '45 · Moderate',
            brightness: brightness,
          ),
          ink(2),
        );
      });

      testWidgets('a US 90, Moderate, keeps the second band\'s ink', (
        tester,
      ) async {
        expect(
          await readingInk(
            tester,
            const AirQuality(aqi: 90, scale: AqiScale.us),
            '90 · Moderate',
            brightness: brightness,
          ),
          ink(1),
        );
        // No scale reads as US, as its words do.
        expect(
          await readingInk(
            tester,
            const AirQuality(aqi: 175),
            '175 · Unhealthy',
            brightness: brightness,
          ),
          ink(3),
        );
      });
    });
  }

  testWidgets('in Chinese the colour follows the band named too', (
    tester,
  ) async {
    final zh = await AppLocalizations.delegate.load(const Locale('zh'));
    Color ink(int band) => AqiReadingPalette.bandInk(band, Brightness.light);
    expect(
      await readingInk(
        tester,
        const AirQuality(aqi: 90, scale: AqiScale.european),
        '90 · ${zh.weatherAqiVeryPoor}',
        locale: const Locale('zh'),
      ),
      ink(4),
    );
    // 良 is both scales' Moderate: orange on the European scale's third
    // band, yellow on the US scale's second.
    expect(
      await readingInk(
        tester,
        const AirQuality(aqi: 45, scale: AqiScale.european),
        '45 · ${zh.weatherAqiModerate}',
        locale: const Locale('zh'),
      ),
      ink(2),
    );
    expect(
      await readingInk(
        tester,
        const AirQuality(aqi: 90, scale: AqiScale.us),
        '90 · ${zh.weatherAqiModerate}',
        locale: const Locale('zh'),
      ),
      ink(1),
    );
  });

  test('each band of either scale, ends included, takes its own ink', () {
    for (final brightness in Brightness.values) {
      Color ink(int band) => AqiReadingPalette.bandInk(band, brightness);
      const european = {
        0: 0, 20: 0, 21: 1, 40: 1, 41: 2, 60: 2, //
        61: 3, 80: 3, 81: 4, 100: 4, 101: 5, 150: 5,
      };
      const us = {
        0: 0, 50: 0, 51: 1, 100: 1, 101: 2, 150: 2, //
        151: 3, 200: 3, 201: 4, 300: 4, 301: 5, 500: 5,
      };
      for (final (scale, bands) in [
        (AqiScale.european, european),
        (AqiScale.us, us),
      ]) {
        for (final MapEntry(key: aqi, value: band) in bands.entries) {
          expect(
            AqiReadingPalette.bandInk(aqiBandStep(aqi, scale), brightness),
            ink(band),
            reason: '$brightness $scale $aqi',
          );
        }
      }
    }
  });
}
