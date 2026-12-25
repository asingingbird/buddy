import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/form_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/side_app.dart';
import 'support/tooltip_finder.dart';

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

/// A window as a device reports it: [bottomBar] under the content, which
/// the keyboard covers (dart:ui gives padding.bottom = max(0, the bar less
/// the keyboard)).
void _window(
  WidgetTester tester,
  Size size, {
  double bottomBar = 0,
  double keyboard = 0,
}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.view.viewPadding = FakeViewPadding(top: 24, bottom: bottomBar);
  tester.view.padding = FakeViewPadding(
    top: 24,
    bottom: (bottomBar - keyboard).clamp(0, bottomBar),
  );
  tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
}

/// The text field being typed in.
final _typing = find.ancestor(
  of: find.byWidgetPredicate((w) => w is EditableText && w.focusNode.hasFocus),
  matching: find.byType(TextField),
);

/// The part of the window the field being typed in can show in: inside
/// every scroll view around it, below the top bar and above the keyboard.
Rect _shown(WidgetTester tester) {
  final view = tester.view;
  var shown = Rect.fromLTRB(
    0,
    view.padding.top,
    view.physicalSize.width,
    view.physicalSize.height - view.viewInsets.bottom,
  );
  for (final e
      in find
          .ancestor(of: _typing.first, matching: find.byType(Scrollable))
          .evaluate()) {
    final scroll = (e as StatefulElement).state as ScrollableState;
    if (scroll.position.axis != Axis.vertical) continue;
    final box = e.renderObject! as RenderBox;
    shown = shown.intersect(box.localToGlobal(Offset.zero) & box.size);
  }
  return shown;
}

/// Whether the field being typed in shows whole, its box from its border to
/// any line under it.
bool _fieldWhole(WidgetTester tester) {
  expect(_typing, findsOneWidget);
  final field = tester.getRect(_typing);
  final shown = _shown(tester);
  return field.top >= shown.top - 0.01 && field.bottom <= shown.bottom + 0.01;
}

/// The dialog's text fields.
final _fields = find.descendant(
  of: find.byType(FormDialog),
  matching: find.byType(EditableText),
);

/// The view the whole dialog scrolls in, when it does.
final _wholeScroll = find.ancestor(
  of: find.byType(AlertDialog),
  matching: find.byType(Scrollable),
);

/// The vertical scroll views around the field being typed in.
int _scrolls(WidgetTester tester) => find
    .ancestor(of: _typing.first, matching: find.byType(Scrollable))
    .evaluate()
    .where(
      (e) =>
          ((e as StatefulElement).state as ScrollableState).position.axis ==
          Axis.vertical,
    )
    .length;

