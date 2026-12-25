import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/weather/weather_location.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Pinning belongs to the Recently used places: pinned places come first, in
/// pin order, and the cap never pushes them out.
void main() {
  ProviderContainer harness([AppDatabase? shared]) {
    final db = shared ?? AppDatabase(NativeDatabase.memory());
    if (shared == null) addTearDown(db.close);
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        appLocalizationsProvider.overrideWithValue(AppLocalizationsEn()),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  GeoCity place(String name) =>
      GeoCity(lat: 1, lon: 1, name: name, country: 'X', countryCode: 'XX');

  Future<RecentCitiesNotifier> recorded(
    ProviderContainer c,
    List<String> oldestFirst,
  ) async {
    final n = c.read(recentCitiesProvider.notifier);
    c.read(recentCitiesProvider);
    await n.ready;
    for (final name in oldestFirst) {
      await n.record(place(name));
    }
    return n;
  }

  List<String> names(ProviderContainer c) => [
    for (final p in c.read(recentCitiesProvider)) p.name,
  ];

  test('a pinned place moves to the front and stays there', () async {
    final c = harness();
    final n = await recorded(c, ['A', 'B', 'C']); // shown C, B, A

    await n.togglePin(place('A'));
    expect(names(c), ['A', 'C', 'B']);
    expect(n.isPinned(place('A')), isTrue);

    await n.record(place('D'));
    expect(names(c), ['A', 'D', 'C', 'B']);
  });

  test('pins keep pin order; unpinning makes a place the newest', () async {
    final c = harness();
    final n = await recorded(c, ['A', 'B', 'C']);
    await n.togglePin(place('B'));
    await n.togglePin(place('A'));
    expect(names(c), ['B', 'A', 'C']);

    await n.togglePin(place('B'));
    expect(names(c), ['A', 'B', 'C']);
    expect(n.isPinned(place('B')), isFalse);
  });

  test('the cap drops unpinned places, never pinned ones', () async {
    final c = harness();
    final n = await recorded(c, ['A', 'B']);
    await n.togglePin(place('A'));
    for (final name in ['C', 'D', 'E', 'F', 'G', 'H']) {
      await n.record(place(name));
    }
    expect(names(c), ['A', 'H', 'G', 'F', 'E', 'D']);
  });

  test('viewing a pinned place keeps its pinned slot', () async {
    final c = harness();
    final n = await recorded(c, ['A', 'B', 'C']);
    await n.togglePin(place('A'));
    await n.togglePin(place('B'));

    await n.record(place('B'));
    expect(names(c), ['A', 'B', 'C']);
  });

  test(
    'REG168 lookup of removed pinned city stays unpinned after restart',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final c = harness(db);
      final n = await recorded(c, ['A', 'B']);
      await n.togglePin(place('A'));
      await n.remove(place('A'));
      final notifications = c.read(notificationServiceProvider.notifier);
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (notifications.pendingToast == null &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final toast = notifications.pendingToast!;
      await n.record(place('A'));

      toast.complete(ToastDismissReason.dismissed);
      await toast.closed;
      // The stale toast must settle without reinstating the old pin.
      await pumpEventQueue();
      expect(n.isPinned(place('A')), isFalse);
      expect(names(c), ['A', 'B']);
      final restarted = harness(db);
      final loaded = restarted.read(recentCitiesProvider.notifier);
      await loaded.ready;
      expect(names(restarted), ['A', 'B']);
      expect(loaded.isPinned(place('A')), isFalse);
    },
  );

  for (final undo in [true, false]) {
    test('REG189 an Unpin settles by its toast after the city is looked up, '
        'undo=$undo', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final c = harness(db);
      final n = await recorded(c, ['A', 'B']);
      await n.togglePin(place('A'));
      await n.togglePin(place('A'));
      final notifications = c.read(notificationServiceProvider.notifier);
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (notifications.pendingToast == null &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final toast = notifications.pendingToast!;
      expect(n.isPinned(place('A')), isFalse);
      // Tapping the name looks the city up again, which records it.
      await n.record(place('A'));

      if (undo) toast.action!.onPressed();
      toast.complete(
        undo ? ToastDismissReason.action : ToastDismissReason.dismissed,
      );
      await toast.closed;
      await pumpEventQueue();
      expect(n.isPinned(place('A')), undo);
      final restarted = harness(db);
      final loaded = restarted.read(recentCitiesProvider.notifier);
      await loaded.ready;
      expect(loaded.isPinned(place('A')), undo);
    });
  }

  test('pins survive a restart', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final first = harness(db);
    final n = await recorded(first, ['A', 'B', 'C']);
    await n.togglePin(place('B'));

    final restarted = harness(db);
    restarted.read(recentCitiesProvider);
    await restarted.read(recentCitiesProvider.notifier).ready;

    expect(names(restarted), ['B', 'C', 'A']);
    expect(
      restarted.read(recentCitiesProvider.notifier).isPinned(place('B')),
      isTrue,
    );
  });

  test('a saved country city from an older build loads, its pin ignored', () {
    final chip = CityChip.fromJson({
      'city': 'Tokyo',
      'country': 'Japan',
      'pinned': true,
    })!;
    expect(chip.toJson(), {'city': 'Tokyo', 'country': 'Japan'});
  });
}
