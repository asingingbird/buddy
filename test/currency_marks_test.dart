import 'dart:ui' show PictureRecorder;

import 'package:buddy/features/convert/currency_identity.dart';
import 'package:buddy/features/convert/currency_marks.dart';
import 'package:buddy/ui/currency_identity_palette.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// The currencies Convert lists without a flag are painted vectors, a fixed
/// size in both themes and at any text scale: BTC, BCH and LTC their
/// official marks, and the five that several countries or territories share
/// (XOF, XAF, XCD, XPF, XCG) Buddy's regional marks (owner, 2026-11-26,
/// Everyday currencies B). Convert lists no other currency without a flag.
void main() {
  const marked = ['BTC', 'BCH', 'LTC', 'XAF', 'XOF', 'XCD', 'XPF', 'XCG'];

  test('only the three official and five regional marks are painted, '
      'each its own', () {
    expect(CurrencyMarkPainter.codes, unorderedEquals(marked));
    // Distinct identities, so the picker and marquee keep all eight.
    expect(marked.map(CurrencyIdentity.identityKey).toSet(), marked.toSet());
    expect(CurrencyIdentity.identityKey('ZZQ'), 'ZZQ');
  });

  for (final dark in [false, true]) {
    for (final size in const [16.0, 24.0, 48.0]) {
      testWidgets('marks keep ${size}px at text ×3, dark=$dark', (
        tester,
      ) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: dark ? ThemeData.dark() : ThemeData.light(),
            home: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(3)),
              child: Scaffold(
                body: Wrap(
                  children: [
                    for (final c in marked)
                      CurrencyIdentity(c, key: ValueKey(c), size: size),
                  ],
                ),
              ),
            ),
          ),
        );
        for (final c in marked) {
          expect(
            tester.getSize(find.byKey(ValueKey(c))),
            Size.square(size),
            reason: c,
          );
          expect(
            find.descendant(
              of: find.byKey(ValueKey(c)),
              matching: find.byType(RichText),
            ),
            findsNothing,
            reason: '$c is painted, not text',
          );
          final painter = tester
              .widget<CustomPaint>(
                find.descendant(
                  of: find.byKey(ValueKey(c)),
                  matching: find.byType(CustomPaint),
                ),
              )
              .painter!;
          expect(painter, isA<CurrencyMarkPainter>());
          expect((painter as CurrencyMarkPainter).dark, dark);
        }
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('a mark is out of the semantics tree', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: CurrencyIdentity('BTC'))),
    );
    expect(find.bySemanticsLabel(RegExp('BTC|Bitcoin')), findsNothing);
    handle.dispose();
  });

  testWidgets('each mark paints something distinct inside its disc', (
    tester,
  ) async {
    // Rasterise each mark's centre box: no two currencies share a picture.
    final seen = <String>{};
    for (final c in marked) {
      final recorder = PictureRecorder();
      CurrencyMarkPainter(c).paint(Canvas(recorder), const Size(48, 48));
      final image = await tester.runAsync(
        () => recorder.endRecording().toImage(48, 48),
      );
      final bytes = (await tester.runAsync(() => image!.toByteData()))!;
      final key = bytes.buffer.asUint8List().join(',');
      expect(seen.add(key), isTrue, reason: c);
    }
  });

  for (final dark in [false, true]) {
    testWidgets('each mark keeps its disc\'s colour, dark=$dark', (
      tester,
    ) async {
      for (final (code, disc) in const [
        ('BTC', CurrencyIdentityPalette.bitcoin),
        ('BCH', CurrencyIdentityPalette.cash),
        ('LTC', CurrencyIdentityPalette.litecoin),
        ('XAF', CurrencyIdentityPalette.centralAfrica),
        ('XOF', CurrencyIdentityPalette.westAfrica),
        ('XCD', CurrencyIdentityPalette.caribbean),
        ('XPF', CurrencyIdentityPalette.pacific),
        // XCG keeps its purple (owner, 2026-11-26).
        ('XCG', CurrencyIdentityPalette.antilles),
      ]) {
        final recorder = PictureRecorder();
        CurrencyMarkPainter(
          code,
          dark: dark,
        ).paint(Canvas(recorder), const Size(48, 48));
        final image = await tester.runAsync(
          () => recorder.endRecording().toImage(48, 48),
        );
        final bytes = (await tester.runAsync(() => image!.toByteData()))!;
        // The disc inside its rim, above the emblem, as 0xAARRGGBB.
        const i = (5 * 48 + 24) * 4;
        final pixel =
            bytes.getUint8(i + 3) << 24 |
            bytes.getUint8(i) << 16 |
            bytes.getUint8(i + 1) << 8 |
            bytes.getUint8(i + 2);
        expect(pixel, disc.toARGB32(), reason: code);
      }
    });
  }
}
