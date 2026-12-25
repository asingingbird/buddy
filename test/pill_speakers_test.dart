import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/speech/speaker.dart';
import 'package:buddy/features/settings/cloud_speech_models_section.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:buddy/ui/widgets/pill_list_editor.dart';
import 'package:buddy/ui/widgets/tag_pill.dart';
import 'package:drift/native.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/semantics_stops.dart';
import 'support/tooltip_finder.dart';

/// A cloud speech model's speakers in the shared pill editor (owner,
/// 2026-11-20): plain chips, a pinned one marked in its corner and first;
/// the block's pencil opens "Edit speakers", where a speaker is reordered,
/// pinned, removed, opened and added. Nothing is saved until the model is,
/// and Cancel leaves the speakers as they were, so a removal or an unpin
/// shows no Undo (owner, 2026-11-06, XC-36.10).
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  Speaker speaker(String name, {bool pinned = false}) => Speaker(
    name: name,
    voiceId: name.toLowerCase(),
    gender: SpeakerGender.female,
    description: '',
    pinned: pinned,
  );

  test('a pin is saved with the speaker, and only when set', () {
    expect(speaker('Rachel', pinned: true).toJson()['pinned'], isTrue);
    expect(speaker('Rachel').toJson().containsKey('pinned'), isFalse);
    expect(
      Speaker.parseList(
        '[{"name":"A","voiceId":"a","pinned":true}]',
      ).single.pinned,
      isTrue,
    );
    expect(speaker('Rachel').pinnedAs(true).voiceId, 'rachel');
  });

  /// The block, its reported speakers and voice.
  Future<Future<({List<Speaker> speakers, String? voice})> Function()>
  pumpBlock(
    WidgetTester tester,
    List<Speaker> speakers, {
    String? selected,
  }) async {
    late List<Speaker> reported;
    String? voice;
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(c.dispose);
    tester.view.physicalSize = const Size(411, 914);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        SingleChildScrollView(
          child: SpeakersBlock(
            modelId: 'voices',
            initialSpeakers: speakers,
            initialVoice: selected,
            onChanged: (s, v) {
              reported = s;
              voice = v;
            },
          ),
        ),
        scaffold: true,
      ),
    );
    return () async => (speakers: reported, voice: voice);
  }

  List<String> names(List<Speaker> speakers) => [
    for (final s in speakers) '${s.name}${s.pinned ? '*' : ''}',
  ];
  Finder chip(String name) => find.widgetWithText(TagPill, name);

  Future<void> openEditor(WidgetTester tester) async {
    await tester.tap(findTooltip('Edit speakers'));
    await tester.pumpAndSettle();
  }

  Future<void> closeEditor(WidgetTester tester) async {
    Navigator.of(tester.element(find.byType(PillListEditor))).pop();
    await tester.pumpAndSettle();
  }

  testWidgets('a pinned speaker comes first, its chip marked and read as '
      'Pinned', (tester) async {
    final semantics = tester.ensureSemantics();
    final state = await pumpBlock(tester, [
      speaker('Adam'),
      speaker('Bella', pinned: true),
    ], selected: 'adam');
    await tester.pumpAndSettle();
    expect(names((await state()).speakers), ['Bella*', 'Adam']);
    expect(tester.widget<TagPill>(chip('Bella')).pinned, isTrue);
    expect(tester.widget<TagPill>(chip('Adam')).pinned, isFalse);
    expect(
      tester.getSemantics(chip('Bella')).getSemanticsData().value,
      'Pinned',
    );
    expect(tester.getSemantics(chip('Adam')).getSemanticsData().value, isEmpty);
    semantics.dispose();
  });

  testWidgets('the pencil opens "Edit speakers", as tall as the model '
      'picker; pinning there moves the speaker first; unpinning moves it '
      'first among the others, with no Undo', (tester) async {
    final state = await pumpBlock(tester, [
      speaker('Adam'),
      speaker('Bella'),
      speaker('Cora'),
    ]);
    await tester.pumpAndSettle();
    await openEditor(tester);
    expect(find.text('Edit speakers'), findsOneWidget);
    expect(
      tester.getRect(find.byType(AppPickerSheet)).height,
      closeTo(914 * AppPickerSheet.standardHeightFraction, 1),
    );
    await tester.tap(findTooltip('Pin Cora'));
    await tester.pumpAndSettle();
    expect(names((await state()).speakers), ['Cora*', 'Adam', 'Bella']);
    await tester.tap(findTooltip('Pin Bella'));
    await tester.pumpAndSettle();
    expect(names((await state()).speakers), ['Cora*', 'Bella*', 'Adam']);

    await tester.tap(findTooltip('Unpin Cora'));
    await tester.pumpAndSettle();
    expect(names((await state()).speakers), ['Bella*', 'Cora', 'Adam']);
    expect(find.text('Unpinned'), findsNothing);
    await tester.tap(findTooltip('Pin Cora'));
    await tester.pumpAndSettle();
    expect(names((await state()).speakers), ['Bella*', 'Cora*', 'Adam']);
    await closeEditor(tester);
    expect(
      tester.getTopLeft(chip('Bella')).dx,
      lessThan(tester.getTopLeft(chip('Adam')).dx),
    );
  });

  testWidgets('removing takes the speaker out with no Undo, the voice in use '
      'moving to the first left', (tester) async {
    final state = await pumpBlock(tester, [
      speaker('Adam'),
      speaker('Bella'),
    ], selected: 'adam');
    await tester.pumpAndSettle();
    await openEditor(tester);
    await tester.tap(findTooltip('Remove Adam'));
    await tester.pumpAndSettle();
    expect(names((await state()).speakers), ['Bella']);
    expect((await state()).voice, 'bella');
    expect(find.text('Removed'), findsNothing);
    expect(findTooltip('Remove Adam'), findsNothing);
  });

  testWidgets('a name opens its speaker; Add speaker adds one the sheet '
      'shows', (tester) async {
    final state = await pumpBlock(tester, [speaker('Adam', pinned: true)]);
    await tester.pumpAndSettle();
    await openEditor(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(PillListEditor),
        matching: find.text('Adam'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Edit speaker'), findsOneWidget);
    // Saved from its details, a pinned speaker stays pinned.
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(names((await state()).speakers), ['Adam*']);

    await tester.tap(find.text('Add speaker'));
    await tester.pumpAndSettle();
    final fields = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(fields.at(0), 'Zed');
    await tester.enterText(fields.at(1), 'zed');
    // Save turns on once a name and a voice ID are typed (XC-70.5 A).
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(names((await state()).speakers), ['Adam*', 'Zed']);
    expect(findTooltip('Remove Zed'), findsOneWidget);
  });

  testWidgets('a screen reader\'s move reorders the speakers', (tester) async {
    final semantics = tester.ensureSemantics();
    final state = await pumpBlock(tester, [speaker('Adam'), speaker('Bella')]);
    await tester.pumpAndSettle();
    await openEditor(tester);
    final row = tester.getSemantics(
      find
          .ancestor(
            of: find.descendant(
              of: find.byType(PillListEditor),
              matching: find.text('Adam'),
            ),
            matching: find.byType(Semantics),
          )
          .first,
    );
    final down = row
        .getSemanticsData()
        .customSemanticsActionIds!
        .map(CustomSemanticsAction.getAction)
        .firstWhere((a) => a!.label == 'Move down')!;
    semanticsOwner(tester).performAction(
      row.id,
      SemanticsAction.customAction,
      CustomSemanticsAction.getIdentifier(down),
    );
    await tester.pumpAndSettle();
    expect(names((await state()).speakers), ['Bella', 'Adam']);
    semantics.dispose();
  });
}