Future<void> _pumps(WidgetTester tester) async {
  await tester.pump();
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  // SET-46.3 A (owner, 2026-11-19): where the room above the keyboard held
  // a FormDialog's title and actions but not the field being typed in, the
  // field showed 0 px. The dialog now scrolls whole there, the field shown
  // whole above the keyboard.
  group('SET-46.3 A: the field being typed in always shows whole', () {
    var submitted = 0;

    /// A FormDialog with [fields] text fields, the first focused; a field
    /// says "Too short" under it while it holds one letter.
    Future<void> open(
      WidgetTester tester, {
      int fields = 1,
      bool helper = false,
      int? helperFrom,
    }) async {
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
                    builder: (_) => StatefulBuilder(
                      builder: (context, setState) => FormDialog(
                        title: 'Rename',
                        onSubmit: () => submitted++,
                        submitLabel: 'Save',
                        cancelLabel: 'Cancel',
                        children: [
                          for (var i = 0; i < fields; i++) ...[
                            _CheckedField(
                              autofocus: i == 0,
                              index: i,
                              helper:
                                  helper ||
                                  (helperFrom != null && i >= helperFrom),
                            ),
                            const SizedBox(height: 8),
                          ],
                        ],
                      ),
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

    testWidgets('844×390, a 160 px keyboard rising frame by frame: the '
        'field shows whole above it, title and Save a scroll away', (
      tester,
    ) async {
      addTearDown(tester.view.reset);
      final errors = await _errors(() async {
        _window(tester, const Size(844, 390));
        await open(tester);
        expect(_fieldWhole(tester), isTrue);
        final title = tester.getRect(find.text('Rename'));
        for (var kb = 20.0; kb <= 160; kb += 20) {
          _window(tester, const Size(844, 390), keyboard: kb);
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.pumpAndSettle();
        expect(_fieldWhole(tester), isTrue);
        expect(tester.testTextInput.hasAnyClients, isTrue);
        // Typing still reaches the field, and the dialog scrolls to Save.
        await tester.enterText(_typing, 'Notes');
        await tester.pump();
        expect(find.text('Notes'), findsOneWidget);
        final outer = tester.state<ScrollableState>(
          find.ancestor(of: _typing, matching: find.byType(Scrollable)).last,
        );
        outer.position.jumpTo(outer.position.maxScrollExtent);
        await tester.pump();
        expect(tester.getRect(find.text('Save')).bottom, lessThan(230));
        await tester.tap(find.text('Save'));
        await tester.pump();
        expect(submitted, 1);
        // The keyboard goes: the dialog is as it was.
        for (var kb = 140.0; kb >= 0; kb -= 20) {
          _window(tester, const Size(844, 390), keyboard: kb);
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.pumpAndSettle();
        expect(tester.getRect(find.text('Rename')), title);
        expect(_scrolls(tester), 1);
      });
      expect(errors, isEmpty);
    });

    testWidgets('a line under the field that comes while the keyboard is '
        'up is shown with it', (tester) async {
      addTearDown(tester.view.reset);
      final errors = await _errors(() async {
        _window(tester, const Size(844, 390));
        await open(tester);
        // A keyboard that leaves the body's view 10 px taller than the
        // field: room for it, not for it and the line under it. The room
        // is the window less the top bar, the keyboard and the dialog's
        // 24 px insets; the body's view is that less the title, the
        // actions and the body's 16 and 24 px paddings.
        final field = tester.getRect(_typing).height;
        final dialog = tester.getRect(
          find
              .ancestor(
                of: find.text('Rename'),
                matching: find.byType(Material),
              )
              .first,
        );
        final body = tester.getRect(
          find.ancestor(of: _typing, matching: find.byType(Scrollable)).last,
        );
        final chrome = dialog.height - body.height - 40;
        final room = chrome + 40 + field + 10;
        _window(tester, const Size(844, 390), keyboard: 390 - 24 - 48 - room);
        await tester.pumpAndSettle();
        expect(_scrolls(tester), 1);
        expect(_fieldWhole(tester), isTrue);
        await tester.enterText(_typing, 'a');
        await tester.pumpAndSettle();
        expect(find.text('Too short'), findsOneWidget);
        expect(tester.getRect(_typing).height, greaterThan(field + 10));
        expect(_fieldWhole(tester), isTrue);
      });
      expect(errors, isEmpty);
    });

    testWidgets('a lower field focused while the dialog scrolls whole shows '
        'whole too', (tester) async {
      addTearDown(tester.view.reset);
      final errors = await _errors(() async {
        _window(tester, const Size(844, 390));
        await open(tester, fields: 4);
        _window(tester, const Size(844, 390), keyboard: 160);
        await tester.pumpAndSettle();
        expect(_fieldWhole(tester), isTrue);
        await tester.showKeyboard(find.byType(TextField).at(3));
        await tester.pumpAndSettle();
        expect(_fieldWhole(tester), isTrue);
      });
      expect(errors, isEmpty);
    });

    testWidgets('the keyboard going down after a lower field was typed in '
        'leaves that field shown', (tester) async {
      addTearDown(tester.view.reset);
      final errors = await _errors(() async {
        _window(tester, const Size(844, 390));
        await open(tester, fields: 4);
        _window(tester, const Size(844, 390), keyboard: 160);
        await tester.pumpAndSettle();
        await tester.showKeyboard(find.byType(TextField).at(3));
        await tester.pumpAndSettle();
        expect(_scrolls(tester), 2);
        expect(_fieldWhole(tester), isTrue);
        for (var kb = 140.0; kb >= 0; kb -= 20) {
          _window(tester, const Size(844, 390), keyboard: kb);
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.pumpAndSettle();
        expect(_scrolls(tester), 1);
        expect(_fieldWhole(tester), isTrue);
      });
      expect(errors, isEmpty);
    });

    testWidgets('the focus moving to a taller field brings the dialog to '
        'scroll whole when only the shorter one fitted', (tester) async {
      addTearDown(tester.view.reset);
      final errors = await _errors(() async {
        _window(tester, const Size(844, 390));
        await open(tester, fields: 2, helperFrom: 1);
        // Room for the first field and 10 px, less than the second, which
        // has a help line under it.
        final field = tester.getRect(_typing).height;
        final dialog = tester.getRect(
          find
              .ancestor(
                of: find.text('Rename'),
                matching: find.byType(Material),
              )
              .first,
        );
        final body = tester.getRect(
          find.ancestor(of: _typing, matching: find.byType(Scrollable)).last,
        );
        final room = dialog.height - body.height + field + 10;
        _window(tester, const Size(844, 390), keyboard: 390 - 24 - 48 - room);
        await tester.pumpAndSettle();
        expect(_scrolls(tester), 1);
        expect(_fieldWhole(tester), isTrue);
        await tester.showKeyboard(find.byType(TextField).at(1));
        await tester.pumpAndSettle();
        expect(tester.getRect(_typing).height, greaterThan(field + 10));
        expect(_fieldWhole(tester), isTrue);
      });
      expect(errors, isEmpty);
    });

    // At twice the text size a field with a help line is taller than its
    // text line and the margin a field keeps, so the dialog brings the
    // whole field up itself as the keyboard rises and as the focus moves.
    testWidgets('×2 text, a field with a help line: shown whole as the '
        'keyboard rises a step a frame, and when a lower one is focused', (
      tester,
    ) async {
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final errors = await _errors(() async {
        _window(tester, const Size(844, 390));
        await open(tester, fields: 3, helper: true);
        for (var kb = 10.0; kb <= 160; kb += 10) {
          _window(tester, const Size(844, 390), keyboard: kb);
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.pumpAndSettle();
        expect(_scrolls(tester), 2);
        expect(_fieldWhole(tester), isTrue);
        await tester.showKeyboard(find.byType(TextField).at(2));
        await tester.pumpAndSettle();
        expect(_fieldWhole(tester), isTrue);
      });
      expect(errors, isEmpty);
    });

    // Where the field already fits whole, nothing changes: the title and
    // actions stay and only the body scrolls.
    for (final (size, bar, keyboard) in [
      (const Size(390, 844), 24.0, 300.0),
      (const Size(360, 640), 24.0, 260.0),
      (const Size(844, 390), 0.0, 0.0),
      (const Size(844, 390), 0.0, 60.0),
      (const Size(1280, 800), 0.0, 300.0),
    ]) {
      testWidgets('${size.width.toInt()}×${size.height.toInt()} with a '
          '${keyboard.toInt()} px keyboard: the field fits, only the body '
          'scrolls', (tester) async {
        addTearDown(tester.view.reset);
        final errors = await _errors(() async {
          _window(tester, size, bottomBar: bar);
          await open(tester);
          _window(tester, size, bottomBar: bar, keyboard: keyboard);
          await tester.pumpAndSettle();
          expect(_scrolls(tester), 1);
          expect(_fieldWhole(tester), isTrue);
        });
        expect(errors, isEmpty);
      });
    }

    // The card's device geometries: the keyboard over no bottom bar.
    for (final (size, keyboard, locale) in [
      (const Size(844, 390), 160.0, 'en'),
      (const Size(844, 390), 160.0, 'zh'),
      (const Size(844, 390), 200.0, 'en'),
      (const Size(640, 360), 140.0, 'en'),
      (const Size(560, 360), 120.0, 'zh'),
    ]) {
      testWidgets('Add provider at ${size.width.toInt()}×'
          '${size.height.toInt()} with a ${keyboard.toInt()} px keyboard, '
          '$locale: the field being typed in shows whole', (tester) async {
        // 560×360 is below Buddy's least window, which the app now covers
        // with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
        // with the view off it keeps testing the dialog's own layout there.
        debugMinimumSizeGateEnabled = false;
        addTearDown(() => debugMinimumSizeGateEnabled = true);
        final errors = await _errors(() async {
          final c = await pumpApp(
            tester,
            size: size,
            padding: const FakeViewPadding(top: 24),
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
            final state = (element as StatefulElement).state as ScrollableState;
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
          await _pumps(tester);
          await tester.tap(add);
          await _pumps(tester);
          await tester.showKeyboard(find.byType(TextField).first);
          tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
          await _pumps(tester);
          expect(_fieldWhole(tester), isTrue);
          tester.view.viewInsets = FakeViewPadding.zero;
          await _pumps(tester);
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 2));
        });
        expect(errors, isEmpty);
      });
    }
  });

  // The checker's findings on the first build (ChkSet86): the field moved
  // to could end hidden, a keyboard going down in one step flashed the
  // whole-scroll, an 8 px band cut the field, and in the body's own view
  // nothing brought the field back once the dialog's padding had followed
  // the keyboard up.
  group('SET-46.3 A, after the check', () {
    /// A phone as a device reports it: the keyboard over the [bar] at the
    /// bottom, which dart:ui then gives as no padding.
    void insets(WidgetTester tester, double top, double bar, double kb) {
      tester.view.viewInsets = FakeViewPadding(bottom: kb);
      tester.view.padding = FakeViewPadding(
        top: top,
        bottom: (bar - kb).clamp(0, bar),
      );
    }

    /// Settings' Providers & models in a [size] window with [top] and
    /// [bar] bars, the page's list scrolled to [target].
    Future<AppLocalizations> providers(
      WidgetTester tester,
      Finder Function(AppLocalizations l10n) target, {
      required Size size,
      required String locale,
      double top = 24,
      double bar = 0,
    }) async {
      final l10n = lookupAppLocalizations(Locale(locale));
      final c = await pumpApp(
        tester,
        size: size,
        padding: FakeViewPadding(top: top, bottom: bar),
        locale: Locale(locale),
      );
      c.read(routerProvider).go('/settings/providers');
      for (var i = 0; i < 12; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      final page = tester.state<ScrollableState>(find.byType(Scrollable).first);
      final want = target(l10n);
      while (want.evaluate().isEmpty &&
          page.position.pixels < page.position.maxScrollExtent) {
        page.position.jumpTo(page.position.pixels + 100);
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.ensureVisible(want.first);
      await _pumps(tester);
      return l10n;
    }

    /// Add model on the provider "Test", its Display name focused.
    Future<void> addModel(WidgetTester tester, AppLocalizations l10n) async {
      if (find.text(l10n.providerModel).evaluate().isEmpty) {
        await tester.tap(find.text('Test').first);
        await _pumps(tester);
      }
      await tester.ensureVisible(find.text(l10n.providerModel).first);
      await _pumps(tester);
      await tester.tap(find.text(l10n.providerModel).first);
      await _pumps(tester);
      await tester.showKeyboard(_fields.first);
      await _pumps(tester);
    }

    /// Manage tags, its New tag name focused.
    Future<void> manageTags(WidgetTester tester, AppLocalizations l10n) async {
      await tester.tap(findTooltip(l10n.providerManageTags));
      await _pumps(tester);
      await tester.showKeyboard(
        find.widgetWithText(TextField, l10n.providerNewTagLabel),
      );
      await _pumps(tester);
    }

    Future<void> close(WidgetTester tester) async {
      tester.view.viewInsets = FakeViewPadding.zero;
      await _pumps(tester);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
    }

    for (final locale in ['en', 'zh']) {
      testWidgets('F1: Add model on a 320×568 phone under a 270 px keyboard, '
          'Display name and then the last field shown whole, $locale', (
        tester,
      ) async {
        final errors = await _errors(() async {
          final l10n = await providers(
            tester,
            (_) => find.text('Test'),
            size: const Size(320, 568),
            locale: locale,
            bar: 48,
          );
          await addModel(tester, l10n);
          insets(tester, 24, 48, 270);
          await _pumps(tester);
          expect(_fieldWhole(tester), isTrue);
          await tester.showKeyboard(_fields.last);
          await _pumps(tester);
          expect(_fieldWhole(tester), isTrue);
          await close(tester);
        });
        expect(errors, isEmpty);
      });
    }

    testWidgets('F2: a keyboard going down in one step, the bar coming back: '
        'no frame scrolls whole and the body stays where it was', (
      tester,
    ) async {
      final errors = await _errors(() async {
        final l10n = await providers(
          tester,
          (_) => find.text('Test'),
          size: const Size(320, 568),
          locale: 'en',
          bar: 48,
        );
        await addModel(tester, l10n);
        insets(tester, 24, 48, 230);
        await _pumps(tester);
        expect(_wholeScroll, findsNothing);
        final body = tester.state<ScrollableState>(
          find
              .descendant(
                of: find.byType(FormDialog),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        body.position.jumpTo(body.position.maxScrollExtent);
        await tester.pump();
        final scrolled = body.position.pixels;
        expect(scrolled, greaterThan(0));
        insets(tester, 24, 48, 0);
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(_wholeScroll, findsNothing, reason: 'frame $i');
        }
        await _pumps(tester);
        expect(
          body.position.pixels,
          scrolled.clamp(0, body.position.maxScrollExtent),
        );
        await close(tester);
      });
      expect(errors, isEmpty);
    });

    testWidgets('F3: room for the field and 4 px, less than its 8 px inset '
        'above: the dialog scrolls whole and the field shows whole', (
      tester,
    ) async {
      addTearDown(tester.view.reset);
      final errors = await _errors(() async {
        _window(tester, const Size(844, 390));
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
                        onSubmit: () {},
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
        final field = tester.getRect(_typing).height;
        final dialog = tester.getRect(
          find
              .ancestor(
                of: find.text('Rename'),
                matching: find.byType(Material),
              )
              .first,
        );
        final body = tester.getRect(
          find.ancestor(of: _typing, matching: find.byType(Scrollable)).last,
        );
        final chrome = dialog.height - body.height - 40;
        final room = chrome + 40 + field + 4;
        for (var kb = 10.0; kb < 390 - 24 - 48 - room; kb += 10) {
          _window(tester, const Size(844, 390), keyboard: kb);
          await tester.pump(const Duration(milliseconds: 16));
        }
        _window(tester, const Size(844, 390), keyboard: 390 - 24 - 48 - room);
        await tester.pumpAndSettle();
        expect(_wholeScroll, findsOneWidget);
        expect(_fieldWhole(tester), isTrue);
        tester.view.viewInsets = FakeViewPadding.zero;
        await tester.pumpAndSettle();
      });
      expect(errors, isEmpty);
    });

    for (final (locale, steps) in [('en', 1), ('zh', 1), ('en', 13)]) {
      testWidgets('Manage tags on a 360×640 phone, a 260 px keyboard rising '
          'in $steps step(s): New tag name shown whole, the title kept, '
          '$locale', (tester) async {
        final errors = await _errors(() async {
          final l10n = await providers(
            tester,
            (l10n) => findTooltip(l10n.providerManageTags),
            size: const Size(360, 640),
            locale: locale,
            bar: 48,
          );
          await manageTags(tester, l10n);
          for (var i = 1; i <= steps; i++) {
            insets(tester, 24, 48, 260 * i / steps);
            await tester.pump(const Duration(milliseconds: 16));
          }
          await _pumps(tester);
          expect(_wholeScroll, findsNothing);
          expect(_fieldWhole(tester), isTrue);
          await close(tester);
        });
        expect(errors, isEmpty);
      });
    }

    for (final locale in ['en', 'zh']) {
      testWidgets('Manage tags on a 320×568 phone at text size 2.0 under a '
          '270 px keyboard: it scrolls whole, New tag name whole, the '
          'colours, title and actions a scroll away, $locale', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final errors = await _errors(() async {
          final l10n = await providers(
            tester,
            (l10n) => findTooltip(l10n.providerManageTags),
            size: const Size(320, 568),
            locale: locale,
            bar: 48,
          );
          await manageTags(tester, l10n);
          insets(tester, 24, 48, 270);
          await _pumps(tester);
          expect(_wholeScroll, findsOneWidget);
          expect(_fieldWhole(tester), isTrue);
          for (final target in [
            find.descendant(
              of: find.byType(FormDialog),
              matching: find.text(l10n.providerManageTags),
            ),
            find.widgetWithText(TextButton, l10n.providerActionClose),
            find.widgetWithText(FilledButton, l10n.providerActionAddTag),
          ]) {
            await tester.ensureVisible(target);
            await _pumps(tester);
            final shown = tester.getRect(target);
            expect(shown.top, greaterThanOrEqualTo(24));
            expect(shown.bottom, lessThanOrEqualTo(568 - 270));
          }
          await close(tester);
        });
        expect(errors, isEmpty);
      });
    }

    testWidgets('Add provider at 844×390, an 80 px keyboard rising a step a '
        'frame: Display name shown whole', (tester) async {
      final errors = await _errors(() async {
        final l10n = await providers(
          tester,
          (_) => find.byKey(const Key('addLanguageProvider')),
          size: const Size(844, 390),
          locale: 'en',
        );
        expect(l10n.localeName, 'en');
        await tester.tap(find.byKey(const Key('addLanguageProvider')));
        await _pumps(tester);
        await tester.showKeyboard(find.byType(TextField).first);
        await _pumps(tester);
        for (var kb = 8.0; kb <= 80; kb += 8) {
          insets(tester, 24, 0, kb);
          await tester.pump(const Duration(milliseconds: 16));
        }
        await _pumps(tester);
        expect(_fieldWhole(tester), isTrue);
        await close(tester);
      });
      expect(errors, isEmpty);
    });
  });
}

/// A text field that says "Too short" under it while it holds one letter,
/// with a help line under it when asked.
class _CheckedField extends StatefulWidget {
  const _CheckedField({
    required this.autofocus,
    required this.index,
    required this.helper,
  });

  final bool autofocus;
  final int index;

  /// A help line under the field, which makes its box taller.
  final bool helper;

  @override
  State<_CheckedField> createState() => _CheckedFieldState();
}

class _CheckedFieldState extends State<_CheckedField> {
  var _short = false;

  @override
  Widget build(BuildContext context) => TextField(
    autofocus: widget.autofocus,
    onChanged: (text) => setState(() => _short = text.length == 1),
    decoration: InputDecoration(
      labelText: 'Name ${widget.index + 1}',
      helperText: widget.helper ? 'Shown in the list of names' : null,
      errorText: _short ? 'Too short' : null,
    ),
  );
}
