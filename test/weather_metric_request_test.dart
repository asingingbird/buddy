// Every Weather fetch asks Open-Meteo for the forecast twice, metric (its
// defaults, °C and km/h) and imperial (°F, mph): the same pair for every
// user, so the unit, which follows the device's region until the user picks
// °C or °F, never leaves the device; each unit shows Open-Meteo's own
// figures, never a conversion (owner, 2026-11-26, PA-api-2, Weather °F B).
// When one unit's request fails, the other shows, and the page says so.
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/weather/weather_controller.dart';
import 'package:buddy/features/weather/weather_panel.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/features/weather/weather_screen.dart';
import 'package:buddy/features/weather/weather_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:buddy/services/weather/weather_waqi.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

const _place = GeoCity(name: 'Springfield', lat: 39.8, lon: -89.65);

/// The same weather as Open-Meteo answers it in each unit set, and what the
/// report shows of each: Open-Meteo's own figure rounded as before, halves
/// away from zero. The °F answers are not the °C ones converted (18.4 °C
/// would be 65 °F): each unit shows its own answer.
const _metricTemps = [
  (sent: 18.4, shown: 18),
  (sent: 18.5, shown: 19),
  (sent: 2.5, shown: 3),
  (sent: -0.5, shown: -1),
  (sent: -2.5, shown: -3),
  (sent: -22.5, shown: -23),
  (sent: 0.0, shown: 0),
  (sent: -40.0, shown: -40),
];
const _imperialTemps = [
  (sent: 64.4, shown: 64),
  (sent: 65.5, shown: 66),
  (sent: 36.5, shown: 37),
  (sent: -0.5, shown: -1),
  (sent: 27.5, shown: 28),
  (sent: -8.5, shown: -9),
  (sent: 32.0, shown: 32),
  (sent: -40.0, shown: -40),
];

/// Wind speeds as sent, and the Wind tile's reading of each: one decimal
/// under 10, whole above.
const _metricSpeeds = [
  (sent: 14.2, shown: '14 km/h'),
  (sent: 9.9, shown: '9.9 km/h'),
  (sent: 10.0, shown: '10 km/h'),
  (sent: 38.4, shown: '38 km/h'),
  (sent: 7.46, shown: '7.5 km/h'),
];
const _imperialSpeeds = [
  (sent: 8.8, shown: '8.8 mph'),
  (sent: 9.9, shown: '9.9 mph'),
  (sent: 10.0, shown: '10 mph'),
  (sent: 23.9, shown: '24 mph'),
  (sent: 4.6, shown: '4.6 mph'),
];

/// An Open-Meteo forecast answer in [unit] (its unit labels as Open-Meteo
/// sends them, unless [labels] says otherwise): current temperature,
/// feels-like and dew point [temp]; hourly and daily highs and lows [temps];
/// wind [wind] and daily gusts [gusts].
Map<String, dynamic> _answer(
  WeatherUnit unit, {
  double? temp,
  List<double>? temps,
  double? wind,
  List<double>? gusts,
  WeatherUnit? labels,
}) {
  final imperial = unit == WeatherUnit.imperial;
  final days = temps ?? [imperial ? 68.4 : 20.2];
  final labelled = (labels ?? unit) == WeatherUnit.imperial;
  return {
    'utc_offset_seconds': 0,
    'current_units': {
      'temperature_2m': labelled ? '°F' : '°C',
      'wind_speed_10m': labelled ? 'mp/h' : 'km/h',
      'visibility': 'm',
    },
    'current': {
      'time': '2026-11-26T12:00',
      'temperature_2m': temp ?? (imperial ? 64.4 : 18.4),
      'apparent_temperature': temp ?? (imperial ? 63.7 : 17.6),
      'dew_point_2m': temp ?? (imperial ? 40.5 : 4.7),
      'relative_humidity_2m': 60,
      'is_day': 1,
      'weather_code': 1,
      'wind_speed_10m': wind ?? (imperial ? 8.8 : 14.2),
      'wind_direction_10m': 225,
      'pressure_msl': 1012.4,
      'visibility': 16000,
      'cloud_cover': 40,
    },
    'hourly': {
      'time': [
        for (var i = 0; i < days.length; i++)
          '2099-01-01T${i.toString().padLeft(2, '0')}:00',
      ],
      'temperature_2m': days,
    },
    'daily': {
      'time': [
        for (var i = 0; i < days.length; i++)
          '2099-01-${(i + 1).toString().padLeft(2, '0')}',
      ],
      'weather_code': [for (final _ in days) 1],
      'temperature_2m_max': days,
      'temperature_2m_min': temps ?? [imperial ? 27.5 : -2.5],
      'wind_gusts_10m_max': [
        for (var i = 0; i < days.length; i++)
          gusts != null && i < gusts.length
              ? gusts[i]
              : (imperial ? 23.9 : 38.4),
      ],
    },
  };
}

