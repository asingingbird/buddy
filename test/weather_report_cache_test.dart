import 'dart:async';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/weather/weather_controller.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/features/weather/weather_settings.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/weather_reports.dart';

/// Counts forecast requests instead of going to the network.
class _CountingClient extends OpenMeteoClient {
  _CountingClient() : super(Dio());
  int calls = 0;

  /// When set, each request waits for it before answering.
  Completer<void>? hold;

  @override
  Future<WeatherReports?> fetchReports(
    GeoCity place, {
    LlmCancelToken? cancel,
  }) async {
    calls++;
    await hold?.future;
    return bothUnits(
      (unit) => WeatherReport(
        city: place.name,
        unit: unit,
        current: CurrentWeather(
          temp: calls,
          condition: WeatherCondition.clearDay,
        ),
        sources: const [
          WeatherSource(title: 'Open-Meteo', url: 'https://open-meteo.com'),
        ],
      ),
    );
  }
}

/// Reports are reused until they expire, only for the 5 most recent places,
/// and Refresh always asks again.
void main() {
  GeoCity place(String name) =>
      GeoCity(lat: 1, lon: 1, name: name, countryCode: 'XX');

  group('WeatherReportCache', () {
    test('a fresh report is reused; an expired one is not', () {
      var now = DateTime(2026, 1, 1, 12);
      final cache = WeatherReportCache(() => now);
      final key = WeatherReportCache.keyOf(place('A'), waqi: false);
      cache.put(key, bothUnits((unit) => WeatherReport(city: 'A', unit: unit)));

      now = now.add(const Duration(minutes: 14));
      expect(cache.get(key), isNotNull);

      now = now.add(const Duration(minutes: 1));
      expect(cache.get(key), isNull);
    });

    test('keeps only the 5 most recently used places', () {
      final cache = WeatherReportCache(() => DateTime(2026));
      String k(String n) => WeatherReportCache.keyOf(place(n), waqi: false);
      for (final n in ['A', 'B', 'C', 'D', 'E']) {
        cache.put(
          k(n),
          bothUnits((unit) => WeatherReport(city: n, unit: unit)),
        );
      }
      cache.get(k('A')); // A is used again, so B is now the oldest
      cache.put(
        k('F'),
        bothUnits((unit) => WeatherReport(city: 'F', unit: unit)),
      );

      expect(cache.length, 5);
      expect(cache.get(k('B')), isNull);
      expect(cache.get(k('A')), isNotNull);
    });

    test('station and modeled air quality are cached apart', () {
      expect(
        WeatherReportCache.keyOf(place('A'), waqi: true),
        isNot(WeatherReportCache.keyOf(place('A'), waqi: false)),
      );
    });
  });

  group('WeatherController with the cache', () {
    late DateTime now;
    late _CountingClient client;

    ProviderContainer harness() {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      now = DateTime(2026, 1, 1, 12);
      client = _CountingClient();
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          openMeteoClientProvider.overrideWithValue(client),
          weatherClockProvider.overrideWithValue(() => now),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    test('going back to a place within 15 minutes makes no request', () async {
      final c = harness();
      final ctl = c.read(weatherControllerProvider.notifier);

      await ctl.fetchAt(place('A'));
      await ctl.fetchAt(place('B'));
      await ctl.fetchAt(place('A'));
      expect(client.calls, 2);
      expect(c.read(weatherControllerProvider).phase, WeatherPhase.done);
    });

    test('an expired report is fetched again', () async {
      final c = harness();
      final ctl = c.read(weatherControllerProvider.notifier);

      await ctl.fetchAt(place('A'));
      now = now.add(const Duration(minutes: 16));
      await ctl.fetchAt(place('A'));
      expect(client.calls, 2);
    });

    test('Refresh asks again even when the report is fresh', () async {
      final c = harness();
      final ctl = c.read(weatherControllerProvider.notifier);

      await ctl.fetchAt(place('A'));
      await ctl.refresh();
      expect(client.calls, 2);
      expect(c.read(weatherControllerProvider).report?.current?.temp, 2);

      // The refreshed report replaces the cached one.
      await ctl.fetchAt(place('A'));
      expect(client.calls, 2);
      expect(c.read(weatherControllerProvider).report?.current?.temp, 2);
    });

    test(
      'a unit toggled during Refresh holds for the refreshed report',
      () async {
        final c = harness();
        final ctl = c.read(weatherControllerProvider.notifier);
        await c.read(weatherUnitProvider.notifier).set(WeatherUnit.metric);
        await ctl.fetchAt(place('A'));

        client.hold = Completer<void>();
        final refreshing = ctl.refresh();
        await pumpEventQueue();
        expect(client.calls, 2, reason: 'the refresh request is in flight');
        await ctl.toggleUnit();
        client.hold!.complete();
        await refreshing;

        // The refreshed pair arrives after the tap, and its °F report shows.
        expect(c.read(weatherUnitProvider), WeatherUnit.imperial);
        final report = c.read(weatherControllerProvider).report!;
        expect(report.unit, WeatherUnit.imperial);
        expect(report.current?.temp, 2);
      },
    );
  });
}
