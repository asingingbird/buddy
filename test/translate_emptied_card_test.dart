import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/translate/translate_card_bars.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// A card whose text is deleted by hand settles (back to the input card at
/// the bottom, or away when there is one) only once its field loses focus,
/// so it never jumps while the user types, and never under a press or drag.
void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late TranslateController ctl;

  Future<void> pumpScreen(
    WidgetTester tester,
    List<TranslationEntry> entries,
  ) async {
    tester.view.physicalSize = const Size(1200, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    await tester.runAsync(
      () => container
          .read(settingsRepoProvider)
          .setString(
            'translate.history',
            '[{"id":"loaded","src":"Loaded","tgt":""}]',
          ),
    );
    ctl = container.read(translateControllerProvider.notifier);
    // Let the startup restore finish before the test sets its own cards.
    await tester.runAsync(() async {
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (DateTime.now().isBefore(deadline) &&
          ctl.state.entries.first.id != 'loaded') {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    ctl.state = ctl.state.copyWith(entries: entries, imageEntries: const []);
    await tester.pumpWidget(
      l10nProviderHost(container, const TranslateScreen()),
    );
    await tester.pump();
  }

  Future<void> dispose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      container.dispose();
      await db.close();
    });
  }

  List<String> listed() =>
      (ctl.state.entries.toList()
            ..sort((a, b) => cardOrderOf(a).compareTo(cardOrderOf(b))))
          .map((e) => e.id)
          .toList();

  Finder field(String id) => find
      .descendant(
        of: find.byKey(ValueKey(id)),
        matching: find.byType(TextField),
      )
      .first;

  testWidgets('typing a card empty keeps it in place until its field loses '
      'focus, then it returns to the bottom as the input card', (tester) async {
    await pumpScreen(tester, const [
      TranslationEntry(id: 'a', source: 'Alpha', order: 1000),
      TranslationEntry(id: 'b', source: 'Beta', translation: '贝塔', order: 2000),
    ]);
    await tester.tap(field('a'));
    await tester.enterText(field('a'), '');
    await tester.pump();
    expect(listed(), ['a', 'b']);

    // Moving straight into another card's field keeps that field's focus:
    // the emptied card waits until no card is being typed into.
    await tester.tap(field('b'));
    await tester.pump();
    expect(listed(), ['a', 'b']);
    expect(tester.widget<TextField>(field('b')).focusNode!.hasFocus, isTrue);

    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pump();
    expect(listed(), ['b', 'a']);
    expect(isBlankCard(ctl.state.entries.last), isTrue);
    expect(ctl.state.entries.last.id, 'a');
    await dispose(tester);
  });

  testWidgets('a press that drags another card lets that drag land before the '
      'emptied card goes away', (tester) async {
    await pumpScreen(tester, const [
      TranslationEntry(id: 'a', source: 'Alpha', order: 1000),
      TranslationEntry(id: 'b', source: 'Beta', order: 2000),
      TranslationEntry(id: 'c', source: 'Gamma', order: 3000),
      TranslationEntry(id: 'blank'),
    ]);
    await tester.tap(field('a'));
    await tester.enterText(field('a'), '');
    await tester.pump();

    // A mouse press outside a field takes its focus at once; the press
    // lifts c by its grip and drops it above b.
    final handle = find.descendant(
      of: find.byKey(const ValueKey('c')),
      matching: find.byType(TranslateDragHandle),
    );
    final start = tester.getCenter(handle);
    final rise =
        tester.getCenter(find.byKey(const ValueKey('c'))).dy -
        tester.getCenter(find.byKey(const ValueKey('b'))).dy;
    final gesture = await tester.startGesture(
      start,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump(const Duration(milliseconds: 30));
    expect(listed(), ['a', 'b', 'c', 'blank']);
    for (var i = 1; i <= 12; i++) {
      await gesture.moveTo(start - Offset(0, (rise + 20) * i / 12));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(listed(), ['a', 'b', 'c', 'blank']);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(listed(), ['c', 'b', 'blank']);
    await dispose(tester);
  });
}
