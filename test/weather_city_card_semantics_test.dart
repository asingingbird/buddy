import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/weather/weather_screen.dart';
import 'package:drift/native.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/semantics_stops.dart';

/// TOOLS-34 line 5: with TalkBack, each saved-cities card was one node ("United
/// Kingdom / London. Button. Edit cities"): its city chips, Edit cities and
/// Remove card merged into it, and a double-tap ran only the pencil's action.
void main() {
  Future<ProviderContainer> seeded() async {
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
          '[{"city":"London","country":"United Kingdom"},'
              '{"city":"New York","country":"United States"},'
              '{"city":"Chicago","country":"United States"}]',
        );
    await c
        .read(settingsRepoProvider)
        .setString(
          'weather.countryOrder',
          '["United Kingdom","United States"]',
        );
    return c;
  }

  Future<void> pumpCities(WidgetTester tester, ProviderContainer c) async {
    tester.view.physicalSize = const Size(411, 914); // a phone
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(l10nProviderHost(c, const WeatherScreen()));
    await tester.pumpAndSettle();
  }

  List<SemanticsNode> named(WidgetTester tester, String name) =>
      semanticsStops(tester).where((n) => spokenName(n) == name).toList();

  testWidgets('each city, Edit cities and Remove card is its own stop', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpCities(tester, await seeded());

    for (final city in ['London', 'New York', 'Chicago']) {
      final nodes = named(tester, city);
      expect(nodes, hasLength(1), reason: '$city is a stop of its own');
      final data = nodes.single.getSemanticsData();
      expect(data.flagsCollection.isButton, isTrue, reason: city);
      expect(data.hasAction(SemanticsAction.tap), isTrue, reason: city);
    }
    // One pencil and one bin per card, each a button of its own; the pencil
    // names its country (owner, 2026-11-12, XC-52.2).
    for (final (action, count) in const [
      ('Edit cities in United Kingdom', 1),
      ('Edit cities in United States', 1),
      ('Remove card', 2),
    ]) {
      final nodes = named(tester, action);
      expect(nodes, hasLength(count), reason: action);
      for (final node in nodes) {
        expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      }
    }
    // The card's title is a stop that keeps the grid's move actions, so a
    // card can still be reordered without a drag.
    for (final country in ['United Kingdom', 'United States']) {
      final nodes = named(tester, country);
      expect(nodes, hasLength(1), reason: country);
      expect(
        nodes.single.getSemanticsData().customSemanticsActionIds,
        isNotEmpty,
        reason: '$country keeps its move actions',
      );
    }
    semantics.dispose();
  });

  testWidgets('Remove card and a move action work from their own nodes', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final c = await seeded();
    await pumpCities(tester, c);

    // Move the first card down by its title's action.
    final uk = named(tester, 'United Kingdom').single;
    final moveDown = uk
        .getSemanticsData()
        .customSemanticsActionIds!
        .map(CustomSemanticsAction.getAction)
        .firstWhere((a) => a!.label == 'Move down')!;
    semanticsOwner(tester).performAction(
      uk.id,
      SemanticsAction.customAction,
      CustomSemanticsAction.getIdentifier(moveDown),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('United States')).dy,
      lessThan(tester.getTopLeft(find.text('United Kingdom')).dy + 1),
      reason: 'the US card now comes first',
    );

    // Remove the UK card, now the second, by its own Remove card node: the
    // nodes come in reading order, a card's after the card before it.
    final remove = named(tester, 'Remove card');
    expect(remove, hasLength(2));
    semanticsOwner(tester).performAction(remove.last.id, SemanticsAction.tap);
    await tester.pumpAndSettle();
    expect(find.text('United Kingdom'), findsNothing);
    expect(find.text('London'), findsNothing);
    expect(find.text('United States'), findsOneWidget);
    semantics.dispose();
  });
}
