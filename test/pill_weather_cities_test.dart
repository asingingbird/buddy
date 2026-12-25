import 'dart:convert';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/weather/weather_location.dart';
import 'package:buddy/features/weather/weather_screen.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:buddy/ui/widgets/pill_list_editor.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

/// A country card's cities in the shared pill editor (owner, 2026-11-20):
/// pinned cities come first in their card, marked in their corner; the
/// card's pencil opens "Edit {country}", where a city is reordered, pinned,
/// removed and added. An unpin says Unpinned with Undo (REG-156).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  ProviderContainer containerFor(AppDatabase db) {
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        appLocalizationsProvider.overrideWithValue(AppLocalizationsEn()),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  const us = 'United States';
  String saved(List<String> cities, {List<String> pinned = const []}) =>
      jsonEncode([
        for (final city in cities)
          {'city': city, 'country': us, if (pinned.contains(city)) 'pin': true},
      ]);

  group('the saved cities', () {
    late AppDatabase db;
    late ProviderContainer c;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      c = containerFor(db);
      c.read(notificationServiceProvider);
    });
    tearDown(() => db.close());

    Future<SavedCitiesNotifier> load(String json) async {
      await c.read(settingsRepoProvider).setString('weather.savedCities', json);
      c.read(savedCitiesProvider);
      final n = c.read(savedCitiesProvider.notifier);
      await n.ready;
      return n;
    }

    List<String> order() => [
      for (final chip in c.read(savedCitiesProvider))
        if (chip.country == us) chip.city,
    ];
    CityChip chip(String city) =>
        c.read(savedCitiesProvider).firstWhere((x) => x.city == city);

    test('a pin is saved under its own key; the one an October build left '
        'stays ignored', () {
      const tokyo = CityChip(city: 'Tokyo', country: 'Japan', pinned: true);
      expect(tokyo.toJson(), {
        'city': 'Tokyo',
        'country': 'Japan',
        'pin': true,
      });
      expect(CityChip.fromJson(tokyo.toJson())!.pinned, isTrue);
      expect(
        CityChip.fromJson({
          'city': 'Tokyo',
          'country': 'Japan',
          'pinned': true,
        })!.pinned,
        isFalse,
      );
      // One saved city whatever its pin.
      expect(tokyo, const CityChip(city: 'Tokyo', country: 'Japan'));
    });

    test(
      'pinning puts a city after the pinned ones; unpinning puts it '
      'first among the others, with Unpinned, and Undo puts it back',
      () async {
        final n = await load(saved(['A', 'B', 'C', 'D']));
        await n.togglePin(chip('C'));
        await n.togglePin(chip('A'));
        expect(order(), ['C', 'A', 'B', 'D']);
        expect(chip('C').pinned, isTrue);

        await n.togglePin(chip('C'));
        expect(order(), ['A', 'C', 'B', 'D']);
        expect(chip('C').pinned, isFalse);
        await pumpEventQueue();
        final toast = c
            .read(notificationServiceProvider.notifier)
            .pendingToast!;
        expect(toast.notice.message, 'Unpinned');
        expect(toast.action!.label, 'Undo');
        toast.action!.onPressed();
        toast.complete(ToastDismissReason.action);
        await pumpEventQueue();
        expect(order(), ['C', 'A', 'B', 'D']);
        expect(chip('C').pinned, isTrue);

        // Kept, pins and all, after a restart.
        await pumpEventQueue();
        final restarted = containerFor(db);
        restarted.read(savedCitiesProvider);
        await restarted.read(savedCitiesProvider.notifier).ready;
        expect(
          [
            for (final x in restarted.read(savedCitiesProvider))
              if (x.country == us) '${x.city}${x.pinned ? '*' : ''}',
          ],
          ['C*', 'A*', 'B', 'D'],
        );
      },
    );

    test('REG-309 line 6: Undo of an unpin keeps the pinned first when a city '
        'was pinned while the toast showed', () async {
      final n = await load(saved(['A', 'B', 'C'], pinned: ['A']));
      await n.togglePin(chip('A'));
      await pumpEventQueue();
      final toast = c.read(notificationServiceProvider.notifier).pendingToast!;
      await n.togglePin(chip('C'));
      expect(order(), ['C', 'A', 'B']);
      toast.action!.onPressed();
      toast.complete(ToastDismissReason.action);
      await pumpEventQueue();
      // A back pinned in its place among the pinned, C pinned after it,
      // the unpinned last, as the card and its Edit sheet both show.
      expect(
        [
          for (final x in c.read(savedCitiesProvider))
            if (x.country == us) '${x.city}${x.pinned ? '*' : ''}',
        ],
        ['A*', 'C*', 'B'],
      );
    });

    test('TOOLS-48 line 1: Undo of a removal keeps the pinned first when a '
        'city was pinned while the toast showed', () async {
      final n = await load(saved(['A', 'B', 'C'], pinned: ['A']));
      await n.remove(chip('B'));
      await pumpEventQueue();
      final toast = c.read(notificationServiceProvider.notifier).pendingToast!;
      await n.togglePin(chip('C'));
      toast.action!.onPressed();
      toast.complete(ToastDismissReason.action);
      await pumpEventQueue();
      expect(
        [
          for (final x in c.read(savedCitiesProvider))
            if (x.country == us) '${x.city}${x.pinned ? '*' : ''}',
        ],
        ['A*', 'C*', 'B'],
      );
    });

    test(
      'the pinned stay first, whatever order is asked for or stored',
      () async {
        final n = await load(saved(['A', 'B', 'C'], pinned: ['C']));
        expect(order(), ['C', 'A', 'B']);
        await n.reorderCitiesInCountry(us, ['A', 'C', 'B']);
        expect(order(), ['C', 'A', 'B']);
        await n.reorderCitiesInCountry(us, ['B', 'A', 'C']);
        expect(order(), ['C', 'B', 'A']);
      },
    );

    test('a built-in city keeps its pin when its coordinates are repaired, '
        'and a city keeps it when its place is remembered', () async {
      final n = await load(
        jsonEncode([
          {
            'city': 'New York',
            'country': us,
            'lat': 1,
            'lon': 1,
            'countryCode': 'US',
            'pin': true,
          },
          {'city': 'Springfield', 'country': us, 'pin': true},
        ]),
      );
      expect(chip('New York').pinned, isTrue);
      expect(chip('New York').lat, isNot(1));
      await n.remember(
        chip('Springfield'),
        const GeoCity(
          lat: 39.8,
          lon: -89.6,
          name: 'Springfield',
          country: us,
          countryCode: 'US',
        ),
      );
      expect(chip('Springfield').lat, 39.8);
      expect(chip('Springfield').pinned, isTrue);
    });
  });

  group('the card and its sheet', () {
    setUpAll(() => loadRealFonts(materialIcons: true));

    Future<ProviderContainer> pumpWeather(
      WidgetTester tester,
      String json,
    ) async {
      tester.view.physicalSize = const Size(411, 914);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final c = containerFor(db);
      await c.read(settingsRepoProvider).setString('weather.savedCities', json);
      await tester.pumpWidget(l10nProviderHost(c, const WeatherScreen()));
      await tester.pumpAndSettle();
      return c;
    }

    final pills = find.byWidgetPredicate(
      (w) => w.runtimeType.toString() == '_CityChipButton',
    );
    Finder pill(String city) =>
        find.ancestor(of: find.text(city), matching: pills);
    bool marked(WidgetTester tester, String city) => tester
        .widgetList<CustomPaint>(
          find.descendant(of: pill(city), matching: find.byType(CustomPaint)),
        )
        .any((p) => p.foregroundPainter is PinMarkPainter);

    testWidgets('a pinned city comes first in its card, marked and read as '
        'Pinned; pinning in the sheet moves and marks it', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpWeather(
        tester,
        saved(['Austin', 'Boston', 'Chicago'], pinned: ['Chicago']),
      );
      // Saved pinned first, as the editor keeps them.
      expect(
        tester.getTopLeft(pill('Chicago')).dx,
        lessThanOrEqualTo(tester.getTopLeft(pill('Austin')).dx),
      );
      expect(marked(tester, 'Chicago'), isTrue);
      expect(marked(tester, 'Austin'), isFalse);
      expect(
        tester
            .getSemantics(
              find
                  .descendant(
                    of: pill('Chicago'),
                    matching: find.byType(Semantics),
                  )
                  .first,
            )
            .getSemanticsData()
            .value,
        'Pinned',
      );

      await tester.tap(findTooltip('Edit cities in United States'));
      await tester.pumpAndSettle();
      expect(find.text('Edit United States'), findsOneWidget);
      expect(
        find.text('Drag to reorder. Pinned items stay first.'),
        findsOneWidget,
      );
      expect(
        tester.getRect(find.byType(AppPickerSheet)).height,
        closeTo(914 * AppPickerSheet.standardHeightFraction, 1),
      );
      expect(find.text('Add city to United States'), findsOneWidget);
      final editor = tester.widget<PillListEditor>(find.byType(PillListEditor));
      expect(
        [for (final i in editor.items) i.label],
        ['Chicago', 'Austin', 'Boston'],
      );
      await tester.tap(findTooltip('Pin Boston'));
      await tester.pumpAndSettle();
      Navigator.of(tester.element(find.byType(PillListEditor))).pop();
      await tester.pumpAndSettle();
      expect(marked(tester, 'Boston'), isTrue);
      final order = [
        for (final city in ['Chicago', 'Boston', 'Austin'])
          tester.getTopLeft(pill(city)),
      ];
      // Reading order: Chicago, Boston, then Austin.
      expect(
        order.indexed.every(
          (e) =>
              e.$1 == 0 ||
              (order[e.$1 - 1].dy < e.$2.dy ||
                  (order[e.$1 - 1].dy == e.$2.dy &&
                      order[e.$1 - 1].dx < e.$2.dx)),
        ),
        isTrue,
        reason: '$order',
      );
      semantics.dispose();
    });
  });
}
