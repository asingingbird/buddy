import 'dart:io';

import 'package:buddy/features/convert/currency_identity.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';

/// A currency's flag or official mark is a graphic, as an icon is
/// (DESIGN.md: ordinary icons are a fixed size, whatever the text size): it
/// keeps its box at every system text scale and is drawn whole in it. Before,
/// the flag emoji took the system text scale inside its fixed box, so on an
/// Android 15 emulator at ×1.5 its foot was trimmed and at ×2 only its top
/// strip showed, in Convert's From/To fields (20 px) and the currency picker
/// (24 px).
///
/// The bundled Twemoji flag font (the one Linux draws flags with) and the
/// fonts a phone draws text with (support/real_fonts.dart), for the glyphs'
/// real heights.
void main() {
  setUpAll(() async {
    final twemoji = FontLoader('TwemojiFlags')
      ..addFont(
        Future.value(
          ByteData.sublistView(
            File('assets/fonts/TwemojiMozilla.ttf').readAsBytesSync(),
          ),
        ),
      );
    await twemoji.load();
    await loadRealFonts();
  });

  // Flags (USD, AED, FOK as in the emulator run), two official marks and a
  // regional one.
  const codes = ['USD', 'AED', 'FOK', 'BTC', 'LTC', 'XOF'];

  for (final size in const [20.0, 24.0]) {
    for (final scale in const [1.0, 1.5, 2.0, 3.12]) {
      testWidgets('a ${size.toInt()} px currency identity is drawn whole in '
          'its box at OS text ×$scale', (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: Scaffold(
                body: Column(
                  children: [
                    for (final code in codes)
                      CurrencyIdentity(code, key: ValueKey(code), size: size),
                  ],
                ),
              ),
            ),
          ),
        );
        for (final code in codes) {
          final identity = find.byKey(ValueKey(code));
          final box = tester.getRect(identity);
          expect(box.size, Size.square(size), reason: code);
          final text = find.descendant(
            of: identity,
            matching: find.byType(RichText),
          );
          for (final element in text.evaluate()) {
            final paragraph = element.renderObject! as RenderParagraph;
            expect(
              paragraph.textSize.height,
              lessThanOrEqualTo(paragraph.size.height + 0.01),
              reason: '$code: cut at the foot',
            );
            expect(
              paragraph.textSize.width,
              lessThanOrEqualTo(paragraph.size.width + 0.01),
              reason: '$code: cut at the side',
            );
            final drawn = tester.getRect(find.byWidget(element.widget));
            expect(drawn.top, greaterThanOrEqualTo(box.top - 0.01));
            expect(drawn.bottom, lessThanOrEqualTo(box.bottom + 0.01));
            expect(drawn.left, greaterThanOrEqualTo(box.left - 0.01));
            expect(drawn.right, lessThanOrEqualTo(box.right + 0.01));
          }
        }
        expect(tester.takeException(), isNull);
      });
    }
  }
}
