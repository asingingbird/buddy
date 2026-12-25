import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/weather/weather_controller.dart';
import 'package:buddy/features/weather/weather_location.dart';
import 'package:buddy/features/weather/weather_panel.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/l10n_host.dart';

class _ForecastAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final recorded = File(
      'test/fixtures/openmeteo_forecast_mtv.json',
    ).readAsStringSync();
    // The recording is Open-Meteo's °F answer; the °C request gets it without
    // its unit labels: its figures don't matter here, its pressure is hPa.
    final body = options.uri.host.startsWith('air-quality')
        ? '{}'
        : options.uri.queryParameters['temperature_unit'] == 'fahrenheit'
        ? recorded
        : jsonEncode(
            (jsonDecode(recorded) as Map<String, dynamic>)
              ..removeWhere((key, _) => key.endsWith('_units')),
          );
    return ResponseBody.fromBytes(
      utf8.encode(body),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  test('current UV and daily maximum remain distinct in both units', () async {
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (options.uri.host.startsWith('air-quality')) {
              handler.resolve(
                Response(requestOptions: options, data: <String, dynamic>{}),
              );
              return;
            }
            expect(options.queryParameters['current'], contains('uv_index'));
            handler.resolve(
              Response(
                requestOptions: options,
                data: {
                  'current': {'temperature_2m': 20, 'uv_index': 0.0},
                  'daily': {
                    'uv_index_max': [8.5],
                  },
                },
              ),
            );
          },
        ),
      );
    final reports = (await OpenMeteoClient(
      dio,
    ).fetchReports(const GeoCity(name: 'London', lat: 51.5, lon: -0.1)))!;
    for (final unit in WeatherUnit.values) {
      expect(reports[unit]!.current!.uvIndex, 0);
      expect(reports[unit]!.current!.maxUvToday, 8.5);
    }
  });
  const place = GeoCity(lat: 37.4, lon: -122.1, name: 'Mountain View');
  test('sea-level pressure, always hPa, reads in each unit through a cached '
      'pair', () async {
    // Given real Open-Meteo payloads whose pressure is always hPa.
    final client = OpenMeteoClient(
      Dio()..httpClientAdapter = _ForecastAdapter(),
    );
    final reports = (await client.fetchReports(place))!;
    final cache = WeatherReportCache(() => DateTime(2026));
    cache.put('place', reports);
    final hit = cache.get('place')!;
    // Then each unit shows it in its own convention, cached or not.
    for (final unit in WeatherUnit.values) {
      final want = unit == WeatherUnit.metric ? 1010.3 : 1010.3 * 0.02953;
      expect(reports[unit]!.current!.pressure, closeTo(want, 1e-6));
      expect(hit[unit]!.current!.pressure, closeTo(want, 1e-6));
    }
  });

  testWidgets('imperial pressure renders hundredths of an inch', (
    tester,
  ) async {
    // Given an imperial report.
    const report = WeatherReport(
      city: 'X',
      unit: WeatherUnit.imperial,
      current: CurrentWeather(temp: 70, pressure: 29.834159),
    );
    // When the weather panel renders it.
    await tester.pumpWidget(
      l10nHost(
        WeatherPanel(report: report, onRefresh: () {}, onToggleUnit: () {}),
      ),
    );
    // Then the pressure is not rounded to a whole inch.
    expect(find.text('29.83 inHg'), findsOneWidget);
  });

  for (final raw in <String?>[null, '[]', '[null]', 'broken']) {
    test('quick picks restore saved value $raw', () async {
      // Given persisted settings or a fresh install.
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      if (raw != null) {
        await container
            .read(settingsRepoProvider)
            .setString('weather.savedCities', raw);
      }
      // When the list is restored.
      container.read(savedCitiesProvider);
      await pumpEventQueue();
      // Then an explicitly saved empty list stays empty; invalid data uses defaults.
      expect(
        container.read(savedCitiesProvider),
        raw == '[]' ? isEmpty : defaultCities,
      );
    });
  }
}
