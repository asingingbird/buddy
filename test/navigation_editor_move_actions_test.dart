import 'dart:async';
import 'dart:convert';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/services/nav/nav_config_provider.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/semantics_stops.dart';

/// Settings › Navigation bar, as TalkBack moves a bar button: each button is
/// one stop whose Move actions put it exactly where they say. The package's
/// ReorderableGridView handed "Move right/down" `index + 2` and "Move to the
/// end" the item count, meant for an insert-before `onReorder`, to the
/// editor's final-index reorder: the button jumped two places, or the move
/// threw a RangeError and nothing moved (heard on an Android 15 emulator).
/// The fonts a phone draws with (support/real_fonts.dart).
void main() {
  setUpAll(loadRealFonts);

  /// The app (real router and shell) with Settings › Navigation bar pushed
  /// over it in a [size] window, the saved bar [visible].
  Future<ProviderContainer> pumpEditor(
    WidgetTester tester, {
    required Size size,
    required List<String> visible,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    addTearDown(tester.view.reset);
    FlutterSecureStorage.setMockInitialValues({});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    await SettingsRepo(db).setString(
      'nav.bar.config',
      jsonEncode({'visible': visible, 'hidden': <String>[]}),
    );
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    unawaited(container.read(routerProvider).push('/settings/navigation'));
    await tester.pumpAndSettle();
    return container;
  }

  /// The editor's stop for bar button [label]: the one with move actions.
  SemanticsNode slot(WidgetTester tester, String label) =>
      semanticsStops(tester).singleWhere((n) {
        final data = n.getSemanticsData();
        return data.label.split('\n').contains(label) &&
            (data.customSemanticsActionIds?.isNotEmpty ?? false);
      });

  List<String> moves(SemanticsNode node) => [
    for (final id in node.getSemanticsData().customSemanticsActionIds!)
      CustomSemanticsAction.getAction(id)!.label!,
  ];

  Future<void> move(WidgetTester tester, String label, String action) async {
    final node = slot(tester, label);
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

  testWidgets('side rail: Move down goes one place, Move to the end to the '
      'last tool, and each button stays one stop that takes it off', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final container = await pumpEditor(
      tester,
      size: const Size(1000, 900),
      visible: ['chat', 'draw', 'call', 'translate', 'ocr', 'settings'],
    );
    List<String> bar() => container.read(navConfigProvider).visible;

    final draw = slot(tester, 'Draw');
    expect(draw.getSemanticsData().label, contains('Remove Draw'));
    expect(draw.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    expect(moves(draw), ['Move down', 'Move to the end']);
    // Unordered: a node lists its actions by their app-wide ids, given in the
    // order actions are first seen anywhere on screen (another row on the
    // page can change it), not as the editor declares them.
    expect(
      moves(slot(tester, 'Call')),
      unorderedEquals([
        'Move to the start',
        'Move up',
        'Move down',
        'Move to the end',
      ]),
    );

    await move(tester, 'Draw', 'Move down');
    expect(bar(), ['chat', 'call', 'draw', 'translate', 'ocr', 'settings']);

    await move(tester, 'Draw', 'Move to the end');
    expect(bar(), ['chat', 'call', 'translate', 'ocr', 'draw', 'settings']);

    await move(tester, 'Draw', 'Move up');
    expect(bar(), ['chat', 'call', 'translate', 'draw', 'ocr', 'settings']);

    await move(tester, 'Draw', 'Move to the start');
    expect(bar(), ['chat', 'draw', 'call', 'translate', 'ocr', 'settings']);
    expect(tester.takeException(), isNull);
    handle.dispose();
  });

  testWidgets('bottom bar: Move right goes one place and Move to the end to '
      'the last tool', (tester) async {
    final handle = tester.ensureSemantics();
    final container = await pumpEditor(
      tester,
      size: const Size(560, 900),
      visible: ['chat', 'draw', 'call', 'ocr', 'settings'],
    );
    List<String> bar() => container.read(navConfigProvider).visible;

    expect(moves(slot(tester, 'Draw')), ['Move right', 'Move to the end']);

    await move(tester, 'Draw', 'Move right');
    expect(bar(), ['chat', 'call', 'draw', 'ocr', 'settings']);

    await move(tester, 'Call', 'Move to the end');
    expect(bar(), ['chat', 'draw', 'ocr', 'call', 'settings']);

    await move(tester, 'Call', 'Move left');
    expect(bar(), ['chat', 'draw', 'call', 'ocr', 'settings']);
    expect(tester.takeException(), isNull);
    handle.dispose();
  });
}
