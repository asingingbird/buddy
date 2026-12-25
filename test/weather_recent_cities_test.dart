import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/weather/weather_location.dart';
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Recent cities must preserve everything that makes a place identifiable and
/// attributable: its county (two same-named places in one state are different
/// places) and its geocoder (so the report keeps crediting OpenStreetMap).
void main() {
  ProviderContainer harness() {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(c.dispose);
    return c;
  }

  /// A second container over the SAME database as [other] — an app restart, with
  /// storage intact but every provider rebuilt from scratch.
  ProviderContainer restartOf(ProviderContainer other) {
    final db = other.read(appDatabaseProvider);
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(c.dispose);
    return c;
  }

  const santaClara = GeoCity(
    lat: 37.3894,
    lon: -122.0832,
    name: 'Mountain View',
    county: 'Santa Clara',
    admin1: 'California',
    country: 'United States',
    countryCode: 'US',
    source: GeoSource.photon,
  );

  // Same name, same state, DIFFERENT county — a genuinely different place.
  const contraCosta = GeoCity(
    lat: 37.9722,
    lon: -122.0713,
    name: 'Mountain View',
    county: 'Contra Costa',
    admin1: 'California',
    country: 'United States',
    countryCode: 'US',
    source: GeoSource.photon,
  );

  test(
    'two same-named places in one state are kept as separate recents',
    () async {
      final c = harness();
      final notifier = c.read(recentCitiesProvider.notifier);

      await notifier.record(santaClara);
      await notifier.record(contraCosta);

      final recents = c.read(recentCitiesProvider);
      expect(
        recents.length,
        2,
        reason: 'the county distinguishes them; one must not evict the other',
      );
      expect(
        recents.map((r) => r.county),
        containsAll(['Santa Clara', 'Contra Costa']),
      );
    },
  );

  test(
    're-recording the SAME place still refreshes rather than duplicates',
    () async {
      final c = harness();
      final notifier = c.read(recentCitiesProvider.notifier);

      await notifier.record(santaClara);
      // Same place, refined coordinates.
      await notifier.record(
        const GeoCity(
          lat: 37.39,
          lon: -122.08,
          name: 'Mountain View',
          county: 'Santa Clara',
          admin1: 'California',
          countryCode: 'US',
          source: GeoSource.photon,
        ),
      );

      final recents = c.read(recentCitiesProvider);
      expect(recents.length, 1);
      expect(recents.single.lat, closeTo(37.39, 0.001));
    },
  );

  test('a recorded place keeps its geocoder credit across a reload', () async {
    final c = harness();
    await c.read(recentCitiesProvider.notifier).record(santaClara);

    // Re-read the persisted payload through a fresh container, as a cold start
    // would.
    final raw = await c
        .read(settingsRepoProvider)
        .getString('weather.recentCities');
    expect(raw, isNotNull);
    expect(raw, contains('photon'));
    expect(raw, contains('Santa Clara'));
  });

  test(
    'recording without waiting for the persisted load keeps the entry',
    () async {
      final c = harness();

      // record() without letting build()'s load settle. `record` awaits `ready`,
      // so state must not be overwritten by the load afterwards.
      await c.read(recentCitiesProvider.notifier).record(santaClara);
      await Future<void>.delayed(const Duration(milliseconds: 250));

      expect(c.read(recentCitiesProvider).length, 1);
      expect(c.read(recentCitiesProvider).single.county, 'Santa Clara');
    },
  );

  test('a restart record MERGES with already-persisted recents rather than '
      'replacing or being replaced', () async {
    // Seed storage FIRST, through its own container, so the payload exists
    // before the notifier under test is ever built.
    final seed = harness();
    await seed.read(recentCitiesProvider.notifier).record(contraCosta);
    final raw = await seed
        .read(settingsRepoProvider)
        .getString('weather.recentCities');
    expect(raw, isNotNull);

    // A fresh container over the SAME database, as an app restart would be.
    final restarted = restartOf(seed);
    await restarted
        .read(settingsRepoProvider)
        .setString('weather.recentCities', raw!);

    // First touch of the provider triggers build()'s async load; record without
    // waiting for it. Then let everything settle before asserting, so a lost
    // write shows up rather than hiding behind timing.
    await restarted.read(recentCitiesProvider.notifier).record(santaClara);
    await Future<void>.delayed(const Duration(milliseconds: 250));

    final recents = restarted.read(recentCitiesProvider);
    expect(
      recents.length,
      2,
      reason: 'the persisted recent and the new one must both survive',
    );
    expect(
      recents.map((r) => r.county),
      containsAll(['Santa Clara', 'Contra Costa']),
    );
  });
}
