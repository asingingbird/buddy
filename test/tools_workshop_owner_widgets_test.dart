import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/features/weather/weather_controller.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/features/weather/weather_screen.dart';
import 'package:buddy/services/convert/fx_client.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/weather/tool_service_failure.dart';
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/memory_key_store.dart';
import 'support/weather_reports.dart';

class _Fx extends FxClient {
  final tokens = <LlmCancelToken>[];
  final results =
      <Completer<({double rate, String? asOf, FxSource source})?>>[];
  final historyTokens = <LlmCancelToken>[];
  final histories = <Completer<List<FxPoint>?>>[];
  @override
  Future<({double rate, String? asOf, FxSource source})?> rate(
    String from,
    String to, {
    LlmCancelToken? cancel,
  }) {
    tokens.add(cancel!);
    final result = Completer<({double rate, String? asOf, FxSource source})?>();
    results.add(result);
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

class _Forecast extends OpenMeteoClient {
  _Forecast() : super(Dio());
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
  late AppDatabase db;
  late ProviderContainer container;
  late _Fx fx;
  late _Forecast forecast;
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    fx = _Fx();
    forecast = _Forecast();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(MemoryKeyStore.of(db)),
        fxClientProvider.overrideWithValue(fx),
        fxHistoryClientProvider.overrideWithValue(fx),
        openMeteoClientProvider.overrideWithValue(forecast),
      ],
    );
    final providers = container.read(providerRepoProvider);
    await providers.upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'P',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.com',
        keyRef: 'k',
      ),
    );
    await providers.upsertModel(
      const ent.Model(id: 'm', providerId: 'p', apiName: 'm', displayName: 'M'),
    );
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> mount(
    WidgetTester tester,
    Widget screen,
    ValueNotifier<bool> visible,
  ) async {
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        ValueListenableBuilder<bool>(
          valueListenable: visible,
          child: screen,
          builder: (_, enabled, child) =>
              TickerMode(enabled: enabled, child: child!),
        ),
      ),
    );
    await tester.runAsync(pumpEventQueue);
    await tester.pump();
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(pumpEventQueue);
  }

  testWidgets(
    'Weather shows progress only and its fetch outlives hiding and removal',
    (tester) async {
      final visible = ValueNotifier(true);
      addTearDown(visible.dispose);
      await mount(tester, const WeatherScreen(), visible);
      final controller = container.read(weatherControllerProvider.notifier);
      final request = controller.fetchAt(
        const GeoCity(name: 'London', lat: 1, lon: 2),
      );
      await tester.runAsync(pumpEventQueue);
      await tester.pump();
      expect(find.byType(CircleStopButton), findsNothing);
      expect(
        find.text(
          container.read(appLocalizationsProvider).weatherLoadingCity('London'),
        ),
        findsOneWidget,
      );
      visible.value = false;
      await tester.pump();
      expect(forecast.tokens.single.isCancelled, isFalse);
      forecast.results.single.complete(
        bothUnits(
          (unit) => WeatherReport(
            city: 'London',
            unit: unit,
            current: const CurrentWeather(temp: 20),
          ),
        ),
      );
      await tester.runAsync(() => request);
      visible.value = true;
      await tester.pump();
      expect(
        container.read(weatherControllerProvider).phase,
        WeatherPhase.done,
      );
      final next = controller.refresh();
      await tester.runAsync(pumpEventQueue);
      // A Weather page pushed over the Tools hub is removed when it is left.
      await unmount(tester);
      expect(forecast.tokens.last.isCancelled, isFalse);
      forecast.results.last.complete(
        bothUnits(
          (unit) => WeatherReport(
            city: 'London',
            unit: unit,
            current: const CurrentWeather(temp: 21),
          ),
        ),
      );
      await tester.runAsync(() => next);
      expect(
        container.read(weatherControllerProvider).report?.current?.temp,
        21,
      );
    },
  );

  testWidgets(
    'Convert shows progress only and its rate outlives hiding and removal',
    (tester) async {
      final visible = ValueNotifier(true);
      addTearDown(visible.dispose);
      await mount(tester, const ConvertScreen(), visible);
      await tester.runAsync(pumpEventQueue);
      await tester.pump();
      expect(find.byType(CircleStopButton), findsNothing);
      expect(
        find.byWidgetPredicate(
          (widget) => widget.runtimeType.toString() == '_FlagsMarquee',
        ),
        findsOneWidget,
      );
      visible.value = false;
      await tester.pump();
      expect(fx.tokens.single.isCancelled, isFalse);
      fx.results.single.complete((
        rate: 0.9,
        asOf: null,
        source: FxSource.frankfurter,
      ));
      await tester.runAsync(pumpEventQueue);
      visible.value = true;
      await tester.pump();
      expect(container.read(currencyControllerProvider).phase, FxPhase.done);
      final next = container
          .read(currencyControllerProvider.notifier)
          .convert(amount: 1, from: 'USD', to: 'EUR', force: true);
      await tester.runAsync(pumpEventQueue);
      // A Convert page pushed over the Tools hub is removed when it is left.
      await unmount(tester);
      expect(fx.tokens.last.isCancelled, isFalse);
      fx.results.last.complete((
        rate: 0.95,
        asOf: null,
        source: FxSource.frankfurter,
      ));
      await tester.runAsync(() => next);
      expect(container.read(currencyControllerProvider).result?.rate, 0.95);
    },
  );

  testWidgets(
    'FX history has progress only and distinguishes failed request from missing series',
    (tester) async {
      final visible = ValueNotifier(true);
      addTearDown(visible.dispose);
      await mount(tester, const ConvertScreen(), visible);
      await tester.runAsync(pumpEventQueue);
      fx.results.single.complete((
        rate: 0.9,
        asOf: null,
        source: FxSource.frankfurter,
      ));
      await tester.runAsync(pumpEventQueue);
      await tester.pump();
      await tester.tap(
        find.text(container.read(appLocalizationsProvider).convertRateHistory),
      );
      await tester.runAsync(pumpEventQueue);
      await tester.pump();
      expect(find.byType(CircleStopButton), findsNothing);
      expect(
        find.byWidgetPredicate(
          (widget) => widget.runtimeType.toString() == '_FlagsMarquee',
        ),
        findsOneWidget,
      );
      fx.histories.single.complete(null);
      await tester.runAsync(pumpEventQueue);
      await tester.pump();
      expect(
        container.read(fxHistoryControllerProvider).phase,
        FxHistoryPhase.unsupported,
      );
      expect(
        find.text(
          container.read(appLocalizationsProvider).convertHistoryUnavailable,
        ),
        findsOneWidget,
      );
      unawaited(
        container
            .read(fxHistoryControllerProvider.notifier)
            .load('USD', 'EUR', FxRange.week),
      );
      await tester.runAsync(pumpEventQueue);
      fx.histories.last.completeError(
        ToolServiceFailure(
          DioException(
            requestOptions: RequestOptions(),
            type: DioExceptionType.receiveTimeout,
          ),
        ),
      );
      await tester.runAsync(pumpEventQueue);
      await tester.pump();
      expect(
        find.text(container.read(appLocalizationsProvider).errorTimeout),
        findsOneWidget,
      );
      expect(
        find.text(
          container.read(appLocalizationsProvider).convertHistoryUnavailable,
        ),
        findsNothing,
      );
      await unmount(tester);
    },
  );
}
