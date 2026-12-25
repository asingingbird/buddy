import 'package:buddy/features/weather/weather_aqi.dart';
import 'package:buddy/ui/content_palette.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

double _contrast(Color foreground, Color background) {
  final ink = Color.alphaBlend(foreground, background).computeLuminance();
  final surface = background.computeLuminance();
  return ink > surface
      ? (ink + .05) / (surface + .05)
      : (surface + .05) / (ink + .05);
}

void main() {
  const scenes = {
    'clear day': WeatherScenePalette.clearDay,
    'clear night': WeatherScenePalette.clearNight,
    'partly cloudy day': WeatherScenePalette.partlyCloudyDay,
    'partly cloudy night': WeatherScenePalette.partlyCloudyNight,
    'cloudy': WeatherScenePalette.cloudy,
    'fog': WeatherScenePalette.fog,
    'wind': WeatherScenePalette.wind,
    'drizzle': WeatherScenePalette.drizzle,
    'rain': WeatherScenePalette.rain,
    'thunderstorm': WeatherScenePalette.thunderstorm,
    'snow': WeatherScenePalette.snow,
    'sleet': WeatherScenePalette.sleet,
    'hail': WeatherScenePalette.hail,
    'unknown': WeatherScenePalette.unknown,
  };

  for (final scene in scenes.entries) {
    test(
      '${scene.key} hero ink meets normal-text contrast at every endpoint',
      () {
        final palette = scene.value;
        expect(palette.foreground.a, 1.0, reason: 'Hero ink must stay opaque');
        expect(palette.gradient, hasLength(2));
        for (final endpoint in palette.gradient.indexed) {
          expect(
            endpoint.$2.a,
            1.0,
            reason: 'Scene endpoints must stay opaque',
          );
          expect(
            _contrast(palette.foreground, endpoint.$2),
            greaterThanOrEqualTo(4.5),
            reason: '${scene.key}, endpoint ${endpoint.$1}',
          );
        }
      },
    );
  }

  for (final brightness in Brightness.values) {
    final theme = brightness == Brightness.dark
        ? AppTheme.dark()
        : AppTheme.light();
    final surfaces = {
      'theme surface': theme.colorScheme.surface,
      'raised surface': AppColors.surface(brightness),
      'weather detail surface': AppColors.surfaceSecondary(brightness),
    };

    test('every syntax token meets normal-text contrast in $brightness', () {
      final dark = brightness == Brightness.dark;
      final palette = CodeHighlightPalette.theme(dark: dark);
      final canvas = CodeHighlightPalette.surface(dark: dark);
      expect(palette['root']!.backgroundColor, canvas);
      for (final token in palette.entries) {
        final ink = token.value.color ?? CodeHighlightPalette.ink(dark: dark);
        expect(ink.a, 1.0, reason: '$brightness, ${token.key} ink');
        expect(
          _contrast(ink, canvas),
          greaterThanOrEqualTo(4.5),
          reason: '$brightness, ${token.key}, code canvas',
        );
        // Addition/deletion tokens may own a background as well as inheriting
        // the code canvas. Their resolved foreground must work on both.
        final tokenBackground = token.value.backgroundColor;
        if (tokenBackground != null) {
          expect(
            _contrast(ink, tokenBackground),
            greaterThanOrEqualTo(4.5),
            reason: '$brightness, ${token.key}, token background',
          );
        }
      }
    });

    test('AQI band text meets normal-text contrast in $brightness', () {
      // Both ends of every band on both scales, so changing a boundary
      // cannot leave a colour used by real readings untested: each scale's
      // six bands take the six inks in order (owner, 2026-11-30, TOOLS-54.5
      // A).
      const readings = {
        AqiScale.us: [0, 50, 51, 100, 101, 150, 151, 200, 201, 300, 301, 500],
        AqiScale.european: [0, 20, 21, 40, 41, 60, 61, 80, 81, 100, 101, 150],
      };
      for (final MapEntry(key: scale, value: values) in readings.entries) {
        for (final reading in values) {
          final ink = AqiReadingPalette.bandInk(
            aqiBandStep(reading, scale),
            brightness,
          );
          for (final surface in surfaces.entries) {
            expect(
              _contrast(ink, surface.value),
              greaterThanOrEqualTo(4.5),
              reason: '$brightness, $scale AQI $reading, ${surface.key}',
            );
          }
        }
      }
    });

    test('rising rate plot stays distinguishable in $brightness', () {
      // The rate tint draws the line and dots, never a text label. Graphic
      // contrast is 3:1; rate/date text retains the theme's own foreground.
      final ink = RateTrendPalette.rising(brightness);
      for (final surface in surfaces.entries) {
        expect(
          _contrast(ink, surface.value),
          greaterThanOrEqualTo(3),
          reason: '$brightness, rising rate, ${surface.key}',
        );
      }
    });
  }
}
