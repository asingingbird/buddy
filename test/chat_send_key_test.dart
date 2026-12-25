import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/ui/widgets/growing_input_field.dart';
import 'package:buddy/ui/widgets/send_key_handler.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final enterSends in [true, false]) {
    testWidgets('Enter policy $enterSends distinguishes send and newline', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      final input = TextEditingController(text: 'hello');
      var sends = 0;
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() async {
        container.dispose();
        input.dispose();
        await db.close();
      });
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: GrowingInputField(
                controller: input,
                onSubmitted: (_) => sends++,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await container.read(sendKeySettingProvider.notifier).set(enterSends);
      await tester.pump();
      await tester.tap(find.byType(TextField));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(sends, enterSends ? 1 : 0);
      expect(input.text, enterSends ? 'hello' : 'hello\n');
    });
  }
  testWidgets('only the chosen modifier flips Enter', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final db = AppDatabase(NativeDatabase.memory());
    final input = TextEditingController(text: 'hello');
    var sends = 0;
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(() async {
      container.dispose();
      input.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: GrowingInputField(
              controller: input,
              onSubmitted: (_) => sends++,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await container.read(sendKeySettingProvider.notifier).set(true);
    await container
        .read(sendModifierSettingProvider.notifier)
        .set(SendModifier.ctrl);
    await tester.pump();
    await tester.tap(find.byType(TextField));

    Future<void> enterWith(LogicalKeyboardKey modifier) async {
      await tester.sendKeyDownEvent(modifier);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(modifier);
    }

    // Shift is not the chosen key, so Shift+Enter is plain Enter: it sends.
    await enterWith(LogicalKeyboardKey.shiftLeft);
    expect(sends, 1);
    expect(input.text, 'hello');
    // Ctrl is, so Ctrl+Enter adds the line instead.
    await enterWith(LogicalKeyboardKey.controlLeft);
    expect(sends, 1);
    expect(input.text, 'hello\n');
    final saved = await (db.select(
      db.appMeta,
    )..where((m) => m.key.equals('chat.sendModifier'))).getSingleOrNull();
    expect(saved?.value, 'ctrl');
    debugDefaultTargetPlatformOverride = null;
  });
  // Enter while an input method is composing a word (pinyin "ni" before it
  // becomes 你) belongs to the input method: it neither sends the half-typed
  // word nor puts a line break into it. On a desktop with Enter-sends on, it
  // would send; on a phone with it off (the default there), it would add a
  // line.
  for (final (platform, enterSends) in const [
    (TargetPlatform.linux, true),
    (TargetPlatform.android, false),
  ]) {
    testWidgets('IME Enter never sends nor edits the composing word '
        '(${platform.name}, Enter sends: $enterSends)', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      final db = AppDatabase(NativeDatabase.memory());
      final input = TextEditingController();
      var sends = 0;
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() async {
        container.dispose();
        input.dispose();
        await db.close();
      });
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: GrowingInputField(
                controller: input,
                onSubmitted: (_) => sends++,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await container.read(sendKeySettingProvider.notifier).set(enterSends);
      await tester.pump();
      await tester.tap(find.byType(TextField));
      const composing = TextEditingValue(
        text: 'ni',
        composing: TextRange(start: 0, end: 2),
        selection: TextSelection.collapsed(offset: 2),
      );
      input.value = composing;
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      final sent = sends;
      final value = input.value;
      debugDefaultTargetPlatformOverride = null;
      expect(sent, 0);
      expect(value.text, 'ni');
      expect(value.composing, composing.composing);
    });
  }

  // A box grown to its line limit scrolls inside. Flutter brings the caret
  // into view only for the user's own edits, so a new line written into the
  // controller stayed out of view until the next key (CHAT-57 line 11).
  for (final enterSends in [true, false]) {
    testWidgets('the new line ${enterSends ? 'Shift+' : ''}Enter adds at the '
        'end of a full box is scrolled into view', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final db = AppDatabase(NativeDatabase.memory());
      final input = TextEditingController();
      final scroll = ScrollController();
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() async {
        container.dispose();
        input.dispose();
        scroll.dispose();
        await db.close();
      });
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 400,
                  child: GrowingInputField(
                    controller: input,
                    scrollController: scroll,
                    maxLines: 4,
                    onSubmitted: (_) {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await container.read(sendKeySettingProvider.notifier).set(enterSends);
      await tester.pump();
      await tester.tap(find.byType(TextField));
      await tester.pump();
      await tester.enterText(
        find.byType(TextField),
        'one\ntwo\nthree\nfour\nfive\nsix',
      );
      await tester.pumpAndSettle();
      expect(scroll.position.pixels, scroll.position.maxScrollExtent);
      final before = scroll.position.maxScrollExtent;

      if (enterSends) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      if (enterSends) {
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      }
      await tester.pumpAndSettle();

      final pixels = scroll.position.pixels;
      final end = scroll.position.maxScrollExtent;
      debugDefaultTargetPlatformOverride = null;
      expect(input.text, 'one\ntwo\nthree\nfour\nfive\nsix\n');
      expect(end, greaterThan(before));
      expect(pixels, moreOrLessEquals(end, epsilon: 0.5));
    });
  }

  // A held key repeats. Only a repeat that would send is ignored, so holding
  // Enter sends once; a held new-line key adds a line for each repeat, as in
  // any other text box, where its repeats were swallowed (CHAT-65 line 10).
  for (final (enterSends, shift) in [
    (true, true),
    (false, false),
    (true, false),
  ]) {
    final keys = '${shift ? 'Shift+' : ''}Enter';
    testWidgets('$keys held (Enter ${enterSends ? 'sends' : 'adds a line'}) '
        '${enterSends && !shift ? 'sends once' : 'adds a line per repeat'}', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final db = AppDatabase(NativeDatabase.memory());
      final input = TextEditingController(text: 'hello');
      var sends = 0;
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() async {
        container.dispose();
        input.dispose();
        await db.close();
      });
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: GrowingInputField(
                controller: input,
                maxLines: 8,
                onSubmitted: (_) => sends++,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await container.read(sendKeySettingProvider.notifier).set(enterSends);
      await tester.pump();
      await tester.tap(find.byType(TextField));
      await tester.pump();

      if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
      for (var i = 0; i < 5; i++) {
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
      }
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      debugDefaultTargetPlatformOverride = null;

      final sending = enterSends && !shift;
      expect(sends, sending ? 1 : 0);
      expect(input.text, sending ? 'hello' : 'hello${'\n' * 6}');
    });
  }
}
