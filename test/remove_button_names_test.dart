import 'dart:typed_data';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/speech/speaker.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/dictionary/saved_words_screen.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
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

/// A list item's remove (×) button names what it removes ("Remove alloy",
/// "Remove Berlin"): with TalkBack, a row of bare "Remove, Button" stops left
/// it to the order of the swipe which item each one took away.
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

  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(411, 914);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
  }

  List<SemanticsNode> named(WidgetTester tester, String name) =>
      semanticsStops(tester).where((n) => spokenName(n) == name).toList();

  testWidgets('each speaker\'s × in the editor names its speaker', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    List<Speaker>? changed;
    await tester.pumpWidget(
      l10nProviderHost(
        containerFor(tester),
        SingleChildScrollView(
          child: SpeakersBlock(
            modelId: 'voices',
            initialSpeakers: const [
              Speaker(
                name: 'alloy',
                voiceId: 'alloy',
                gender: SpeakerGender.unspecified,
                description: '',
              ),
              Speaker(
                name: 'echo',
                voiceId: 'echo',
                gender: SpeakerGender.unspecified,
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

    expect(named(tester, 'Remove alloy'), hasLength(1));
    final echo = named(tester, 'Remove echo');
    expect(echo, hasLength(1));
    expect(named(tester, 'Remove'), isEmpty);
    semanticsOwner(tester).performAction(echo.single.id, SemanticsAction.tap);
    await tester.pumpAndSettle();
    expect(changed?.map((s) => s.name), ['alloy']);
    semantics.dispose();
  });

  testWidgets('Weather: an Edit recently used row\'s × and an Edit cities '
      'pill\'s × name their place', (tester) async {
    final semantics = tester.ensureSemantics();
    final c = containerFor(tester);
    await c
        .read(settingsRepoProvider)
        .setString(
          'weather.savedCities',
          '[{"city":"London","country":"United Kingdom"}]',
        );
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
    phone(tester);
    await tester.pumpWidget(l10nProviderHost(c, const WeatherScreen()));
    await tester.pumpAndSettle();

    // Recently used's pills are plain; the × is in its editor (owner,
    // 2026-11-20).
    expect(named(tester, 'Remove Potsdam'), isEmpty);
    await tester.tap(findTooltip('Edit recently used'));
    await tester.pumpAndSettle();
    final potsdam = named(tester, 'Remove Potsdam');
    expect(potsdam, hasLength(1));
    semanticsOwner(
      tester,
    ).performAction(potsdam.single.id, SemanticsAction.tap);
    await tester.pumpAndSettle();
    expect(find.text('Potsdam'), findsNothing);

    await tester.tap(findTooltip('Edit cities in United Kingdom'));
    await tester.pumpAndSettle();
    expect(find.text('Edit United Kingdom'), findsOneWidget);
    expect(findTooltip('Remove London'), findsOneWidget);
    expect(findTooltip('Remove'), findsNothing);
    semantics.dispose();
  });

  testWidgets('Chat: an attached file\'s × names the file', (tester) async {
    final removed = <String>[];
    final input = TextEditingController();
    addTearDown(input.dispose);
    phone(tester);
    await tester.pumpWidget(
      l10nProviderHost(
        containerFor(tester),
        Align(
          alignment: Alignment.bottomCenter,
          child: ChatInputBar(
            controller: input,
            sending: false,
            canSend: true,
            onSend: () {},
            onStop: () {},
            onAttach: () {},
            onCamera: () {},
            pendingImages: const [],
            onRemoveImage: (_) {},
            onReplaceImage: (_, _) {},
            canAttach: false,
            onAttachDoc: () {},
            pendingDocs: const [
              DocAttachment('f1', 'application/pdf', 'report.pdf'),
              DocAttachment('f2', 'text/plain', 'notes.txt'),
            ],
            onRemoveDoc: removed.add,
            canAttachDoc: false,
          ),
        ),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();

    expect(findTooltip('Remove report.pdf'), findsOneWidget);
    await tester.tap(findTooltip('Remove notes.txt'));
    expect(removed, ['f2']);
  });

  testWidgets('Saved words: a row\'s star names the word it removes', (
    tester,
  ) async {
    final c = containerFor(tester);
    await tester.runAsync(
      () => c.read(savedWordsRepoProvider).add('glimmerish', 'en2zh'),
    );
    phone(tester);
    await tester.pumpWidget(l10nProviderHost(c, const SavedWordsScreen()));
    await tester.runAsync(pumpEventQueue);
    await tester.pumpAndSettle();
    if (findTooltip('List view').evaluate().isNotEmpty) {
      await tester.tap(findTooltip('List view'));
      await tester.pumpAndSettle();
    }
    expect(find.text('glimmerish'), findsOneWidget);
    expect(findTooltip('Remove glimmerish'), findsOneWidget);
  });

  // Its own sentence-case string (owner, 2026-11-11, REG-247.36).
  testWidgets('Draw: the mask chip\'s × reads "Remove mask"', (tester) async {
    final c = containerFor(tester);
    phone(tester);
    await tester.pumpWidget(l10nProviderHost(c, const DrawScreen()));
    await tester.runAsync(pumpEventQueue);
    await tester.pumpAndSettle();
    final draw = c.read(drawControllerProvider.notifier);
    final png = Uint8List.fromList([137, 80, 78, 71, 0, 255, 128, 64]);
    draw.addReference(ReferenceImage(bytes: png, mime: 'image/png'));
    draw.setMask(png);
    await tester.pump();
    expect(find.text('Mask'), findsOneWidget);
    expect(findTooltip('Remove mask'), findsOneWidget);
    expect(findTooltip('Remove Mask'), findsNothing);
    await tester.tap(findTooltip('Remove mask'));
    await tester.pump();
    expect(find.text('Mask'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
