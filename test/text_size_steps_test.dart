import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/settings/general_settings_screen.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r26_ui_setb_test.dart' show pumpGeneral, setBTheme, setBWindow;
import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// Settings › General › Text size's Smaller text and Larger text (owner,
/// 2026-11-26: "it's really hard to drag the font size to a desired number
/// like 15.1 … add a -/+ button under the slider, next to reset to
/// default"): one slider step at a press, to the very sizes the slider
/// gives, off at the ends, saved, at the end of Reset to default's line.
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  final smaller = find.widgetWithIcon(IconButton, AppIcons.textSmaller);
  final larger = find.widgetWithIcon(IconButton, AppIcons.textLarger);

  /// The screen over [db] with the theme at the default size, Text size
  /// [textSize] set first.
  Future<ProviderContainer> pumpOver(
    WidgetTester tester,
    AppDatabase db, {
    double textSize = UiTextSizeNotifier.defaultSize,
  }) async {
    setBWindow(tester, width: 390, height: 2000);
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    await tester.runAsync(
      () => container.read(uiTextSizeProvider.notifier).set(textSize),
    );
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const GeneralSettingsScreen(),
        theme: setBTheme(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      larger,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    return container;
  }

  Future<String?> stored(WidgetTester tester, AppDatabase db) async {
    final row = await tester.runAsync(
      () => (db.select(
        db.appMeta,
      )..where((m) => m.key.equals('ui.textSize'))).getSingleOrNull(),
    );
    return row?.value;
  }

  group('a press', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    testWidgets('Larger text takes 14.0 to 14.1 and Smaller text back, the '
        'readout and the slider with it, each saved', (tester) async {
      final c = await pumpOver(tester, db);
      double size() => c.read(uiTextSizeProvider);
      await tester.tap(larger);
      await tester.pumpAndSettle();
      expect(size().toStringAsFixed(1), '14.1');
      expect(find.text('14.1'), findsOneWidget);
      expect(tester.widget<Slider>(find.byType(Slider)).value, size());
      expect(await stored(tester, db), '${size()}');
      await tester.tap(smaller);
      await tester.pump();
      await tester.tap(smaller);
      await tester.pumpAndSettle();
      expect(size(), 13.9);
      expect(find.text('13.9'), findsOneWidget);
      expect(await stored(tester, db), '13.9');
    });

    testWidgets('each press gives the very size the slider gives one step '
        'away, across the whole range', (tester) async {
      final c = await pumpOver(tester, db, textSize: 10);
      double size() => c.read(uiTextSizeProvider);
      // The slider's own sizes, step by step with its arrow key from 10.
      // The slider's own focus, the one its arrow keys work in.
      Focus.of(
        tester.element(
          find.byElementPredicate(
            (e) =>
                e.widget.runtimeType.toString() == '_SliderRenderObjectWidget',
          ),
        ),
      ).requestFocus();
      await tester.pump();
      final steps = [size()];
      for (var i = 0; i < UiTextSizeNotifier.divisions; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        steps.add(size());
      }
      expect(steps.first, 10);
      expect(steps.last, 20);
      expect(steps.toSet(), hasLength(101), reason: 'one size per step');
      for (var i = 0; i < steps.length; i++) {
        for (final (button, to) in [(larger, i + 1), (smaller, i - 1)]) {
          if (to < 0 || to >= steps.length) continue;
          c.read(uiTextSizeProvider.notifier).set(steps[i]).ignore();
          await tester.pump();
          await tester.tap(button);
          await tester.pump();
          // The same double, not one that only reads the same.
          expect(size(), steps[to], reason: 'from ${steps[i]}');
        }
      }
    });

    testWidgets('between two steps it steps from the one the readout shows', (
      tester,
    ) async {
      final c = await pumpOver(tester, db, textSize: 15.04);
      double size() => c.read(uiTextSizeProvider);
      expect(find.text('15.0'), findsOneWidget);
      await tester.tap(larger);
      await tester.pumpAndSettle();
      expect(size(), UiTextSizeNotifier.atDivision(51));
      expect(size().toStringAsFixed(1), '15.1');
      c.read(uiTextSizeProvider.notifier).set(15.04).ignore();
      await tester.pumpAndSettle();
      await tester.tap(smaller);
      await tester.pumpAndSettle();
      expect(size().toStringAsFixed(1), '14.9');
      // Nearer the next step up, where rounding down would differ: the
      // readout says 15.1, so Larger text gives 15.2 and Smaller 15.0.
      c.read(uiTextSizeProvider.notifier).set(15.06).ignore();
      await tester.pumpAndSettle();
      expect(find.text('15.1'), findsOneWidget);
      await tester.tap(larger);
      await tester.pumpAndSettle();
      expect(size(), UiTextSizeNotifier.atDivision(52));
      expect(size().toStringAsFixed(1), '15.2');
      c.read(uiTextSizeProvider.notifier).set(15.06).ignore();
      await tester.pumpAndSettle();
      await tester.tap(smaller);
      await tester.pumpAndSettle();
      expect(size(), UiTextSizeNotifier.atDivision(50));
      expect(size().toStringAsFixed(1), '15.0');
    });

    for (final (end, off, on) in [
      (UiTextSizeNotifier.minSize, smaller, larger),
      (UiTextSizeNotifier.maxSize, larger, smaller),
    ]) {
      testWidgets('at $end one is off and the other on', (tester) async {
        final c = await pumpOver(tester, db, textSize: end);
        expect(tester.widget<IconButton>(off).onPressed, isNull);
        expect(tester.widget<IconButton>(on).onPressed, isNotNull);
        await tester.tap(off, warnIfMissed: false);
        await tester.pumpAndSettle();
        expect(c.read(uiTextSizeProvider), end);
        final semantics = tester.ensureSemantics();
        expect(
          tester.getSemantics(off),
          isSemantics(isButton: true, hasEnabledState: true, isEnabled: false),
        );
        semantics.dispose();
      });
    }

    testWidgets('one step in from an end turns it back on', (tester) async {
      final c = await pumpOver(tester, db, textSize: 19.9);
      await tester.tap(larger);
      await tester.pumpAndSettle();
      expect(c.read(uiTextSizeProvider), 20);
      expect(tester.widget<IconButton>(larger).onPressed, isNull);
      await tester.tap(smaller);
      await tester.pumpAndSettle();
      expect(c.read(uiTextSizeProvider).toStringAsFixed(1), '19.9');
      expect(tester.widget<IconButton>(larger).onPressed, isNotNull);
    });
  });

  group('names', () {
    for (final (locale, less, more) in [
      (const Locale('en'), 'Smaller text', 'Larger text'),
      (const Locale('zh'), '调小文字', '调大文字'),
    ]) {
      testWidgets('tooltips and screen-reader names (${locale.languageCode})', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        await pumpGeneral(tester, width: 390, height: 1600, locale: locale);
        for (final (button, name) in [(smaller, less), (larger, more)]) {
          expect(tester.widget<IconButton>(button).tooltip, name);
          expect(
            tester.getSemantics(button),
            // Named by its tooltip, as the app's other icon buttons.
            isSemantics(
              tooltip: name,
              isButton: true,
              hasEnabledState: true,
              isEnabled: true,
              hasTapAction: true,
            ),
          );
        }
        semantics.dispose();
      });
    }
  });

  group('the row', () {
    for (final width in [390.0, 1280.0]) {
      for (final locale in const [Locale('en'), Locale('zh')]) {
        for (final scale in [1.0, 2.0]) {
          testWidgets(
            'Reset to default at the start, the buttons at the end '
            '(${width.toInt()} px, ${locale.languageCode}, OS text ×$scale)',
            (tester) async {
              final l10n = await pumpGeneral(
                tester,
                width: width,
                height: 2400,
                scale: scale,
                locale: locale,
              );
              expect(tester.takeException(), isNull);
              final hint = tester.getRect(find.text(l10n.textSizeHint));
              final label = tester.getRect(
                find.text(l10n.actionResetToDefault),
              );
              final reset = tester.getRect(
                find.ancestor(
                  of: find.text(l10n.actionResetToDefault),
                  matching: find.byType(TextButton),
                ),
              );
              final readout = tester.getRect(find.text('14.0'));
              final less = tester.getRect(smaller);
              final more = tester.getRect(larger);
              // Reset to default's label keeps its line under the hint.
              expect(label.left, closeTo(hint.left, 0.5));
              // The two 48 px buttons side by side, Larger text's target
              // ending where the readout above ends, on the card's text edge.
              expect(less.size, const Size(48, 48));
              expect(more.size, const Size(48, 48));
              expect(less.right, closeTo(more.left, 0.5));
              expect(less.top, closeTo(more.top, 0.5));
              expect(more.right, closeTo(readout.right, 0.5));
              expect(reset.overlaps(less), isFalse);
              // On Reset to default's line where both fit, else on a line of
              // their own under it.
              final room = readout.right - hint.left;
              final fits = reset.width + 8 + less.width + more.width <= room;
              if (fits) {
                expect(more.center.dy, closeTo(reset.center.dy, 0.5));
              } else {
                expect(more.top, greaterThanOrEqualTo(reset.bottom - 0.5));
              }
            },
          );
        }
      }
    }

    testWidgets('at 390 px and OS text ×2 English takes the line, so the '
        'buttons go under it, still at the end', (tester) async {
      final l10n = await pumpGeneral(
        tester,
        width: 390,
        height: 2400,
        scale: 2,
      );
      final reset = tester.getRect(
        find.ancestor(
          of: find.text(l10n.actionResetToDefault),
          matching: find.byType(TextButton),
        ),
      );
      final more = tester.getRect(larger);
      expect(more.top, closeTo(reset.bottom, 0.5));
      expect(more.right, closeTo(tester.getRect(find.text('14.0')).right, 0.5));
    });

    testWidgets('at 390 px and OS text ×1 they share Reset to default\'s '
        'line', (tester) async {
      final l10n = await pumpGeneral(tester, width: 390, height: 1600);
      final reset = tester.getRect(
        find.ancestor(
          of: find.text(l10n.actionResetToDefault),
          matching: find.byType(TextButton),
        ),
      );
      expect(tester.getRect(smaller).center.dy, closeTo(reset.center.dy, 0.5));
    });
  });

  test('the slider keeps 0.1 steps from 10 to 20', () {
    expect(UiTextSizeNotifier.divisions, 100);
    expect(UiTextSizeNotifier.atDivision(0), 10);
    expect(UiTextSizeNotifier.atDivision(100), 20);
    expect(UiTextSizeNotifier.atDivision(-1), 10);
    expect(UiTextSizeNotifier.atDivision(101), 20);
    expect(UiTextSizeNotifier.divisionOf(9), 0);
    expect(UiTextSizeNotifier.divisionOf(21), 100);
  });
}
