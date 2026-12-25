// Seventeenth-review fix round (2026-11-17), Tools: TOOLS-42 lines 1, 2, 3,
// 5, 6, 7 and 16.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/convert/currency_catalog.dart';
import 'package:buddy/features/convert/currency_info.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/features/convert/unit_convert.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/weather/weather_controller.dart';
import 'package:buddy/features/weather/weather_location.dart';
import 'package:buddy/features/weather/weather_panel.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/features/weather/weather_screen.dart';
import 'package:buddy/features/weather/weather_settings.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/weather/photon_geocoder.dart';
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/mock_fx_providers.dart';

/// A fixed report in the unit asked for, its location clock at [clock].
class _Client extends OpenMeteoClient {
  _Client(this.clock) : super(Dio());
  final DateTime clock;

  @override
  Future<WeatherReports?> fetchReports(
    GeoCity place, {
    LlmCancelToken? cancel,
  }) async => WeatherReports(
    metric: _report(
      place,
      WeatherUnit.metric,
      // The same weather as Open-Meteo answers it in °C.
      const CurrentWeather(temp: 18, feelsLike: 19, dewPoint: 15),
      const [(28, 14), (32, 14), (32, 16)],
    ),
    imperial: _report(
      place,
      WeatherUnit.imperial,
      // The recorded Mountain View fixture's figures, as fetched in °F.
      const CurrentWeather(temp: 65, feelsLike: 67, dewPoint: 58),
      const [(83, 57), (89, 57), (90, 60)],
    ),
  );

  WeatherReport _report(
    GeoCity place,
    WeatherUnit unit,
    CurrentWeather current,
    List<(int, int)> days,
  ) => WeatherReport(
    city: place.name,
    localTime: '12:00 PM',
    localTimeAt: clock,
    unit: unit,
    current: current,
    daily: [
      for (final (i, (high, low)) in days.indexed)
        DailyEntry(date: const ['Mon', 'Tue', 'Wed'][i], high: high, low: low),
    ],
  );
}

/// Serves a recorded fixture for every request.
class _FixtureAdapter implements HttpClientAdapter {
  _FixtureAdapter(this.name);
  final String name;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromBytes(
    utf8.encode(File('test/fixtures/$name.json').readAsStringSync()),
    200,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );

  @override
  void close({bool force = false}) {}
}

Dio _serving(String fixture) =>
    Dio()..httpClientAdapter = _FixtureAdapter(fixture);

class _OfflineCurrencies extends CurrencyCatalog {
  @override
  List<String> build() => currenciesByName;
}

const _eurUsd = FxResult(
  from: 'EUR',
  to: 'USD',
  amount: 1,
  converted: 1.0812,
  rate: 1.0812,
  asOf: '2026-11-16',
);

/// A loaded EUR → USD rate; a refresh holds until [release].
class _HeldFx extends MockCurrencyController {
  int refreshes = 0;
  Completer<void>? _hold;

  void release() => _hold?.complete();

  @override
  FxState build() => const FxState(phase: FxPhase.done, result: _eurUsd);

  @override
  Future<void> convert({
    required double amount,
    required String from,
    required String to,
    bool force = false,
  }) async {
    if (!force) return;
    refreshes++;
    state = FxState(phase: FxPhase.working, result: state.result);
    final hold = _hold = Completer<void>();
    await hold.future;
    state = const FxState(phase: FxPhase.done, result: _eurUsd);
  }
}

/// Weather loading a report, for the loader's animation.
class _Loading extends WeatherController {
  @override
  WeatherState build() {
    super.build();
    return const WeatherState(phase: WeatherPhase.working, city: 'London');
  }
}

/// The tooltip of the icon button that has the keyboard focus.
String? _focusedTooltip() => FocusManager.instance.primaryFocus?.context
    ?.findAncestorWidgetOfExactType<IconButton>()
    ?.tooltip;

/// Objects of type [T] made and disposed while [body] runs.
Future<(Set<Object>, Set<Object>)> _allocations<T>(
  Future<void> Function() body,
) async {
  final made = <Object>{};
  final disposed = <Object>{};
  void track(ObjectEvent event) {
    if (event.object is! T) return;
    if (event is ObjectCreated) made.add(event.object);
    if (event is ObjectDisposed) disposed.add(event.object);
  }

  FlutterMemoryAllocations.instance.addListener(track);
  try {
    await body();
  } finally {
    FlutterMemoryAllocations.instance.removeListener(track);
  }
  return (made, disposed);
}