/// What the fake service does with one unit's request.
enum _Mode { answer, fail, wrongUnits, nothing }

/// A Dio standing in for Open-Meteo: each unit's forecast request is
/// answered by [answers] (or the default answer), or fails, as [modes] say;
/// every request is recorded in [log].
class _Service {
  final log = <Uri>[];
  final modes = <WeatherUnit, _Mode>{};
  final answers = <WeatherUnit, Map<String, dynamic>>{};

  List<Uri> get forecasts => [
    for (final u in log)
      if (u.host == 'api.open-meteo.com') u,
  ];
  List<Uri> get airQuality => [
    for (final u in log)
      if (u.host.startsWith('air-quality')) u,
  ];

  Dio dio() => Dio()
    ..interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          log.add(options.uri);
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
          switch (modes[unit] ?? _Mode.answer) {
            case _Mode.fail:
              handler.reject(
                DioException(
                  requestOptions: options,
                  type: DioExceptionType.badResponse,
                  response: Response(requestOptions: options, statusCode: 503),
                ),
              );
            case _Mode.nothing:
              handler.resolve(Response(requestOptions: options));
            case _Mode.wrongUnits:
              handler.resolve(
                Response(
                  requestOptions: options,
                  data: _answer(
                    unit,
                    labels: unit == WeatherUnit.imperial
                        ? WeatherUnit.metric
                        : WeatherUnit.imperial,
                  ),
                ),
              );
            case _Mode.answer:
              handler.resolve(
                Response(
                  requestOptions: options,
                  data: answers[unit] ?? _answer(unit),
                ),
              );
          }
        },
      ),
    );
}

/// A WAQI station that always reads 25.
class _Station extends WaqiClient {
  _Station() : super(Dio(), 'token');

  @override
  bool get isConfigured => true;

  @override
  Future<AirQuality?> fetch(
    double lat,
    double lon, {
    LlmCancelToken? cancel,
  }) async => const AirQuality(aqi: 25, scale: AqiScale.us);
}

/// The controller over [service], with the unit [saved] (null: nothing
/// saved, so the device region's default), and WAQI's station when [waqi].
/// [settings] stands for the settings store, made over the database, and
/// [l10n] words the app's notices.
Future<ProviderContainer> _harness(
  _Service service, {
  String? saved,
  bool waqi = false,
  SettingsRepo Function(AppDatabase db)? settings,
  AppLocalizations? l10n,
}) async {
  final db = AppDatabase(NativeDatabase.memory());
  final c = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      openMeteoClientProvider.overrideWithValue(OpenMeteoClient(service.dio())),
      if (waqi) waqiClientProvider.overrideWithValue(_Station()),
      if (settings != null)
        settingsRepoProvider.overrideWithValue(settings(db)),
      if (l10n != null) appLocalizationsProvider.overrideWithValue(l10n),
    ],
  );
  addTearDown(() async {
    c.dispose();
    await db.close();
  });
  if (saved != null) {
    await c.read(settingsRepoProvider).setString('weather.unit', saved);
  }
  await c.read(weatherUnitProvider.notifier).ready;
  if (waqi) {
    await c.read(airQualitySourceProvider.notifier).ready;
    await c.read(airQualitySourceProvider.notifier).set(AirQualitySource.waqi);
  }
  return c;
}

List<int?> _temps(WeatherReport r) => [
  r.current!.temp,
  r.current!.feelsLike,
  r.current!.dewPoint,
  for (final h in r.hourly) h.temp,
  for (final d in r.daily) ...[d.high, d.low],
];

