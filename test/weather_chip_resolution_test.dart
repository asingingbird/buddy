import 'dart:async';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/weather/weather_location.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/features/weather/weather_screen.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/weather/photon_geocoder.dart';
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
import 'support/tooltip_finder.dart';
import 'support/weather_reports.dart';

const _texas = GeoCity(
  name: 'Paris',
  country: 'United States',
  countryCode: 'US',
  admin1: 'Texas',
  lat: 33.6609,
  lon: -95.5555,
);
const _france = GeoCity(
  name: 'Paris',
  country: 'France',
  countryCode: 'FR',
  lat: 48.8566,
  lon: 2.3522,
);

class _Geocoder extends PhotonGeocoder {
  _Geocoder() : super(Dio());
  @override
  Future<List<GeoCity>> searchCities(
    String city, {
    int count = 8,
    LlmCancelToken? cancel,
  }) async => [_france, _texas];
}

class _Forecast extends OpenMeteoClient {
  _Forecast() : super(Dio());
  final places = <GeoCity>[];
  @override
  Future<WeatherReports?> fetchReports(
    GeoCity place, {
    LlmCancelToken? cancel,
  }) async {
    places.add(place);
    return bothUnits((unit) => WeatherReport(city: place.label, unit: unit));
  }
}

void main() {
  testWidgets('search and Recently used never rewrite the France Paris chip', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final forecast = _Forecast();
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(MemoryKeyStore.of(db)),
        photonGeocoderProvider.overrideWithValue(_Geocoder()),
        openMeteoClientProvider.overrideWithValue(forecast),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    await c.read(savedCitiesProvider.notifier).ready;
    final original = c
        .read(savedCitiesProvider)
        .singleWhere(
          (chip) => chip.city == 'Paris' && chip.country == 'France',
        );
    await c.read(savedCitiesProvider.notifier).setCountryOrder(['France']);
    await tester.pumpWidget(l10nProviderHost(c, const WeatherScreen()));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Paris');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Texas, United States'));
    await tester.pumpAndSettle();
    expect(forecast.places.last.lon, _texas.lon);
    void unchanged() {
      final paris = c
          .read(savedCitiesProvider)
          .singleWhere(
            (chip) => chip.city == 'Paris' && chip.country == 'France',
          );
      expect(paris.lat, original.lat);
      expect(paris.lon, original.lon);
      expect(paris.countryCode, original.countryCode);
    }

    unchanged();
    await tester.enterText(find.byType(TextField).first, '');
    await tester.pumpAndSettle();
    // The first Paris label belongs to Recently used, above the country grid.
    await tester.tap(find.text('Paris').first);
    await tester.pumpAndSettle();
    unchanged();
    await tester.enterText(find.byType(TextField).first, '');
    await tester.pumpAndSettle();
    final parisChip = find.text('Paris').last;
    await tester.ensureVisible(parisChip);
    await tester.tap(parisChip);
    await tester.pumpAndSettle();
    expect(forecast.places.last.lat, original.lat);
    expect(forecast.places.last.lon, original.lon);
  });

  test(
    'remember binds only the unresolved originating city and country',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(MemoryKeyStore.of(db)),
        ],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      final ctl = c.read(savedCitiesProvider.notifier);
      await ctl.ready;
      await ctl.add('Paris', 'United States');
      const custom = CityChip(city: 'Paris', country: 'United States');
      final france = c
          .read(savedCitiesProvider)
          .singleWhere(
            (chip) => chip.city == 'Paris' && chip.country == 'France',
          );
      await ctl.remember(custom, _france);
      expect(
        c.read(savedCitiesProvider).singleWhere((chip) => chip == custom).place,
        isNull,
      );
      await ctl.remember(custom, _texas);
      final resolved = c
          .read(savedCitiesProvider)
          .singleWhere((chip) => chip == custom);
      expect(resolved.lat, _texas.lat);
      expect(resolved.country, 'United States');
      expect(
        c.read(savedCitiesProvider).singleWhere((chip) => chip == france).lat,
        france.lat,
      );
      await ctl.remember(custom, _france);
      expect(
        c.read(savedCitiesProvider).singleWhere((chip) => chip == custom).lon,
        _texas.lon,
      );
    },
  );

  for (final country in ['Italy', '意大利', 'Holiday destinations']) {
    test(
      'custom $country learns explicitly selected native-label place',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            secureKeyStoreProvider.overrideWithValue(MemoryKeyStore.of(db)),
          ],
        );
        addTearDown(() async {
          c.dispose();
          await db.close();
        });
        final ctl = c.read(savedCitiesProvider.notifier);
        await ctl.add('Rome', country);
        final origin = CityChip(city: 'Rome', country: country);
        await ctl.remember(
          origin,
          const GeoCity(
            name: 'Roma',
            country: 'Italia',
            countryCode: 'IT',
            lat: 41.9,
            lon: 12.5,
          ),
        );
        final saved = c
            .read(savedCitiesProvider)
            .singleWhere((chip) => chip == origin);
        expect(saved.lat, 41.9);
        expect(saved.countryCode, 'IT');
        expect(saved.country, country);
      },
    );
  }

  testWidgets(
    'Clear forgets originating chip before selecting a recent place',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final geocoder = _HeldGeocoder();
      final forecast = _Forecast();
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(MemoryKeyStore.of(db)),
          photonGeocoderProvider.overrideWithValue(geocoder),
          openMeteoClientProvider.overrideWithValue(forecast),
        ],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      final cities = c.read(savedCitiesProvider.notifier);
      await cities.add('Lyon', 'France');
      await cities.setCountryOrder(['France']);
      await c.read(recentCitiesProvider.notifier).record(_france);
      await tester.pumpWidget(l10nProviderHost(c, const WeatherScreen()));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Lyon'));
      await tester.tap(find.text('Lyon'));
      await tester.pump();
      await tester.runAsync(pumpEventQueue);
      await tester.pump();
      expect(find.byType(CircleStopButton), findsNothing);
      await tester.tap(findTooltip('Clear'));
      expect(geocoder.cancel!.isCancelled, isTrue);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paris').first);
      await tester.pumpAndSettle();
      final origin = c
          .read(savedCitiesProvider)
          .singleWhere((chip) => chip.city == 'Lyon');
      expect(origin.place, isNull);
      geocoder.result.complete([_france]);
      await tester.pumpAndSettle();
      expect(forecast.places, [_france]);
      expect(
        c
            .read(savedCitiesProvider)
            .singleWhere((chip) => chip.city == 'Lyon')
            .place,
        isNull,
      );
    },
  );

  testWidgets('a chip picked on a reopened page learns the place', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final forecast = _Forecast();
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(MemoryKeyStore.of(db)),
        photonGeocoderProvider.overrideWithValue(_Geocoder()),
        openMeteoClientProvider.overrideWithValue(forecast),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    final cities = c.read(savedCitiesProvider.notifier);
    await cities.add('Springfield', 'United States');
    await cities.setCountryOrder(['United States']);
    await tester.pumpWidget(l10nProviderHost(c, const WeatherScreen()));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Springfield'));
    await tester.tap(find.text('Springfield'));
    await tester.pumpAndSettle();
    expect(find.text('Texas, United States'), findsOneWidget);
    // A Weather page pushed over Tools is disposed when left while the
    // candidates show; they stay in the controller for the reopened page.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(l10nProviderHost(c, const WeatherScreen()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Texas, United States'));
    await tester.pumpAndSettle();
    expect(forecast.places.last.lon, _texas.lon);
    final chip = c
        .read(savedCitiesProvider)
        .singleWhere((chip) => chip.city == 'Springfield');
    expect(chip.lat, _texas.lat, reason: 'the next tap goes straight there');
    expect(chip.lon, _texas.lon);
  });

  // TOOLS-48 line 6: Retry searched without the chip, so the place picked
  // was not saved to it and its next tap asked again.
  testWidgets('a chip picked after Retry of a failed search learns the '
      'place', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final geocoder = _FlakyGeocoder();
    final forecast = _FlakyForecast(geocoder);
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(MemoryKeyStore.of(db)),
        photonGeocoderProvider.overrideWithValue(geocoder),
        openMeteoClientProvider.overrideWithValue(forecast),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    final cities = c.read(savedCitiesProvider.notifier);
    await cities.add('Springfield', 'United States');
    await cities.setCountryOrder(['United States']);
    await tester.pumpWidget(l10nProviderHost(c, const WeatherScreen()));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Springfield'));
    await tester.tap(find.text('Springfield'));
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsOneWidget);
    geocoder.fail = false;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Texas, United States'));
    await tester.pumpAndSettle();
    expect(forecast.places.last.lon, _texas.lon);
    final chip = c
        .read(savedCitiesProvider)
        .singleWhere((chip) => chip.city == 'Springfield');
    expect(chip.lat, _texas.lat, reason: 'the next tap goes straight there');
    expect(chip.lon, _texas.lon);
  });
}

