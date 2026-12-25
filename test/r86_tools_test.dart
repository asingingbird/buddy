import 'dart:math' as math;

import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/weather/weather_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter/rendering.dart' show RenderEditable;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/side_app.dart';

/// The field's box on screen, and the part of it its scroll views show.
(Rect, Rect) _shown(WidgetTester tester, Finder finder) {
  final box = tester.renderObject<RenderBox>(finder);
  final rect = box.localToGlobal(Offset.zero) & box.size;
  var shown = rect;
  RenderObject child = box;
  for (var up = box.parent; up != null; child = up, up = up.parent) {
    final clip = up.describeApproximatePaintClip(child);
    if (clip == null) continue;
    shown = shown.intersect(
      MatrixUtils.transformRect(up.getTransformTo(null), clip),
    );
  }
  return (rect, shown);
}

/// Lookup with the on-screen keyboard up in a short window, such as a phone on
/// its side: a 250 px keyboard in a window 384 px tall or less left the page
/// 78 px or less under the top bar, and the search row, 85 px with its gaps,
/// overflowed (by 7 px at 384) at the default text size, cutting the field
/// you type in (`dictionary_screen.dart:283`). Now the row keeps its height
/// and shows its middle in the room left: the field whole where it fits, its
/// caret's line where not; with room for the row nothing moves.
///
/// The real app and shell; the fonts a phone draws with.
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  final field = find.descendant(
    of: find.byType(DictionaryScreen),
    matching: find.byType(TextField),
  );

  for (final locale in const [Locale('en'), Locale('zh')]) {
    // Phones on their side: beside the side rail, and a 568×320 one with
    // the bottom bar.
    for (final window in const [
      Size(800, 384),
      Size(800, 360),
      Size(640, 360),
      Size(800, 336),
      Size(568, 320),
    ]) {
      testWidgets('a 250 px keyboard in a ${window.width.toInt()}×'
          '${window.height.toInt()} window: nothing overflows, and Lookup\'s '
          'field shows whole where the room allows, its caret always, '
          '${locale.languageCode}', (tester) async {
        final c = await pumpApp(
          tester,
          size: window,
          padding: FakeViewPadding.zero,
          locale: locale,
        );
        await go(tester, c, '/dictionary');
        await tester.tap(field);
        await tester.pump();
        tester.view.viewInsets = const FakeViewPadding(bottom: 250);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final (rect, shown) = _shown(tester, field);
        final topBar = tester.getRect(
          find.descendant(
            of: find.byType(DictionaryScreen),
            matching: find.byType(AppBar),
          ),
        );
        final room = window.height - 250 - topBar.bottom;
        expect(shown.height, closeTo(math.min(rect.height, room), 0.5));
        final editable = tester.renderObject<RenderEditable>(
          find.descendant(
            of: field,
            matching: find.byWidgetPredicate(
              (widget) => widget.runtimeType.toString() == '_Editable',
            ),
          ),
        );
        final caret = MatrixUtils.transformRect(
          editable.getTransformTo(null),
          editable.getLocalRectForCaret(editable.selection!.extent),
        );
        if (room >= caret.height) {
          expect(caret.top, greaterThanOrEqualTo(shown.top - 0.5));
          expect(caret.bottom, lessThanOrEqualTo(shown.bottom + 0.5));
        } else {
          // Shorter than a line: what shows is the caret's line.
          expect(caret.top, lessThanOrEqualTo(shown.top + 0.5));
          expect(caret.bottom, greaterThanOrEqualTo(shown.bottom - 0.5));
        }
        // Typing still goes into it.
        await tester.enterText(field, 'water');
        await tester.pump();
        expect(find.text('water'), findsOneWidget);
      });
    }
  }

  testWidgets('with room for it, the search row and the page under it stay '
      'where they were', (tester) async {
    final c = await pumpApp(
      tester,
      size: const Size(390, 844),
      padding: FakeViewPadding.zero,
    );
    await go(tester, c, '/dictionary');
    final (rect, shown) = _shown(tester, field);
    expect(shown, rect);
    // The field 8 px under the 56 px top bar (the layer rule; 16 px before),
    // the app's 36 px search box (owner, 2026-12-01, BD-SEARCH-HEIGHT C; it
    // was 53), the 36 px Look up and its 12 px gap after it.
    expect(rect, const Rect.fromLTRB(16, 64, 326, 100));
    final l10n = AppLocalizations.of(tester.element(field));
    expect(
      tester.getTopLeft(find.text(l10n.dictionaryExploreHint)).dy,
      greaterThan(rect.bottom),
    );
  });

  /// Weather's city row has Lookup's shape and overflowed the same way
  /// (`weather_screen.dart:152`): 7 to 71 px with a 250 px keyboard, and
  /// 5 px on an 800×360 phone on its side under its status bar, beside its
  /// button bar, with a 200 px keyboard. It takes Lookup's fix.
  group('Weather', () {
    final city = find.descendant(
      of: find.byType(WeatherScreen),
      matching: find.byType(TextField),
    );

    for (final locale in const [Locale('en'), Locale('zh')]) {
      for (final (window, padding, keyboard) in const [
        (Size(800, 384), FakeViewPadding.zero, 250.0),
        (Size(800, 360), FakeViewPadding.zero, 250.0),
        (Size(640, 360), FakeViewPadding.zero, 250.0),
        (Size(800, 336), FakeViewPadding.zero, 250.0),
        (Size(568, 320), FakeViewPadding.zero, 250.0),
        (Size(800, 360), FakeViewPadding(top: 24, right: 48), 200.0),
      ]) {
        testWidgets('a ${keyboard.toInt()} px keyboard in a '
            '${window.width.toInt()}×${window.height.toInt()} window'
            '${padding.top > 0 ? ' under a status bar, beside a button bar' : ''}'
            ': nothing overflows, the city field shows whole where the room '
            'allows, its caret always, ${locale.languageCode}', (tester) async {
          final c = await pumpApp(
            tester,
            size: window,
            padding: padding,
            locale: locale,
          );
          await go(tester, c, '/weather');
          await tester.tap(city);
          await tester.pump();
          tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final (rect, shown) = _shown(tester, city);
          final topBar = tester.getRect(
            find.descendant(
              of: find.byType(WeatherScreen),
              matching: find.byType(AppBar),
            ),
          );
          final room = window.height - keyboard - topBar.bottom;
          expect(shown.height, closeTo(math.min(rect.height, room), 0.5));
          final editable = tester.renderObject<RenderEditable>(
            find.descendant(
              of: city,
              matching: find.byWidgetPredicate(
                (widget) => widget.runtimeType.toString() == '_Editable',
              ),
            ),
          );
          final caret = MatrixUtils.transformRect(
            editable.getTransformTo(null),
            editable.getLocalRectForCaret(editable.selection!.extent),
          );
          if (room >= caret.height) {
            expect(caret.top, greaterThanOrEqualTo(shown.top - 0.5));
            expect(caret.bottom, lessThanOrEqualTo(shown.bottom + 0.5));
          } else {
            expect(caret.top, lessThanOrEqualTo(shown.top + 0.5));
            expect(caret.bottom, greaterThanOrEqualTo(shown.bottom - 0.5));
          }
          await tester.enterText(city, 'Kyoto');
          await tester.pump();
          expect(find.text('Kyoto'), findsOneWidget);
        });
      }
    }

    testWidgets('with room for it, the city row and the page under it stay '
        'where they were', (tester) async {
      final c = await pumpApp(
        tester,
        size: const Size(390, 844),
        padding: FakeViewPadding.zero,
      );
      await go(tester, c, '/weather');
      final (rect, shown) = _shown(tester, city);
      expect(shown, rect);
      // The row 8 px under the 56 px top bar and the page right under it,
      // its own 16 px above its first card (the layer rule; the row had
      // 16 px above and below it before), the app's 36 px search box
      // (owner, 2026-12-01, BD-SEARCH-HEIGHT C; it was 53), the 36 px Get
      // weather and its 12 px gap after it.
      expect(rect, const Rect.fromLTRB(16, 64, 326, 100));
      final pages = [
        for (final e
            in find
                .descendant(
                  of: find.byType(WeatherScreen),
                  matching: find.byType(Scrollable),
                )
                .evaluate())
          tester.getRect(find.byWidget(e.widget)),
      ];
      expect(pages, contains(const Rect.fromLTRB(0, 100, 390, 768)));
    });
  });
}
