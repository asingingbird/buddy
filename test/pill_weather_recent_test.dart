import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/weather/weather_location.dart';
import 'package:buddy/features/weather/weather_screen.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/weather/recent_city_retention.dart';
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:buddy/ui/widgets/pill_list_editor.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

/// Weather's Recently used in the shared pill editor (owner, 2026-11-20):
/// plain pills, highlighted whole under the mouse, a pinned one marked in its
/// corner; the card's pencil opens "Edit recently used", where a place is
/// reordered, pinned and removed.
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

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

  GeoCity place(String name, {String? admin1, String country = 'Germany'}) =>
      GeoCity(
        lat: name.length.toDouble(),
        lon: 1,
        name: name,
        admin1: admin1,
        country: country,
        countryCode: country.substring(0, 2).toUpperCase(),
      );

  test('a reorder is kept, the pinned first, after a restart', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final c = containerFor(db);
    final n = c.read(recentCitiesProvider.notifier);
    c.read(recentCitiesProvider);
    await n.ready;
    for (final name in ['A', 'B', 'C', 'D']) {
      await n.record(place(name));
    }
    await n.togglePin(place('C'));
    await n.togglePin(place('A'));
    List<String> names(ProviderContainer c) => [
      for (final p in c.read(recentCitiesProvider)) p.name,
    ];
    expect(names(c), ['C', 'A', 'D', 'B']);
    String key(String name) => recentCityIdentity(place(name));
    await n.reorder([key('A'), key('C'), key('B'), key('D')]);
    expect(names(c), ['A', 'C', 'B', 'D']);
    expect(n.isPinned(place('A')), isTrue);
    final restarted = containerFor(db);
    restarted.read(recentCitiesProvider);
    await restarted.read(recentCitiesProvider.notifier).ready;
    expect(names(restarted), ['A', 'C', 'B', 'D']);
    expect(
      restarted.read(recentCitiesProvider.notifier).isPinned(place('C')),
      isTrue,
    );
  });

  // TOOLS-48 line 1: the Undo of a removal put the place back where it was,
  // without arranging the list again.
  group('the Undo of a removal arranges the list again', () {
    Future<(ProviderContainer, RecentCitiesNotifier)> open(
      List<String> names,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final c = containerFor(db);
      c.read(notificationServiceProvider);
      final n = c.read(recentCitiesProvider.notifier);
      c.read(recentCitiesProvider);
      await n.ready;
      for (final name in names.reversed) {
        await n.record(place(name));
      }
      return (c, n);
    }

    void undo(NotificationToast toast) {
      toast.action!.onPressed();
      toast.complete(ToastDismissReason.action);
    }

    test('a place pinned while Removed shows stays before the one put '
        'back', () async {
      final (c, n) = await open(['A', 'B', 'C']);
      await n.togglePin(place('A'));
      await n.remove(place('B'));
      await pumpEventQueue();
      final toast = c.read(notificationServiceProvider.notifier).pendingToast!;
      await n.togglePin(place('C'));
      undo(toast);
      await pumpEventQueue();
      expect(
        [
          for (final p in c.read(recentCitiesProvider))
            '${p.name}${n.isPinned(p) ? '*' : ''}',
        ],
        ['A*', 'C*', 'B'],
      );
    });

    test(
      'a place looked up while Removed shows keeps the cap of six',
      () async {
        final (c, n) = await open(['A', 'B', 'C', 'D', 'E', 'F']);
        await n.remove(place('C'));
        await pumpEventQueue();
        final toast = c
            .read(notificationServiceProvider.notifier)
            .pendingToast!;
        await n.record(place('G'));
        undo(toast);
        await pumpEventQueue();
        expect(
          [for (final p in c.read(recentCitiesProvider)) p.name],
          ['G', 'A', 'B', 'C', 'D', 'E'],
        );
      },
    );
  });

  group('the card', () {
    Future<ProviderContainer> pumpWeather(
      WidgetTester tester, {
      required List<GeoCity> newestFirst,
      List<GeoCity> pinned = const [],
    }) async {
      tester.view.physicalSize = const Size(411, 914);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final c = containerFor(db);
      final n = c.read(recentCitiesProvider.notifier);
      c.read(recentCitiesProvider);
      await n.ready;
      for (final p in newestFirst.reversed) {
        await n.record(p);
      }
      for (final p in pinned) {
        await n.togglePin(p);
      }
      await c.read(settingsRepoProvider).setString('weather.savedCities', '[]');
      await tester.pumpWidget(l10nProviderHost(c, const WeatherScreen()));
      await tester.pumpAndSettle();
      return c;
    }

    final chips = find.byWidgetPredicate(
      (w) => w.runtimeType.toString() == '_RecentChip',
    );
    Finder chip(String name) =>
        find.ancestor(of: find.text(name), matching: chips);

    /// The pinned mark the chip paints over itself, if any.
    PinMarkPainter? markOf(WidgetTester tester, String name) {
      for (final paint in tester.widgetList<CustomPaint>(
        find.descendant(of: chip(name), matching: find.byType(CustomPaint)),
      )) {
        if (paint.foregroundPainter case final PinMarkPainter mark) return mark;
      }
      return null;
    }

    testWidgets('plain pills: no buttons in them, the pinned one marked and '
        'read as Pinned', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpWeather(
        tester,
        newestFirst: [place('Berlin'), place('Hamburg')],
        pinned: [place('Hamburg')],
      );
      expect(chips, findsNWidgets(2));
      expect(
        find.descendant(of: chips, matching: find.byType(IconButton)),
        findsNothing,
      );
      expect(
        tester.getTopLeft(chip('Hamburg')).dx,
        lessThan(tester.getTopLeft(chip('Berlin')).dx),
      );
      expect(markOf(tester, 'Hamburg'), isNotNull);
      expect(markOf(tester, 'Berlin'), isNull);
      SemanticsData spoken(String name) => tester
          .getSemantics(
            find
                .ancestor(of: find.text(name), matching: find.byType(Semantics))
                .first,
          )
          .getSemanticsData();
      expect(spoken('Hamburg').value, 'Pinned');
      expect(spoken('Berlin').value, isEmpty);
      expect(findTooltip('Edit recently used'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('the mouse over a pill highlights the whole pill', (
      tester,
    ) async {
      await pumpWeather(tester, newestFirst: [place('Berlin')]);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.text('Berlin')));
      await tester.pumpAndSettle();
      final outline = tester.getRect(
        find.descendant(
          of: chip('Berlin'),
          matching: find.byWidgetPredicate(
            (w) => w is Material && w.shape is RoundedRectangleBorder,
          ),
        ),
      );
      expect(
        Material.of(tester.element(find.text('Berlin'))),
        paints..rrect(
          rrect: RRect.fromLTRBR(
            0,
            0,
            outline.width,
            outline.height,
            const Radius.circular(10),
          ),
        ),
      );
    });

    testWidgets('the pencil opens "Edit recently used", as tall as the model '
        'picker: pinning there moves and marks the pill; unpinning says '
        'Unpinned with Undo', (tester) async {
      await pumpWeather(
        tester,
        newestFirst: [
          place('Berlin'),
          place('Paris', admin1: 'Texas', country: 'United States'),
        ],
      );
      await tester.tap(findTooltip('Edit recently used'));
      await tester.pumpAndSettle();
      expect(find.text('Edit recently used'), findsOneWidget);
      expect(
        tester.getRect(find.byType(AppPickerSheet)).height,
        closeTo(914 * AppPickerSheet.standardHeightFraction, 1),
      );
      final editor = tester.widget<PillListEditor>(find.byType(PillListEditor));
      // Where a place is tells two of one name apart.
      expect(editor.items.last.tooltip, 'Paris, Texas, United States');
      expect(editor.items.first.tooltip, 'Berlin, Germany');

      await tester.tap(findTooltip('Pin Paris'));
      await tester.pumpAndSettle();
      expect(findTooltip('Unpin Paris'), findsOneWidget);
      await tester.tap(findTooltip('Unpin Paris'));
      await tester.pumpAndSettle();
      expect(find.text('Unpinned'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(findTooltip('Unpin Paris'), findsOneWidget);
      Navigator.of(tester.element(find.byType(PillListEditor))).pop();
      await tester.pumpAndSettle();
      expect(markOf(tester, 'Paris'), isNotNull);
      expect(
        tester.getTopLeft(chip('Paris')).dx,
        lessThan(tester.getTopLeft(chip('Berlin')).dx),
      );
    });

    testWidgets('removing the last place closes the sheet and the card hides; '
        'Undo brings it back', (tester) async {
      await pumpWeather(tester, newestFirst: [place('Berlin')]);
      await tester.tap(findTooltip('Edit recently used'));
      await tester.pumpAndSettle();
      await tester.tap(findTooltip('Remove Berlin'));
      await tester.pumpAndSettle();
      expect(find.byType(PillListEditor), findsNothing);
      expect(chips, findsNothing);
      expect(find.text('Removed'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(chip('Berlin'), findsOneWidget);
    });
  });
}