/// Fails while [fail] is set, as the network down; then finds both places.
class _FlakyGeocoder extends PhotonGeocoder {
  _FlakyGeocoder() : super(Dio());
  bool fail = true;
  @override
  Future<List<GeoCity>> searchCities(
    String city, {
    int count = 8,
    LlmCancelToken? cancel,
  }) async {
    if (fail) throw ToolServiceFailure(Exception('offline'));
    return [_france, _texas];
  }
}

/// Open-Meteo's search, the fallback, down with [geocoder].
class _FlakyForecast extends _Forecast {
  _FlakyForecast(this.geocoder);
  final _FlakyGeocoder geocoder;
  @override
  Future<List<GeoCity>> searchCities(
    String city, {
    int count = 8,
    LlmCancelToken? cancel,
  }) async {
    if (geocoder.fail) throw ToolServiceFailure(Exception('offline'));
    return const [];
  }
}

class _HeldGeocoder extends PhotonGeocoder {
  _HeldGeocoder() : super(Dio());
  final result = Completer<List<GeoCity>>();
  LlmCancelToken? cancel;
  @override
  Future<List<GeoCity>> searchCities(
    String city, {
    int count = 8,
    LlmCancelToken? cancel,
  }) {
    this.cancel = cancel;
    return result.future;
  }
}
