import 'dart:async';
import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/features/weather/weather_controller.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/services/convert/fx_client.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/weather/photon_geocoder.dart';
import 'package:buddy/services/weather/tool_service_failure.dart';
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:buddy/services/weather/weather_waqi.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

typedef _Rate = ({double rate, String? asOf, FxSource source});

class _HeldFx extends FxClient {
  final rates = <Completer<_Rate?>>[];
  final histories = <Completer<List<FxPoint>?>>[];
  final rateTokens = <LlmCancelToken>[];
  final historyTokens = <LlmCancelToken>[];

  @override
  Future<_Rate?> rate(String from, String to, {LlmCancelToken? cancel}) {
    rateTokens.add(cancel!);
    final result = Completer<_Rate?>();
    rates.add(result);
    return result.future;
  }

  @override
  Future<List<FxPoint>?> history(
    String from,
    String to,
    DateTime start, {
    LlmCancelToken? cancel,
  }) {
    historyTokens.add(cancel!);
    final result = Completer<List<FxPoint>?>();
    histories.add(result);
    return result.future;
  }
}

class _HeldForecast extends OpenMeteoClient {
  _HeldForecast() : super(Dio());
  final tokens = <LlmCancelToken>[];
  final results = <Completer<WeatherReports?>>[];

  @override
  Future<WeatherReports?> fetchReports(
    GeoCity place, {
    LlmCancelToken? cancel,
  }) {
    tokens.add(cancel!);
    final result = Completer<WeatherReports?>();
    results.add(result);
    return result.future;
  }
}