void main() {
  group('every fetch asks for both unit sets', () {
    test('two forecast requests, °C and °F, one air-quality request, and '
        'each report carries the air quality', () async {
      final service = _Service();
      final reports = (await OpenMeteoClient(
        service.dio(),
      ).fetchReports(_place))!;
      expect(service.forecasts, hasLength(2));
      expect(service.airQuality, hasLength(1));
      final metric = service.forecasts
          .firstWhere((u) => !u.queryParameters.containsKey('temperature_unit'))
          .queryParameters;
      final imperial = service.forecasts
          .firstWhere((u) => u.queryParameters.containsKey('temperature_unit'))
          .queryParameters;
      // Metric names no unit: °C and km/h are Open-Meteo's defaults.
      for (final name in const [
        'temperature_unit',
        'wind_speed_unit',
        'precipitation_unit',
      ]) {
        expect(metric.containsKey(name), isFalse, reason: name);
      }
      expect(imperial['temperature_unit'], 'fahrenheit');
      expect(imperial['wind_speed_unit'], 'mph');
      expect(imperial.containsKey('precipitation_unit'), isFalse);
      // Otherwise the same request, in the place's own zone.
      expect(
        Map.of(imperial)
          ..remove('temperature_unit')
          ..remove('wind_speed_unit'),
        metric,
      );
      expect(metric['timezone'], 'auto');
      for (final unit in WeatherUnit.values) {
        expect(reports[unit]!.unit, unit);
        expect(reports[unit]!.airQuality!.aqi, 42);
      }
    });

    test('the same pair whatever unit the user sees, the region default '
        'included', () async {
      final asked = <String?, Set<String>>{};
      for (final saved in const <String?>[null, 'imperial', 'metric']) {
        final service = _Service();
        final c = await _harness(service, saved: saved);
        await c.read(weatherControllerProvider.notifier).fetchAt(_place);
        asked[saved] = {for (final u in service.forecasts) u.query};
        expect(service.forecasts, hasLength(2));
        // Nothing saved: the device region's unit, imperial on the en_US
        // test device, shown and never sent.
        final region = PlatformDispatcher.instance.locale.countryCode;
        final shown = switch (saved) {
          'imperial' => WeatherUnit.imperial,
          'metric' => WeatherUnit.metric,
          _ =>
            const {'US', 'LR', 'MM'}.contains(region)
                ? WeatherUnit.imperial
                : WeatherUnit.metric,
        };
        expect(c.read(weatherControllerProvider).report!.unit, shown);
      }
      expect(asked['imperial'], asked[null]);
      expect(asked['metric'], asked[null]);
    });
  });

  group('each unit shows its own answer, exactly', () {
    test('temperatures at the rounding edges', () async {
      final service = _Service()
        ..answers[WeatherUnit.metric] = _answer(
          WeatherUnit.metric,
          temps: [for (final t in _metricTemps) t.sent],
        )
        ..answers[WeatherUnit.imperial] = _answer(
          WeatherUnit.imperial,
          temps: [for (final t in _imperialTemps) t.sent],
        );
      final reports = (await OpenMeteoClient(
        service.dio(),
      ).fetchReports(_place))!;
      for (final (unit, table) in [
        (WeatherUnit.metric, _metricTemps),
        (WeatherUnit.imperial, _imperialTemps),
      ]) {
        final r = reports[unit]!;
        final want = [for (final t in table) t.shown];
        expect([for (final h in r.hourly) h.temp], want, reason: unit.name);
        expect([for (final d in r.daily) d.high], want, reason: unit.name);
        expect([for (final d in r.daily) d.low], want, reason: unit.name);
      }
      // Current readings, one edge at a time.
      for (final (unit, table) in [
        (WeatherUnit.metric, _metricTemps),
        (WeatherUnit.imperial, _imperialTemps),
      ]) {
        for (final t in table) {
          final one = _Service()..answers[unit] = _answer(unit, temp: t.sent);
          final r = (await OpenMeteoClient(
            one.dio(),
          ).fetchReports(_place))![unit]!;
          final cur = r.current!;
          expect(
            [cur.temp, cur.feelsLike, cur.dewPoint],
            [t.shown, t.shown, t.shown],
            reason: '${unit.name} ${t.sent}',
          );
        }
      }
    });

    test('wind and gusts as sent', () async {
      for (final (unit, table) in [
        (WeatherUnit.metric, _metricSpeeds),
        (WeatherUnit.imperial, _imperialSpeeds),
      ]) {
        final service = _Service()
          ..answers[unit] = _answer(
            unit,
            temps: [for (final _ in table) 10.0],
            gusts: [for (final s in table) s.sent],
          );
        final r = (await OpenMeteoClient(
          service.dio(),
        ).fetchReports(_place))![unit]!;
        expect(
          [for (final d in r.daily) d.maxGust],
          [for (final s in table) s.sent],
        );
        expect(r.current!.maxGustToday, table.first.sent);
        for (final s in table) {
          final one = _Service()..answers[unit] = _answer(unit, wind: s.sent);
          final w = (await OpenMeteoClient(
            one.dio(),
          ).fetchReports(_place))![unit]!;
          expect(w.current!.windSpeed, s.sent);
        }
      }
    });

    for (final unit in WeatherUnit.values) {
      testWidgets('the panel reads each answer as before, ${unit.name}', (
        tester,
      ) async {
        final imperial = unit == WeatherUnit.imperial;
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1280, 3000);
        addTearDown(tester.view.reset);
        final table = imperial ? _imperialSpeeds : _metricSpeeds;
        for (final s in table) {
          final service = _Service()
            ..answers[unit] = _answer(unit, wind: s.sent, gusts: [s.sent]);
          final report = (await tester.runAsync(
            () => OpenMeteoClient(service.dio()).fetchReports(_place),
          ))![unit]!;
          await tester.pumpWidget(
            l10nHost(
              WeatherPanel(
                report: report,
                onRefresh: () {},
                onToggleUnit: () {},
              ),
              scaffold: true,
            ),
          );
          expect(find.text('${s.shown} SW'), findsOneWidget);
          expect(find.text('Max gust ${s.shown} today'), findsOneWidget);
        }
        final texts = [
          for (final e in find.byType(Text).evaluate())
            (e.widget as Text).data ??
                (e.widget as Text).textSpan?.toPlainText(),
        ];
        // °C: 18.4, feels 17.6, dew 4.7, high 20.2, low -2.5;
        // °F: 64.4, feels 63.7, dew 40.5, high 68.4, low 27.5; 1012.4 hPa;
        // 16,000 m.
        expect(
          texts,
          containsAll(
            imperial
                ? [
                    '64°',
                    '°F',
                    'Feels like 64°',
                    '68°',
                    '28°',
                    '29.90 inHg',
                    '41°',
                    '9.9 mi',
                  ]
                : [
                    '18°',
                    '°C',
                    'Feels like 18°',
                    '20°',
                    '-3°',
                    '1012 hPa',
                    '5°',
                    '16 km',
                  ],
          ),
        );
      });
    }

    test('a °C/°F tap shows the other answer, with no request', () async {
      final service = _Service();
      final c = await _harness(service, saved: 'metric');
      final ctl = c.read(weatherControllerProvider.notifier);
      await ctl.fetchAt(_place);
      expect(_temps(c.read(weatherControllerProvider).report!), [
        18,
        18,
        5,
        20,
        20,
        -3,
      ]);
      await ctl.toggleUnit();
      final f = c.read(weatherControllerProvider).report!;
      expect(f.unit, WeatherUnit.imperial);
      // The °F answer's own 64.4, not 18.4 °C converted (65).
      expect(_temps(f), [64, 64, 41, 68, 68, 28]);
      expect(f.current!.windSpeed, 8.8);
      await ctl.toggleUnit();
      expect(
        c.read(weatherControllerProvider).report!.unit,
        WeatherUnit.metric,
      );
      expect(service.forecasts, hasLength(2));
      expect(c.read(weatherControllerProvider).missingUnit, isNull);
    });

    test('a WAQI station reading goes on both units', () async {
      final service = _Service();
      final c = await _harness(service, saved: 'metric', waqi: true);
      final ctl = c.read(weatherControllerProvider.notifier);
      await ctl.fetchAt(_place);
      for (final _ in WeatherUnit.values) {
        final report = c.read(weatherControllerProvider).report!;
        expect(report.airQuality!.aqi, 25, reason: report.unit.name);
        expect(report.isStationAirQuality, isTrue, reason: report.unit.name);
        await ctl.toggleUnit();
      }
    });

    test('a pair with both units is reused within 15 minutes', () async {
      final service = _Service();
      final c = await _harness(service);
      final ctl = c.read(weatherControllerProvider.notifier);
      await ctl.fetchAt(_place);
      await ctl.fetchAt(const GeoCity(name: 'Paris', lat: 48.85, lon: 2.35));
      await ctl.fetchAt(_place);
      expect(service.forecasts, hasLength(4));
      // And both of its units come back from the cache.
      await ctl.toggleUnit();
      await ctl.toggleUnit();
      expect(service.forecasts, hasLength(4));
      expect(c.read(weatherControllerProvider).missingUnit, isNull);
    });
  });

  // A °C/°F tap whose choice the settings store refuses: the unit and the
  // report stay as they were, "Could not save the setting." says so, kept
  // in Notifications, and nothing escapes, as Weather's Air quality Save
  // does (TOOLS-54 line 8, found 2026-12-01; WEATHER-TOKEN.3 A).
  group('a °C/°F choice the settings store refuses', () {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      test('(${locale.languageCode}) keeps the unit in use and says '
          'so', () async {
        final l10n = lookupAppLocalizations(locale);
        final service = _Service();
        late _FailingSettings settings;
        final c = await _harness(
          service,
          saved: 'metric',
          settings: (db) => settings = _FailingSettings(db),
          l10n: l10n,
        );
        final ctl = c.read(weatherControllerProvider.notifier);
        await ctl.fetchAt(_place);
        settings.failing = true;

        await ctl.toggleUnit();
        expect(c.read(weatherUnitProvider), WeatherUnit.metric);
        expect(
          c.read(weatherControllerProvider).report!.unit,
          WeatherUnit.metric,
        );
        expect(await settings.getString('weather.unit'), 'metric');
        expect(
          [for (final n in c.read(notificationServiceProvider)) n.message],
          [l10n.settingSaveFailed],
        );
        expect(service.forecasts, hasLength(2), reason: 'nothing fetched');

        // Once the store takes it, the tap switches the unit as before.
        settings.failing = false;
        await ctl.toggleUnit();
        expect(c.read(weatherUnitProvider), WeatherUnit.imperial);
        expect(
          c.read(weatherControllerProvider).report!.unit,
          WeatherUnit.imperial,
        );
        expect(await settings.getString('weather.unit'), 'imperial');
        expect(c.read(notificationServiceProvider), hasLength(1));
      });
    }

    test('the unit itself is used only once saved', () async {
      final service = _Service();
      late _FailingSettings settings;
      final c = await _harness(
        service,
        saved: 'imperial',
        settings: (db) => settings = _FailingSettings(db),
      );
      settings.failing = true;
      await expectLater(
        c.read(weatherUnitProvider.notifier).set(WeatherUnit.metric),
        throwsA(isA<FileSystemException>()),
      );
      expect(c.read(weatherUnitProvider), WeatherUnit.imperial);
      expect(await settings.getString('weather.unit'), 'imperial');
    });
  });

  group('when one unit doesn\'t arrive', () {
    for (final (mode, what) in const [
      (_Mode.fail, 'fails'),
      (_Mode.wrongUnits, 'answers in the other units'),
      (_Mode.nothing, 'answers with nothing'),
    ]) {
      test('the °F request $what: °C shows, and °F is named missing', () async {
        final service = _Service()..modes[WeatherUnit.imperial] = mode;
        final c = await _harness(service, saved: 'imperial');
        final ctl = c.read(weatherControllerProvider.notifier);
        await ctl.fetchAt(_place);
        var state = c.read(weatherControllerProvider);
        expect(state.phase, WeatherPhase.done);
        expect(state.report!.unit, WeatherUnit.metric);
        expect(_temps(state.report!), [18, 18, 5, 20, 20, -3]);
        expect(state.missingUnit, WeatherUnit.imperial);
        expect(state.error, isNull);
        // Choosing °C: the same report, nothing missing.
        await ctl.toggleUnit();
        state = c.read(weatherControllerProvider);
        expect(state.report!.unit, WeatherUnit.metric);
        expect(state.missingUnit, isNull);
        // °F again: still missing, never converted.
        await ctl.toggleUnit();
        state = c.read(weatherControllerProvider);
        expect(state.report!.unit, WeatherUnit.metric);
        expect(state.missingUnit, WeatherUnit.imperial);
        expect(service.forecasts, hasLength(2));
      });
    }

    test('the °C request fails: °F shows, and °C is named missing', () async {
      final service = _Service()..modes[WeatherUnit.metric] = _Mode.fail;
      final c = await _harness(service, saved: 'metric');
      await c.read(weatherControllerProvider.notifier).fetchAt(_place);
      final state = c.read(weatherControllerProvider);
      expect(state.report!.unit, WeatherUnit.imperial);
      expect(_temps(state.report!), [64, 64, 41, 68, 68, 28]);
      expect(state.missingUnit, WeatherUnit.metric);
    });

    test('the other unit missing says nothing until it is chosen', () async {
      final service = _Service()..modes[WeatherUnit.imperial] = _Mode.fail;
      final c = await _harness(service, saved: 'metric');
      final ctl = c.read(weatherControllerProvider.notifier);
      await ctl.fetchAt(_place);
      expect(c.read(weatherControllerProvider).missingUnit, isNull);
      await ctl.toggleUnit();
      expect(
        c.read(weatherControllerProvider).missingUnit,
        WeatherUnit.imperial,
      );
    });

    test(
      'a pair missing a unit isn\'t reused: going back asks again',
      () async {
        final service = _Service()..modes[WeatherUnit.imperial] = _Mode.fail;
        final c = await _harness(service, saved: 'imperial');
        final ctl = c.read(weatherControllerProvider.notifier);
        await ctl.fetchAt(_place);
        service.modes.clear();
        await ctl.fetchAt(_place);
        expect(service.forecasts, hasLength(4));
        final state = c.read(weatherControllerProvider);
        expect(state.report!.unit, WeatherUnit.imperial);
        expect(state.missingUnit, isNull);
      },
    );

    test('Retry asks for both again, and the chosen unit shows', () async {
      final service = _Service()..modes[WeatherUnit.imperial] = _Mode.fail;
      final c = await _harness(service, saved: 'imperial');
      final ctl = c.read(weatherControllerProvider.notifier);
      await ctl.fetchAt(_place);
      service.modes.clear();
      await ctl.retry();
      expect(service.forecasts, hasLength(4));
      final state = c.read(weatherControllerProvider);
      expect(state.report!.unit, WeatherUnit.imperial);
      expect(_temps(state.report!), [64, 64, 41, 68, 68, 28]);
      expect(state.missingUnit, isNull);
      // Now whole, the pair is reused.
      await ctl.fetchAt(_place);
      expect(service.forecasts, hasLength(4));
    });

    test('both fail: the error, no report, no air-quality request', () async {
      final service = _Service()
        ..modes[WeatherUnit.metric] = _Mode.fail
        ..modes[WeatherUnit.imperial] = _Mode.fail;
      final c = await _harness(service);
      await c.read(weatherControllerProvider.notifier).fetchAt(_place);
      final state = c.read(weatherControllerProvider);
      expect(state.phase, WeatherPhase.error);
      expect(state.report, isNull);
      expect(state.error, isNotEmpty);
      expect(service.airQuality, isEmpty);
    });

    test('TOOLS-50.2 A: the Chinese line says the unit is how the weather is '
        'loaded and that it switched, either way round', () {
      final zh = lookupAppLocalizations(const Locale('zh'));
      expect(zh.weatherErrorUnitMissing('°F', '°C'), '无法以 °F 加载天气，因此改用 °C 显示。');
      expect(zh.weatherErrorUnitMissing('°C', '°F'), '无法以 °C 加载天气，因此改用 °F 显示。');
      // English is unchanged.
      expect(
        lookupAppLocalizations(
          const Locale('en'),
        ).weatherErrorUnitMissing('°C', '°F'),
        "Couldn't load the weather in °C, so it shows in °F.",
      );
    });

    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('the page says so over the report, with Retry, '
          '${locale.languageCode}', (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 1400);
        addTearDown(tester.view.reset);
        final service = _Service()..modes[WeatherUnit.imperial] = _Mode.fail;
        final c = (await tester.runAsync(
          () => _harness(service, saved: 'imperial'),
        ))!;
        // Unmounted before the database closes, also when a check fails.
        addTearDown(() => tester.pumpWidget(const SizedBox()));
        await tester.runAsync(
          () => c.read(weatherControllerProvider.notifier).fetchAt(_place),
        );
        await tester.pumpWidget(
          l10nProviderHost(c, const WeatherScreen(), locale: locale),
        );
        await tester.pump();
        final l10n = await AppLocalizations.delegate.load(locale);
        final line = l10n.weatherErrorUnitMissing('°F', '°C');
        expect(
          line,
          locale.languageCode == 'en'
              ? "Couldn't load the weather in °F, so it shows in °C."
              : '无法以 °F 加载天气，因此改用 °C 显示。',
        );
        expect(find.text(line), findsOneWidget);
        expect(find.text(l10n.actionRetry), findsOneWidget);
        // The report under it is the °C one.
        expect(find.text('18°'), findsWidgets);

        service.modes.clear();
        await tester.tap(find.text(l10n.actionRetry));
        // The request runs in the test's clock, its database write in real
        // time: step both until the new pair has come and gone through.
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 20));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
        }
        expect(service.forecasts, hasLength(4));
        expect(find.text(line), findsNothing);
        expect(find.text('64°'), findsWidgets);
      });
    }
  });

  // Weather reports give the pressure reduced to sea level; the ground's
  // reads far lower in a high city (Denver about 834 hPa), so the Pressure
  // tile shows Open-Meteo's pressure_msl (owner, 2026-11-28, TOOLS-51.4 A).
  group('TOOLS-51.4 A: Pressure is the sea-level pressure', () {
    test('both forecast requests ask for pressure_msl, not '
        'surface_pressure', () async {
      final service = _Service();
      await OpenMeteoClient(service.dio()).fetchReports(_place);
      expect(service.forecasts, hasLength(2));
      for (final u in service.forecasts) {
        final current = u.queryParameters['current']!.split(',');
        expect(current, contains('pressure_msl'), reason: u.query);
        expect(current, isNot(contains('surface_pressure')), reason: u.query);
      }
    });

    for (final unit in WeatherUnit.values) {
      testWidgets('a Denver answer shows the sea-level figure, '
          '${unit.name}', (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1280, 3000);
        addTearDown(tester.view.reset);
        final answer = _answer(unit);
        // Open-Meteo gives both in hPa, in either unit set.
        (answer['current'] as Map<String, dynamic>)
          ..['pressure_msl'] = 1013.2
          ..['surface_pressure'] = 834.0;
        final service = _Service()..answers[unit] = answer;
        final report = (await tester.runAsync(
          () => OpenMeteoClient(service.dio()).fetchReports(_place),
        ))![unit]!;
        await tester.pumpWidget(
          l10nHost(
            WeatherPanel(report: report, onRefresh: () {}, onToggleUnit: () {}),
            scaffold: true,
          ),
        );
        final shown = unit == WeatherUnit.imperial ? '29.92 inHg' : '1013 hPa';
        final ground = unit == WeatherUnit.imperial ? '24.63 inHg' : '834 hPa';
        expect(find.text(shown), findsOneWidget);
        expect(find.text(ground), findsNothing);
      });
    }

    test('DESIGN.md and both Weather guides say so', () {
      final design = File('DESIGN.md').readAsStringSync();
      expect(
        design,
        contains(
          "Pressure shows the pressure reduced to sea level (Open-Meteo's\n  `pressure_msl`)",
        ),
      );
      expect(design, contains('TOOLS-51.4 A'));
      final en = File(
        'website/content/en/tools/weather.md',
      ).readAsStringSync().replaceAll('\n', ' ');
      expect(en, contains('**Pressure** is the pressure reduced to sea level'));
      final zh = File('website/content/zh/tools/weather.md').readAsStringSync();
      expect(zh, contains('**气压**是换算到海平面的气压'));
    });
  });
}

/// Settings whose writes of Weather's unit throw while [failing], as a
/// full disk's would; the other settings Weather saves meanwhile (its
/// recent places) are not the unit's to report.
class _FailingSettings extends SettingsRepo {
  _FailingSettings(super.db);

  var failing = false;

  @override
  Future<void> setString(String key, String value) async {
    if (failing && key == 'weather.unit') {
      throw const FileSystemException('disk full');
    }
    return super.setString(key, value);
  }
}
