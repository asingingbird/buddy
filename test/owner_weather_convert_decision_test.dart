import 'dart:async';
import 'dart:convert';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/weather/weather_controller.dart';
import 'package:buddy/features/weather/weather_panel.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/features/weather/weather_settings.dart';
import 'package:buddy/services/convert/fx_client.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:buddy/services/weather/weather_waqi.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Wire implements HttpClientAdapter {
  _Wire(this.body);
  final Map<String, dynamic> body;
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return ResponseBody.fromString(
      jsonEncode(body),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

const _estimate = WeatherReport(
  city: 'Selected place',
  current: CurrentWeather(temp: 20),
  airQuality: AirQuality(aqi: 42, scale: AqiScale.us),
  sources: [WeatherSource(title: 'Open-Meteo', url: 'https://open-meteo.com')],
);
const _place = GeoCity(name: 'Selected place', lat: 1, lon: 2);

class _Forecast extends OpenMeteoClient {
  _Forecast() : super(Dio());

  @override
  Future<WeatherReports?> fetchReports(
    GeoCity place, {
    LlmCancelToken? cancel,
  }) async => const WeatherReports(metric: _estimate, imperial: _estimate);
}

class _PendingFx extends FxClient {
  final started = <Completer<void>>[Completer<void>(), Completer<void>()];
  final results = <Completer<({double rate, String? asOf, FxSource source})?>>[
    Completer(),
    Completer(),
  ];
  int calls = 0;

  @override
  Future<({double rate, String? asOf, FxSource source})?> rate(
    String from,
    String to, {
    LlmCancelToken? cancel,
  }) {
    final index = calls++;
    started[index].complete();
    return results[index].future;
  }
}

void main() {
  for (final geo in <Object?>[
    [1.01, 2.01],
    [-80, 170],
    null,
    'unavailable',
  ]) {
    test('WAQI geo feed accepts reading without distance gate: $geo', () async {
      final wire = _Wire({
        'status': 'ok',
        'data': {
          'aqi': '200',
          'dominentpol': 'pm25',
          'city': {'name': 'Far-away station', 'geo': geo},
        },
      });
      final dio = Dio()..httpClientAdapter = wire;
      addTearDown(dio.close);
      final aq = await WaqiClient(dio, ' token ').fetch(1, 2);
      expect(aq?.aqi, 200);
      expect(aq?.scale, AqiScale.us);
      expect(aq?.dominantPollutant, 'PM2.5');
      expect(wire.requests.single.uri.path, '/feed/geo:1.0;2.0/');
      expect(wire.requests.single.queryParameters, {'token': 'token'});
    });
  }

  for (final scenario in [
    'no token',
    'no station reading',
    'distant station',
  ]) {
    test('Weather preserves estimate or uses WAQI: $scenario', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final wire = _Wire({
        'status': 'ok',
        'data': {
          'aqi': scenario == 'no station reading' ? '-' : 200,
          'city': {
            'name': 'Far-away station',
            'geo': [-80, 170],
          },
        },
      });
      final dio = Dio()..httpClientAdapter = wire;
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          openMeteoClientProvider.overrideWithValue(_Forecast()),
          waqiClientProvider.overrideWithValue(
            WaqiClient(dio, scenario == 'no token' ? '' : 'token'),
          ),
        ],
      );
      addTearDown(() async {
        c.dispose();
        dio.close();
        await db.close();
      });
      await c.read(airQualitySourceProvider.notifier).ready;
      await c
          .read(airQualitySourceProvider.notifier)
          .set(AirQualitySource.waqi);
      await c.read(weatherControllerProvider.notifier).fetchAt(_place);
      final state = c.read(weatherControllerProvider);
      expect(state.phase, WeatherPhase.done);
      expect(state.report?.current?.temp, 20);
      expect(
        state.report?.airQuality?.aqi,
        scenario == 'distant station' ? 200 : 42,
      );
      expect(state.report?.isStationAirQuality, scenario == 'distant station');
      expect(wire.requests.length, scenario == 'no token' ? 0 : 1);
    });
  }

  for (final superseding in ['clear', 'new pair', 'same currency']) {
    test('Convert discards pending rate after $superseding', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final fx = _PendingFx();
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          fxClientProvider.overrideWithValue(fx),
        ],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      final controller = c.read(currencyControllerProvider.notifier);
      final old = controller.convert(amount: 10, from: 'USD', to: 'EUR');
      await fx.started.first.future;
      if (superseding == 'clear') {
        controller.clear();
      } else if (superseding == 'same currency') {
        await controller.convert(amount: 7, from: 'GBP', to: 'GBP');
      } else {
        final newer = controller.convert(amount: 7, from: 'USD', to: 'GBP');
        await fx.started.last.future;
        fx.results.last.complete((
          rate: 0.8,
          asOf: null,
          source: FxSource.frankfurter,
        ));
        await newer;
      }
      fx.results.first.complete((
        rate: 0.9,
        asOf: null,
        source: FxSource.frankfurter,
      ));
      await old;
      final state = c.read(currencyControllerProvider);
      if (superseding == 'clear') {
        expect(state.phase, FxPhase.idle);
        expect(state.result, isNull);
      } else {
        expect(state.phase, FxPhase.done);
        expect(state.result?.to, 'GBP');
        expect(state.result?.amount, 7);
        expect(state.result?.rate, superseding == 'same currency' ? 1 : 0.8);
      }
    });
  }

  for (final locale in ['en', 'zh']) {
    for (final status in ['no token', 'no reading', 'rejected']) {
      testWidgets('AQI estimate label and tooltip: $locale / $status', (
        tester,
      ) async {
        await tester.binding.setSurfaceSize(const Size(500, 1000));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          l10nHost(
            WeatherPanel(
              report: _estimate.withWaqiTokenRejected(status == 'rejected'),
              hasWaqiToken: status != 'no token',
              onRefresh: () {},
              onToggleUnit: () {},
            ),
            locale: Locale(locale),
            scaffold: true,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(locale == 'zh' ? '估算' : 'Estimate'), findsOneWidget);
        final tooltipText = tester
            .widgetList<Tooltip>(find.byType(Tooltip))
            .map((t) => t.message ?? '')
            .join('\n');
        expect(tooltipText, contains(locale == 'zh' ? '估算' : 'estimate'));
        expect(tooltipText, isNot(contains('Modelled')));
        expect(tooltipText, isNot(contains('模型')));
        if (status == 'rejected') {
          expect(tooltipText, contains(locale == 'zh' ? '被拒绝' : 'rejected'));
        }
      });
    }
  }

  testWidgets('WAQI panel shows reading but never station name or distance', (
    tester,
  ) async {
    final wire = _Wire({
      'status': 'ok',
      'data': {
        'aqi': 200,
        'city': {
          'name': 'Far-away station',
          'geo': [-80, 170],
        },
      },
    });
    final dio = Dio()..httpClientAdapter = wire;
    addTearDown(dio.close);
    final aq = await tester.runAsync(
      () => WaqiClient(dio, 'token').fetch(1, 2),
    );
    expect(aq, isNotNull);
    await tester.binding.setSurfaceSize(const Size(500, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      l10nHost(
        WeatherPanel(
          report: _estimate.withAirQuality(aq!, source: WaqiClient.source),
          hasWaqiToken: true,
          onRefresh: () {},
          onToggleUnit: () {},
        ),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('200 · Unhealthy'), findsOneWidget);
    expect(find.text('WAQI'), findsOneWidget);
    final text = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data ?? t.textSpan?.toPlainText() ?? '')
        .join('\n');
    final tooltips = tester
        .widgetList<Tooltip>(find.byType(Tooltip))
        .map((t) => t.message ?? '')
        .join('\n');
    expect('$text\n$tooltips', isNot(contains('Far-away station')));
    expect('$text\n$tooltips', isNot(matches(r'\b\d+(?:\.\d+)?\s*(km|mi)\b')));
  });
}
