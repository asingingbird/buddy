import 'dart:async';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// Emptying the search field returns to the Explore panel, HOWEVER it is
/// emptied.
///
/// The ✕ button called _clear(), which drops the result as well as the text.
/// Deleting the word character by character reached the same empty field with
/// the previous entry still on screen — so the tool looked stuck on a word the
/// user had just erased, and only the button knew how to leave it.
void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<ProviderContainer> pump(WidgetTester tester) async {
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(c.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: l10nHost(const DictionaryScreen(), scaffold: false),
      ),
    );
    await tester.pumpAndSettle();
    return c;
  }

  testWidgets('backspacing to empty drops the result', (tester) async {
    final c = await pump(tester);
    // A result on screen, as after a lookup.
    c.read(dictionaryControllerProvider.notifier).state = const DictState(
      phase: DictPhase.done,
      word: 'hello',
    );
    final field = tester.widget<TextField>(find.byType(TextField));
    field.controller!.text = 'hello';
    await tester.pump();

    // Delete it character by character — never touching the ✕ button.
    for (var i = 'hello'.length - 1; i >= 0; i--) {
      field.controller!.text = 'hello'.substring(0, i);
      await tester.pump();
    }

    final st = c.read(dictionaryControllerProvider);
    expect(st.word, isNull, reason: 'the entry should have been dropped');
    expect(st.phase, DictPhase.idle);
  });

  testWidgets('a non-empty field keeps the result', (tester) async {
    // Guard against over-firing: shortening the word must not wipe the entry
    // that is still on screen.
    //
    // The text is edited through the CONTROLLER rather than tester.enterText,
    // which replaces the whole value and so passes through empty on its way —
    // that is an artefact of the helper, not something a backspace does.
    final c = await pump(tester);
    final field = tester.widget<TextField>(find.byType(TextField));
    field.controller!.text = 'hello';
    await tester.pump();
    c.read(dictionaryControllerProvider.notifier).state = const DictState(
      phase: DictPhase.done,
      word: 'hello',
    );

    field.controller!.text = 'hell';
    await tester.pump();

    expect(c.read(dictionaryControllerProvider).word, 'hello');
  });

  testWidgets('restoring a parent result restores its search text', (
    tester,
  ) async {
    final c = await pump(tester);
    final field = tester.widget<TextField>(find.byType(TextField));
    final controller = c.read(dictionaryControllerProvider.notifier);
    controller.state = const DictState(
      phase: DictPhase.done,
      word: 'skiped',
      markdown: 'parent',
    );
    field.controller!.text = 'skiped';
    await tester.pump();

    // Record the settled parent through the same drill-down API the clickable
    // suggestion uses, then stand in for the child result without waiting on a
    // provider.
    unawaited(controller.lookup('skipped', pushHistory: true));
    await tester.pump(const Duration(seconds: 1));
    controller.state = const DictState(
      phase: DictPhase.done,
      word: 'skipped',
      markdown: 'child',
      canGoBack: true,
    );
    field.controller!.text = 'skipped';
    await tester.pump();

    controller.back();
    await tester.pumpAndSettle();

    expect(c.read(dictionaryControllerProvider).word, 'skiped');
    expect(field.controller!.text, 'skiped');
  });

  testWidgets('a reopened Lookup page shows its kept word in the field', (
    tester,
  ) async {
    // A Lookup page pushed over Tools is disposed when left, while its result
    // stays in the controller; the page opened again shows both.
    final c = await pump(tester);
    c.read(dictionaryControllerProvider.notifier).state = const DictState(
      phase: DictPhase.done,
      word: 'apple',
      markdown: 'A fruit.',
    );
    tester.widget<TextField>(find.byType(TextField)).controller!.text = 'apple';
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: l10nHost(const DictionaryScreen(), scaffold: false),
      ),
    );
    await tester.pumpAndSettle();

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, 'apple');
    expect(find.byIcon(Icons.clear), findsOneWidget);
    expect(c.read(dictionaryControllerProvider).word, 'apple');
    // The kept field still empties back to Explore.
    await tester.tap(find.byIcon(Icons.clear));
    await tester.pump();
    expect(field.controller!.text, isEmpty);
    expect(c.read(dictionaryControllerProvider).word, isNull);
  });
}
