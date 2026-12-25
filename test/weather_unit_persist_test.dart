import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/features/weather/weather_settings.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  ProviderContainer makeContainer() => ProviderContainer(
    overrides: [settingsRepoProvider.overrideWithValue(SettingsRepo(db))],
  );

  test('a set unit is restored on a fresh launch (awaiting ready)', () async {
    // First launch: pick the OPPOSITE of the locale default so the assertion
    // can't pass by accident when default == target.
    final c1 = makeContainer();
    await c1.read(weatherUnitProvider.notifier).ready;
    final start = c1.read(weatherUnitProvider);
    final target = start == WeatherUnit.metric
        ? WeatherUnit.imperial
        : WeatherUnit.metric;
    await c1.read(weatherUnitProvider.notifier).set(target);
    c1.dispose();

    // Second launch: brand-new notifier against the SAME DB. Awaiting `ready`
    // (the exact guarantee the fetch path relies on) must yield the saved unit,
    // not the transient locale default that build() returns synchronously.
    final c2 = makeContainer();
    await c2.read(weatherUnitProvider.notifier).ready;
    expect(
      c2.read(weatherUnitProvider),
      target,
      reason: 'the persisted unit must be restored on restart',
    );
    c2.dispose();
  });

  test('toggle persists and round-trips through a fresh launch', () async {
    final c1 = makeContainer();
    await c1.read(weatherUnitProvider.notifier).ready;
    final start = c1.read(weatherUnitProvider);
    await c1.read(weatherUnitProvider.notifier).toggle();
    final toggled = c1.read(weatherUnitProvider);
    expect(toggled, isNot(start));
    c1.dispose();

    final c2 = makeContainer();
    await c2.read(weatherUnitProvider.notifier).ready;
    expect(
      c2.read(weatherUnitProvider),
      toggled,
      reason: 'toggled unit must survive restart',
    );
    c2.dispose();
  });

  test('ready completes even when nothing was ever persisted', () async {
    final c = makeContainer();
    await c.read(weatherUnitProvider.notifier).ready;
    // No stored value → stays at the locale default (one of the two units).
    expect(WeatherUnit.values.contains(c.read(weatherUnitProvider)), isTrue);
    c.dispose();
  });
}