void main() {
  final services = <String, Future<Object?> Function(Dio, LlmCancelToken)>{
    'FX spot': (dio, cancel) =>
        FxClient(dio).rate('USD', 'EUR', cancel: cancel),
    'FX history': (dio, cancel) =>
        FxClient(dio).history('USD', 'EUR', DateTime(2025), cancel: cancel),
    'Photon': (dio, cancel) =>
        PhotonGeocoder(dio).searchCities('London', cancel: cancel),
    'Open-Meteo geocode': (dio, cancel) =>
        OpenMeteoClient(dio).searchCities('London', cancel: cancel),
    'Open-Meteo forecast': (dio, cancel) => OpenMeteoClient(dio).fetchReports(
      const GeoCity(name: 'London', lat: 1, lon: 2),
      cancel: cancel,
    ),
    'WAQI': (dio, cancel) =>
        WaqiClient(dio, 'token').fetch(1, 2, cancel: cancel),
  };
  for (final entry in services.entries) {
    test(
      '${entry.key} Stop cancels a real pending HTTP request without fallback',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final entered = Completer<void>();
        // The forecast asks for both unit sets at once (owner, 2026-11-26,
        // Weather °F B); Stop cancels both, and nothing follows them.
        final expected = entry.key == 'Open-Meteo forecast' ? 2 : 1;
        var calls = 0;
        final subscription = server.listen((request) {
          calls++;
          if (calls == expected && !entered.isCompleted) entered.complete();
          // Deliberately never send headers: only transport cancellation can end it.
        });
        final dio = Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, handler) {
                options.path =
                    'http://127.0.0.1:${server.port}${options.uri.path}';
                options.baseUrl = '';
                handler.next(options);
              },
            ),
          );
        addTearDown(() async {
          dio.close(force: true);
          await subscription.cancel();
          await server.close(force: true);
        });
        final token = LlmCancelToken();
        final result = entry.value(dio, token);
        final checked = expectLater(
          result,
          throwsA(
            isA<DioException>().having(
              (e) => e.type,
              'type',
              DioExceptionType.cancel,
            ),
          ),
        );
        await entered.future.timeout(const Duration(seconds: 5));
        token.cancel();
        await checked.timeout(const Duration(seconds: 5));
        expect(calls, expected);
      },
    );
  }

  late AppDatabase db;
  late ProviderContainer container;
  late _HeldFx fx;
  late _HeldForecast forecast;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    fx = _HeldFx();
    forecast = _HeldForecast();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        fxClientProvider.overrideWithValue(fx),
        fxHistoryClientProvider.overrideWithValue(fx),
        openMeteoClientProvider.overrideWithValue(forecast),
      ],
    );
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  test(
    'same-currency conversion releases its key without touching the network',
    () async {
      await container
          .read(currencyControllerProvider.notifier)
          .convert(amount: 2, from: 'USD', to: 'USD');
      expect(container.read(convertOperationOwnerProvider).isActive, isFalse);
      expect(container.read(currencyControllerProvider).result?.converted, 2);
      expect(fx.rates, isEmpty);
    },
  );

  test(
    'currency typed timeout is distinct from unsupported pair and can retry',
    () async {
      final controller = container.read(currencyControllerProvider.notifier);
      final request = controller.convert(amount: 1, from: 'USD', to: 'EUR');
      await pumpEventQueue();
      fx.rates.single.completeError(
        ToolServiceFailure(
          DioException(
            requestOptions: RequestOptions(),
            type: DioExceptionType.receiveTimeout,
          ),
        ),
      );
      await request;
      expect(container.read(currencyControllerProvider).phase, FxPhase.error);
      expect(
        container.read(currencyControllerProvider).error,
        container.read(appLocalizationsProvider).errorTimeout,
      );
      final retry = controller.convert(amount: 1, from: 'USD', to: 'EUR');
      await pumpEventQueue();
      fx.rates.last.complete((
        rate: 0.9,
        asOf: null,
        source: FxSource.frankfurter,
      ));
      await retry;
      expect(container.read(currencyControllerProvider).phase, FxPhase.done);
    },
  );

  test(
    'history failure remains typed and retryable rather than unsupported',
    () async {
      final controller = container.read(fxHistoryControllerProvider.notifier);
      final request = controller.load('USD', 'EUR', FxRange.week);
      await pumpEventQueue();
      final cause = DioException(
        requestOptions: RequestOptions(),
        type: DioExceptionType.connectionError,
      );
      fx.histories.single.completeError(ToolServiceFailure(cause));
      await request;
      final state = container.read(fxHistoryControllerProvider);
      expect(state.phase, FxHistoryPhase.error);
      expect((state.error as ToolServiceFailure).cause, same(cause));
    },
  );

  test(
    'weather preserves typed failure cause instead of reporting city not found',
    () async {
      final controller = container.read(weatherControllerProvider.notifier);
      final request = controller.fetchAt(
        const GeoCity(name: 'London', lat: 1, lon: 2),
      );
      await pumpEventQueue();
      forecast.results.single.completeError(
        ToolServiceFailure(
          DioException(
            requestOptions: RequestOptions(),
            type: DioExceptionType.receiveTimeout,
          ),
        ),
      );
      await request;
      expect(
        container.read(weatherControllerProvider).phase,
        WeatherPhase.error,
      );
      expect(
        container.read(weatherControllerProvider).error,
        container.read(appLocalizationsProvider).errorTimeout,
      );
    },
  );

  test(
    'rate and history share one owner without cancelling each other',
    () async {
      final currency = container.read(currencyControllerProvider.notifier);
      final history = container.read(fxHistoryControllerProvider.notifier);
      final rateRequest = currency.convert(amount: 1, from: 'USD', to: 'EUR');
      final historyRequest = history.load('USD', 'EUR', FxRange.week);
      await pumpEventQueue();
      final owner = container.read(convertOperationOwnerProvider);
      expect(owner.keys.toSet(), {'rate', 'history'});
      currency.clear();
      expect(fx.rateTokens.single.isCancelled, isTrue);
      expect(fx.historyTokens.single.isCancelled, isFalse);
      fx.rates.single.complete(null);
      fx.histories.single.complete(null);
      await Future.wait([rateRequest, historyRequest]);
      expect(owner.isActive, isFalse);
    },
  );

  test(
    'disposing the provider owner cancels rate, history and weather handles',
    () async {
      final rate = container
          .read(currencyControllerProvider.notifier)
          .convert(amount: 1, from: 'USD', to: 'EUR');
      final history = container
          .read(fxHistoryControllerProvider.notifier)
          .load('USD', 'EUR', FxRange.week);
      final weather = container
          .read(weatherControllerProvider.notifier)
          .fetchAt(const GeoCity(name: 'London', lat: 1, lon: 2));
      await pumpEventQueue();
      container.invalidate(currencyControllerProvider);
      container.invalidate(fxHistoryControllerProvider);
      container.invalidate(weatherControllerProvider);
      expect(fx.rateTokens.single.isCancelled, isTrue);
      expect(fx.historyTokens.single.isCancelled, isTrue);
      expect(forecast.tokens.single.isCancelled, isTrue);
      fx.rates.single.complete(null);
      fx.histories.single.complete(null);
      forecast.results.single.complete(null);
      await Future.wait([rate, history, weather]);
    },
  );
}
