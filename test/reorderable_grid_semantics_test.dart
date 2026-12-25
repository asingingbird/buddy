import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/speech/speaker.dart';
import 'package:buddy/features/settings/cloud_speech_models_section.dart';
import 'package:buddy/features/weather/weather_location.dart';
import 'package:buddy/features/weather/weather_screen.dart';
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:drift/native.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/semantics_stops.dart';
import 'support/tooltip_finder.dart';

/// Follow-ups to TOOLS-34 line 5: the other reorderable grids and the Recently
/// used chips, as a screen reader reaches them.
void main() {
  ProviderContainer containerFor(WidgetTester tester) {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(c.dispose);
    return c;
  }

  List<SemanticsNode> named(WidgetTester tester, String name) =>
      semanticsStops(tester).where((n) => spokenName(n) == name).toList();

  void perform(WidgetTester tester, SemanticsNode node, String action) {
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
  }

  testWidgets('a Recently used place reads as a button', (tester) async {
    final semantics = tester.ensureSemantics();
    final c = containerFor(tester);
    await c
        .read(recentCitiesProvider.notifier)
        .record(
          const GeoCity(
            lat: 52.52,
            lon: 13.40,
            name: 'Potsdam',
            country: 'Germany',
            countryCode: 'DE',
            source: GeoSource.photon,
          ),
        );
    tester.view.physicalSize = const Size(411, 914);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(l10nProviderHost(c, const WeatherScreen()));
    await tester.pumpAndSettle();
    // Not a default city, so only the Recently used chip carries the name.
    final berlin = named(tester, 'Potsdam');
    expect(berlin, hasLength(1));
    final data = berlin.single.getSemanticsData();
    expect(data.flagsCollection.isButton, isTrue);
    expect(data.hasAction(SemanticsAction.tap), isTrue);
    semantics.dispose();
  });

  testWidgets('a speaker pill opens its editor, and Remove is its own stop', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final c = containerFor(tester);
    List<Speaker>? changed;
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        SingleChildScrollView(
          child: SpeakersBlock(
            modelId: 'voices',
            initialSpeakers: const [
              Speaker(
                name: 'Alice',
                voiceId: 'a',
                gender: SpeakerGender.female,
                description: '',
              ),
              Speaker(
                name: 'Bob',
                voiceId: 'b',
                gender: SpeakerGender.male,
                description: '',
              ),
              Speaker(
                name: 'Cleo',
                voiceId: 'c',
                gender: SpeakerGender.female,
                description: '',
              ),
            ],
            onChanged: (speakers, _) => changed = speakers,
          ),
        ),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(findTooltip('Edit speakers'));
    await tester.pumpAndSettle();

    // Each pill: its name, opening the editor, with the grid's moves.
    for (final name in ['Alice', 'Bob', 'Cleo']) {
      final nodes = semanticsStops(
        tester,
      ).where((n) => n.getSemanticsData().label == name).toList();
      expect(nodes, hasLength(1), reason: name);
      final data = nodes.single.getSemanticsData();
      expect(data.flagsCollection.isButton, isTrue, reason: name);
      expect(data.hasAction(SemanticsAction.tap), isTrue, reason: name);
      expect(data.customSemanticsActionIds, isNotEmpty, reason: name);
      expect(named(tester, 'Remove $name'), hasLength(1), reason: name);
    }

    // "Move to the end" puts Alice last (the view's action passed an index
    // past the end).
    final alice = semanticsStops(
      tester,
    ).firstWhere((n) => n.getSemanticsData().label == 'Alice');
    perform(tester, alice, 'Move to the end');
    await tester.pumpAndSettle();
    expect(changed?.map((s) => s.name), ['Bob', 'Cleo', 'Alice']);

    // Remove on Bob's pill (now first) removes Bob, not opening his editor.
    semanticsOwner(
      tester,
    ).performAction(named(tester, 'Remove Bob').single.id, SemanticsAction.tap);
    await tester.pumpAndSettle();
    expect(changed?.map((s) => s.name), ['Cleo', 'Alice']);
    semantics.dispose();
  });
}
