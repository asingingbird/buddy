import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/weather/weather_location.dart';
import 'package:buddy/features/weather/weather_screen.dart';
import 'package:drift/native.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/semantics_stops.dart';
import 'support/tooltip_finder.dart';

/// Weather › Edit cities, as a screen reader moves a city pill: the sheet's
/// ReorderableGridView handed "Move down" `index + 2` and "Move to the end"
/// the item count, meant for an insert-before `onReorder`, to the sheet's
/// final-index reorder, so a city jumped two places or the move threw a
/// RangeError and nothing moved.
void main() {
  testWidgets('a city pill is one stop whose moves go where they say', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(c.dispose);
    await c
        .read(settingsRepoProvider)
        .setString(
          'weather.savedCities',
          '[{"city":"New York","country":"United States"},'
              '{"city":"Chicago","country":"United States"},'
              '{"city":"Boston","country":"United States"}]',
        );
    tester.view.physicalSize = const Size(411, 914); // a phone
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(l10nProviderHost(c, const WeatherScreen()));
    await tester.pumpAndSettle();

    await tester.tap(findTooltip('Edit cities in United States'));
    await tester.pumpAndSettle();
    expect(find.text('Edit United States'), findsOneWidget);

    List<String> order() => [
      for (final chip in c.read(savedCitiesProvider))
        if (chip.country == 'United States') chip.city,
    ];
    SemanticsNode pill(String city) => semanticsStops(tester).singleWhere((n) {
      final data = n.getSemanticsData();
      return data.label.split('\n').first == city &&
          (data.customSemanticsActionIds?.isNotEmpty ?? false);
    });
    Future<void> move(String city, String action) async {
      final node = pill(city);
      final id = node
          .getSemanticsData()
          .customSemanticsActionIds!
          .map(CustomSemanticsAction.getAction)
          .firstWhere((a) => a!.label == action)!;
      semanticsOwner(tester).performAction(
        node.id,
        SemanticsAction.customAction,
        CustomSemanticsAction.getIdentifier(id),
      );
      await tester.pumpAndSettle();
    }

    // One stop per pill in the shared editor (owner, 2026-11-20): its name
    // and the moves; Pin and Remove are buttons of their own inside it.
    final ny = pill('New York').getSemanticsData();
    expect(
      ny.customSemanticsActionIds!.map(
        (id) => CustomSemanticsAction.getAction(id)!.label,
      ),
      ['Move down', 'Move to the end'],
    );

    await move('New York', 'Move down');
    expect(order(), ['Chicago', 'New York', 'Boston']);

    await move('Chicago', 'Move to the end');
    expect(order(), ['New York', 'Boston', 'Chicago']);

    await move('Chicago', 'Move up');
    expect(order(), ['New York', 'Chicago', 'Boston']);

    await move('Boston', 'Move to the start');
    expect(order(), ['Boston', 'New York', 'Chicago']);

    // Remove still removes the pill it sits on.
    final remove = semanticsStops(
      tester,
    ).singleWhere((n) => spokenName(n) == 'Remove New York');
    semanticsOwner(tester).performAction(remove.id, SemanticsAction.tap);
    await tester.pumpAndSettle();
    expect(order(), ['Boston', 'Chicago']);
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });
}
