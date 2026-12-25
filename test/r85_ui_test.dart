import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/form_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/side_app.dart';

/// The errors Flutter reports while [body] runs, such as a RenderFlex's
/// overflow, by their first line.
Future<List<String>> _errors(Future<void> Function() body) async {
  final errors = <String>[];
  final old = FlutterError.onError;
  FlutterError.onError = (d) =>
      errors.add(d.exceptionAsString().split('\n').first);
  try {
    await body();
  } finally {
    FlutterError.onError = old;
  }
  return errors;
}

/// Whether [finder]'s box lies whole in the room above a 160 px keyboard
/// in a 360 px window with 24 px bars: 24 to 360 - 24 - 160 = 176.
bool _aboveKeyboard(WidgetTester tester, Finder finder) {
  final box = tester.getRect(finder);
  return box.top >= 24 && box.bottom <= 176;
}

/// The vertical scroll views around the dialog's field, nearest first.
List<ScrollableState> _scrollsAround(WidgetTester tester, Finder field) => [
  for (final e
      in find.ancestor(of: field, matching: find.byType(Scrollable)).evaluate())
    (e as StatefulElement).state as ScrollableState,
];

void main() {
  // Some of these windows are below Buddy's least window, which the app now
  // covers with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
  // with the view off they keep testing the screens' own layout there.
  setUp(() => debugMinimumSizeGateEnabled = false);
  tearDown(() => debugMinimumSizeGateEnabled = true);
  setUpAll(() => loadRealFonts(materialIcons: true));

  // SET-46 line 2: at 560×360 with a 160 px keyboard the room left is
  // 104 px, less than the title and the actions need, and every FormDialog
  // overflowed by 13 px, its body scrolling but not the rest.
  group('SET-46 line 2: a FormDialog too tall for the room above the '
      'keyboard scrolls whole', () {
    var submitted = 0;

    Future<void> openRename(
      WidgetTester tester, {
      required Size size,
      double keyboardFirst = 0,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
      tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
      tester.view.viewInsets = FakeViewPadding(bottom: keyboardFirst);
      addTearDown(tester.view.reset);
      submitted = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => FormDialog(
                      title: 'Rename',
                      onSubmit: () => submitted++,
                      submitLabel: 'Save',
                      cancelLabel: 'Cancel',
                      children: const [
                        TextField(
                          autofocus: true,
                          decoration: InputDecoration(labelText: 'Name'),
                        ),
                      ],
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('a bare FormDialog at 560×360: no overflow, and its title, '
        'field and Save are each a scroll away above the keyboard', (
      tester,
    ) async {
      final errors = await _errors(() async {
        await openRename(tester, size: const Size(560, 360));
        final field = find.byType(TextField);
        final focus = tester.widget<EditableText>(find.byType(EditableText));
        expect(focus.focusNode.hasFocus, isTrue);
        final titleBefore = tester.getRect(find.text('Rename'));
        final saveBefore = tester.getRect(find.text('Save'));

        tester.view.viewInsets = const FakeViewPadding(bottom: 160);
        // Every frame of the inset's animation, not only the last.
        for (var i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.pumpAndSettle();
        // The field kept its focus and the keyboard through the change.
        expect(focus.focusNode.hasFocus, isTrue);
        expect(tester.testTextInput.hasAnyClients, isTrue);
        // The field being typed in shows above the keyboard.
        expect(_aboveKeyboard(tester, field), isTrue);

        final outer = _scrollsAround(tester, field).last;
        expect(outer.position.maxScrollExtent, greaterThan(0));
        outer.position.jumpTo(0);
        await tester.pump();
        expect(tester.getRect(find.text('Rename')).top, greaterThan(24));
        outer.position.jumpTo(outer.position.maxScrollExtent);
        await tester.pump();
        // Save ends above the keyboard.
        expect(_aboveKeyboard(tester, find.text('Save')), isTrue);
        await tester.tap(find.text('Save'));
        await tester.pump();
        expect(submitted, 1);

        // The keyboard goes: the dialog is as it was, every frame clean.
        tester.view.viewInsets = FakeViewPadding.zero;
        for (var i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.pumpAndSettle();
        expect(tester.getRect(find.text('Rename')), titleBefore);
        expect(tester.getRect(find.text('Save')), saveBefore);
        expect(_scrollsAround(tester, field), hasLength(1));
        expect(focus.focusNode.hasFocus, isTrue);
      });
      expect(errors, isEmpty);
    });

    testWidgets('the keyboard rising a step a frame, staying, and falling '
        'at 560×360: no overflow in any frame, and the field keeps its focus', (
      tester,
    ) async {
      final errors = await _errors(() async {
        await openRename(tester, size: const Size(560, 360));
        final focus = tester.widget<EditableText>(find.byType(EditableText));
        for (final step in [
          for (var i = 1; i <= 16; i++) i * 10.0,
          for (var i = 0; i < 10; i++) 160.0,
          for (var i = 15; i >= 0; i--) i * 10.0,
        ]) {
          tester.view.viewInsets = FakeViewPadding(bottom: step);
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.pumpAndSettle();
        expect(focus.focusNode.hasFocus, isTrue);
        expect(tester.testTextInput.hasAnyClients, isTrue);
        expect(_scrollsAround(tester, find.byType(TextField)), hasLength(1));
      });
      expect(errors, isEmpty);
    });

    testWidgets('opened with the keyboard already up at 560×360: no '
        'overflow', (tester) async {
      final errors = await _errors(() async {
        await openRename(
          tester,
          size: const Size(560, 360),
          keyboardFirst: 160,
        );
        expect(
          _scrollsAround(
            tester,
            find.byType(TextField),
          ).last.position.maxScrollExtent,
          greaterThan(0),
        );
      });
      expect(errors, isEmpty);
    });

    // Ordinary sizes: the room is enough, and the dialog is as it was, its
    // body alone scrolling. (844×390 under a 160 px keyboard left the field
    // no room, so it scrolls whole since SET-46.3 A; with the 24 px bars
    // here a 74 px keyboard still leaves the field room, 76 px the most.)
    for (final (size, keyboard) in [
      (const Size(390, 844), 300.0),
      (const Size(844, 390), 74.0),
      (const Size(560, 360), 0.0),
    ]) {
      testWidgets('${size.width.toInt()}×${size.height.toInt()} with a '
          '${keyboard.toInt()} px keyboard: only the body scrolls', (
        tester,
      ) async {
        final errors = await _errors(() async {
          await openRename(tester, size: size);
          tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
          await tester.pumpAndSettle();
          expect(_scrollsAround(tester, find.byType(TextField)), hasLength(1));
        });
        expect(errors, isEmpty);
      });
    }

    for (final locale in ['en', 'zh']) {
      for (final size in [const Size(560, 360), const Size(640, 360)]) {
        testWidgets('the Add provider dialog at '
            '${size.width.toInt()}×360 with a 160 px keyboard, $locale', (
          tester,
        ) async {
          final errors = await _errors(() async {
            Future<void> pumps() async {
              await tester.pump();
              for (var i = 0; i < 8; i++) {
                await tester.pump(const Duration(milliseconds: 50));
              }
              await tester.pump(const Duration(milliseconds: 500));
            }

            final c = await pumpApp(
              tester,
              size: size,
              padding: const FakeViewPadding(top: 24, bottom: 24),
              locale: Locale(locale),
            );
            c.read(routerProvider).go('/settings/providers');
            for (var i = 0; i < 12; i++) {
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 30)),
              );
              await tester.pump(const Duration(milliseconds: 100));
            }
            final add = find.byKey(const Key('addLanguageProvider'));
            // The page's own list: the tallest vertical scroll view.
            ScrollableState? page;
            var tallest = -1.0;
            for (final element in find.byType(Scrollable).evaluate()) {
              final state =
                  (element as StatefulElement).state as ScrollableState;
              final box = element.renderObject as RenderBox?;
              if (state.position.axis != Axis.vertical ||
                  box == null ||
                  !box.hasSize) {
                continue;
              }
              if (box.size.height > tallest) {
                tallest = box.size.height;
                page = state;
              }
            }
            while (add.evaluate().isEmpty &&
                page != null &&
                page.position.pixels < page.position.maxScrollExtent) {
              page.position.jumpTo(page.position.pixels + 100);
              await tester.pump(const Duration(milliseconds: 50));
            }
            await tester.ensureVisible(add);
            await pumps();
            await tester.tap(add);
            await pumps();
            await tester.showKeyboard(find.byType(TextField).first);
            tester.view.viewInsets = const FakeViewPadding(bottom: 160);
            await pumps();
            expect(find.byType(FormDialog), findsOneWidget);
            // The field being typed in shows above the keyboard.
            final typing = find.byWidgetPredicate(
              (w) => w is EditableText && w.focusNode.hasFocus,
            );
            expect(typing, findsOneWidget);
            expect(_aboveKeyboard(tester, typing), isTrue);
            tester.view.viewInsets = FakeViewPadding.zero;
            await pumps();
            await tester.pumpWidget(const SizedBox());
            await tester.pump(const Duration(seconds: 2));
          });
          expect(errors, isEmpty);
        });
      }
    }
  });
}