void main() {
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  group('TOOLS-42 line 1: unit results without float noise', () {
    String convert(UnitCategory c, String from, String to, double v) =>
        UnitConverter.format(
          UnitConverter.convert(
            v,
            c,
            UnitConverter.unitById(c, from)!,
            UnitConverter.unitById(c, to)!,
          ),
        );

    test('big results keep at most 15 significant digits', () {
      expect(convert(UnitCategory.length, 'km', 'nm', 1), '1000000000000');
      expect(convert(UnitCategory.mass, 't', 'ug', 1), '1000000000000');
      expect(convert(UnitCategory.length, 'ly', 'km', 1), '9460730472580.8');
    });

    test('speed factors are exact', () {
      expect(convert(UnitCategory.speed, 'kmh', 'mps', 360000), '100000');
      expect(convert(UnitCategory.speed, 'kn', 'kmh', 100000), '185200');
      expect(
        convert(UnitCategory.speed, 'kmh', 'mps', 1079252848.8),
        '299792458',
      );
      expect(convert(UnitCategory.angle, 'arcmin', 'arcsec', 1), '60');
    });

    test('an exponent result drops its trailing zeros', () {
      expect(UnitConverter.format(1e-9), '1e-9');
      expect(UnitConverter.format(1.25e-9), '1.25e-9');
      expect(UnitConverter.format(2.5e20), '2.5e+20');
    });

    test('everyday results are unchanged', () {
      expect(UnitConverter.format(1.609344), '1.6093');
      expect(UnitConverter.format(0.5), '0.5');
      expect(UnitConverter.format(100), '100');
      expect(convert(UnitCategory.length, 'mi', 'km', 1.5), '2.414');
    });
  });

  group('Weather controller', () {
    late DateTime now;
    final clock = DateTime.utc(2026, 11, 17, 12);
    const place = GeoCity(
      lat: 37.39,
      lon: -122.08,
      name: 'Mountain View',
      countryCode: 'US',
    );
    const other = GeoCity(lat: 51.5, lon: -0.12, name: 'London');

    ProviderContainer harness() {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      now = DateTime(2026, 11, 17, 12);
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          openMeteoClientProvider.overrideWithValue(_Client(clock)),
          weatherClockProvider.overrideWithValue(() => now),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    List<int?> temps(WeatherReport r) => [
      r.current!.temp,
      r.current!.feelsLike,
      r.current!.dewPoint,
      for (final d in r.daily) ...[d.high, d.low],
    ];

    test('TOOLS-42 line 2: °F → °C → °F gives back the fetched '
        'temperatures', () async {
      final c = harness();
      final units = c.read(weatherUnitProvider.notifier);
      await units.ready;
      await units.set(WeatherUnit.imperial);
      final ctl = c.read(weatherControllerProvider.notifier);
      await ctl.fetchAt(place);
      final fetched = temps(c.read(weatherControllerProvider).report!);
      expect(fetched, [65, 67, 58, 83, 57, 89, 57, 90, 60]);

      await ctl.toggleUnit();
      final metric = c.read(weatherControllerProvider).report!;
      expect(metric.unit, WeatherUnit.metric);
      // The °C answer's own figures, not a conversion.
      expect(temps(metric), [18, 19, 15, 28, 14, 32, 14, 32, 16]);
      await ctl.toggleUnit();
      final back = c.read(weatherControllerProvider).report!;
      expect(back.unit, WeatherUnit.imperial);
      expect(temps(back), fetched);
    });

    test('TOOLS-42 line 7: a cached report shows the clock of now, not of '
        'its fetch', () async {
      final c = harness();
      final ctl = c.read(weatherControllerProvider.notifier);
      await ctl.fetchAt(place);
      expect(c.read(weatherControllerProvider).report!.localTimeAt, clock);

      now = now.add(const Duration(minutes: 10));
      await ctl.fetchAt(other);
      await ctl.fetchAt(place); // a cache hit
      expect(
        c.read(weatherControllerProvider).report!.localTimeAt,
        clock.add(const Duration(minutes: 10)),
      );
    });
  });

  group('TOOLS-42 line 6: one place from both geocoders is one recent', () {
    Future<(GeoCity, GeoCity)> bothGeocoders() async {
      final photon = await PhotonGeocoder(
        _serving('photon_mountain_view'),
      ).searchCities('Mountain View');
      final meteo = await OpenMeteoClient(
        _serving('openmeteo_mountain_view'),
      ).searchCities('Mountain View');
      return (photon.first, meteo.first);
    }

    ProviderContainer harness() {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(c.dispose);
      return c;
    }

    test('the fixtures name the county two ways', () async {
      final (photon, meteo) = await bothGeocoders();
      expect(photon.county, 'Santa Clara');
      expect(meteo.county, 'Santa Clara County');
    });

    test('recording the Open-Meteo place replaces the Photon one', () async {
      final (photon, meteo) = await bothGeocoders();
      final c = harness();
      final recents = c.read(recentCitiesProvider.notifier);
      await recents.record(photon);
      await recents.record(meteo);
      expect(c.read(recentCitiesProvider), [meteo]);
    });

    test('and keeps its pin', () async {
      final (photon, meteo) = await bothGeocoders();
      const paris = GeoCity(lat: 48.86, lon: 2.35, name: 'Paris');
      final c = harness();
      final recents = c.read(recentCitiesProvider.notifier);
      await recents.record(photon);
      await recents.record(paris);
      await recents.togglePin(photon);
      await recents.record(meteo);
      expect(c.read(recentCitiesProvider), [meteo, paris]);
      expect(recents.isPinned(meteo), isTrue);
    });
  });

  test('TOOLS-42 line 5: a Scribe note typed before its first run is '
      'there after a restart', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    ProviderContainer open() {
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(c.dispose);
      return c;
    }

    final first = open();
    first.read(scribeControllerProvider);
    await pumpEventQueue();
    final id = first.read(scribeControllerProvider).entries.single.id;
    first.read(scribeControllerProvider.notifier).setInput(id, 'meeting notes');
    await pumpEventQueue();
    first.dispose();

    final second = open();
    second.read(scribeControllerProvider);
    await pumpEventQueue();
    expect(second.read(scribeControllerProvider).entries.map((e) => e.input), [
      'meeting notes',
    ]);
  });

  group('TOOLS-42 line 3: keyboard focus comes back after a refresh', () {
    Future<void> enter(WidgetTester tester) async {
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
    }

    testWidgets("Weather's Refresh", (tester) async {
      const report = WeatherReport(
        city: 'Mountain View',
        current: CurrentWeather(temp: 20),
      );
      var refreshing = false;
      var refreshes = 0;
      late StateSetter setHost;
      await tester.pumpWidget(
        l10nHost(
          StatefulBuilder(
            builder: (context, setState) {
              setHost = setState;
              return WeatherPanel(
                report: report,
                refreshing: refreshing,
                onRefresh: () => setState(() {
                  refreshes++;
                  refreshing = true;
                }),
                onToggleUnit: () {},
              );
            },
          ),
        ),
      );
      Focus.of(tester.element(find.byIcon(Icons.refresh))).requestFocus();
      await tester.pump();
      expect(_focusedTooltip(), 'Refresh');

      await enter(tester);
      expect(refreshes, 1);
      expect(_focusedTooltip(), isNot('Refresh'));

      setHost(() => refreshing = false);
      await tester.pump();
      await tester.pump();
      expect(_focusedTooltip(), 'Refresh');
      await enter(tester);
      expect(refreshes, 2);
    });

    testWidgets("Convert's Refresh rate", (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final fx = _HeldFx();
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          currencyCatalogProvider.overrideWith(_OfflineCurrencies.new),
          currencyControllerProvider.overrideWith(() => fx),
          fxHistoryControllerProvider.overrideWith(MockFxHistoryController.new),
        ],
      );
      addTearDown(container.dispose);
      await tester.runAsync(() async {
        container.read(convertPrefsProvider);
        await pumpEventQueue();
        await container
            .read(convertPrefsProvider.notifier)
            .update(
              (p) => p.copyWith(curFrom: 'EUR', curTo: 'USD', curAmount: '1'),
            );
      });
      await tester.pumpWidget(
        l10nProviderHost(container, const ConvertScreen()),
      );
      await tester.pumpAndSettle();
      Focus.of(tester.element(find.byIcon(Icons.refresh))).requestFocus();
      await tester.pump();
      expect(_focusedTooltip(), 'Refresh exchange rate');

      await enter(tester);
      expect(fx.refreshes, 1);
      expect(find.byIcon(Icons.refresh), findsNothing);

      fx.release();
      await tester.pump();
      await tester.pump();
      expect(_focusedTooltip(), 'Refresh exchange rate');
      await enter(tester);
      expect(fx.refreshes, 2);
      fx.release();
      await tester.pumpAndSettle();
    });
  });

  group('TOOLS-42 line 16: no listeners left behind', () {
    testWidgets('Lookup links: one recognizer per word, disposed with the '
        'text', (tester) async {
      final data = [for (var i = 0; i < 10; i++) '[[w$i]]'].join(' ');
      final (made, disposed) = await _allocations<TapGestureRecognizer>(
        () async {
          for (var i = 0; i < 20; i++) {
            await tester.pumpWidget(
              MaterialApp(
                home: Scaffold(
                  body: AppMarkdown(
                    data: '$data ${'.' * i}',
                    fontSize: 15,
                    onWordTap: (_) {},
                  ),
                ),
              ),
            );
          }
          await tester.pumpWidget(const SizedBox());
        },
      );
      expect(made, isNotEmpty);
      expect(made.difference(disposed), isEmpty);
      // 10 words over 20 rebuilds made 200 before; now one per word (the
      // selection area makes one more of its own).
      expect(made.length, lessThan(20));
    });

    testWidgets("Weather's loader disposes its curve", (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          weatherControllerProvider.overrideWith(_Loading.new),
        ],
      );
      addTearDown(container.dispose);
      final (made, disposed) = await _allocations<CurvedAnimation>(() async {
        await tester.pumpWidget(
          l10nProviderHost(container, const WeatherScreen()),
        );
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 900));
        }
        await tester.pumpWidget(const SizedBox());
      });
      expect(made, isNotEmpty);
      expect(made.difference(disposed), isEmpty);
    });
  });
}
