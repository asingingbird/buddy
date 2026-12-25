import 'dart:ui' as ui;

import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';

/// The owner's TR-44.3 A (2026-11-25): a translation's lines are set 1.05 of
/// its size apart, tighter than a font's own height, and its text is clipped
/// to its plate, so the accent on a capital in its first line (Á, É, Ü) was
/// cut flat, by 0.08 of the size in Roboto. Since the owner's REG-315.3 B
/// (2026-11-28) every text is laid out and fitted at 1.05 of its size a
/// line, and the plate of text with a marked capital grows by its marks'
/// room (overlayMarksRoom, overlayHoldingMarks): counted in the text's own
/// height, such a translation never fitted its box on one line.
///
/// The overlay names no font, and the test font has no accents: drawn in
/// Roboto, as on Android ([debugOverlayFontFamily]).
void main() {
  setUpAll(loadRealFonts);
  setUp(() => debugOverlayFontFamily = 'Roboto');
  tearDown(() => debugOverlayFontFamily = null);

  /// The rows [p] inks, drawn [margin] px below the top of a picture with
  /// room above and below it: its ink's top and bottom from [p]'s own top.
  Future<(double, double)> inkRows(TextPainter p) async {
    const margin = 80;
    final recorder = ui.PictureRecorder();
    p.paint(Canvas(recorder), const Offset(0, margin + 0.0));
    final picture = recorder.endRecording();
    final width = p.width.ceil(), height = p.height.ceil() + margin * 2;
    final image = await picture.toImage(width, height);
    picture.dispose();
    final bytes = (await image.toByteData())!;
    image.dispose();
    int? top, bottom;
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        if (bytes.getUint8((y * width + x) * 4 + 3) > 40) {
          top ??= y;
          bottom = y + 1;
          break;
        }
      }
    }
    return ((top! - margin).toDouble(), (bottom! - margin).toDouble());
  }

  TextPainter laid(String text, double width, {double size = 100}) =>
      layoutOverlayText(
        text,
        fontSize: size,
        width: width,
        direction: TextDirection.ltr,
        alignment: TextAlign.start,
        color: const Color(0xFF000000),
      );

  test("a capital's accent above the first line lies in its marks' room, "
      'which is about 0.12 of the size', () async {
    final p = laid('ÉCOLE ÁREA', 1400);
    expect(p.computeLineMetrics(), hasLength(1));
    // Laid out 1.05 of its size tall, as all text is: the accent reaches
    // past its box.
    expect(p.height, closeTo(105, 0.5));
    final (top, bottom) = await inkRows(p);
    expect(top, lessThan(-3), reason: 'ink from $top');
    final room = overlayMarksRoom(p);
    expect(top, greaterThanOrEqualTo(-room.above), reason: '$room');
    expect(bottom, lessThanOrEqualTo(p.height + room.below + 0.5));
    expect(room.above + room.below, closeTo(12, 1.5));
  });

  test("the last line's descenders lie in it too, the lines stay 1.05 of the "
      'size apart, and text with no marked capital takes no room', () async {
    final p = laid('ÜBER ÁREA gjpq', 400);
    final lines = p.computeLineMetrics();
    expect(lines, hasLength(3));
    expect(lines[1].baseline - lines[0].baseline, closeTo(105, 0.5));
    expect(lines[2].baseline - lines[1].baseline, closeTo(105, 0.5));
    final (top, bottom) = await inkRows(p);
    final room = overlayMarksRoom(p);
    expect(top, greaterThanOrEqualTo(-room.above), reason: 'ink from $top');
    expect(bottom, lessThanOrEqualTo(p.height + room.below + 0.5));
    expect(overlayMarksRoom(laid('UBER AREA gjpq', 400)), (
      above: 0.0,
      below: 0.0,
    ));
  });

  test('the fit measures the same height it draws', () {
    final measured = measureOverlayText(
      'ÉCOLE',
      fontSize: 40,
      maxWidth: 400,
      direction: TextDirection.ltr,
      alignment: TextAlign.start,
      color: const Color(0xFF000000),
    );
    final drawn = layoutOverlayText(
      'ÉCOLE',
      fontSize: 40,
      width: measured.width,
      direction: TextDirection.ltr,
      alignment: TextAlign.start,
      color: const Color(0xFF000000),
    );
    expect(drawn.textHeightBehavior, measured.textHeightBehavior);
    expect(drawn.height, measured.height);
    expect(drawn.height, closeTo(42, 0.5));
  });

  test("an upright column's characters keep their cells: no marks to hold, "
      'and never clipped', () {
    final upright = layoutOverlayText(
      '春\n天',
      fontSize: 40,
      width: 44,
      direction: TextDirection.ltr,
      alignment: TextAlign.center,
      color: const Color(0xFF000000),
      vertical: true,
    );
    expect(upright.textHeightBehavior, isNull);
  });

  group("a marked translation's text and its marks inside the span its plate "
      'may take', () {
    late TextPainter p;
    late ({double above, double below}) room;
    setUp(() {
      p = laid('Écran', 400, size: 40);
      room = overlayMarksRoom(p);
    });

    double sizeOf(TextPainter p) => (p.text! as TextSpan).style!.fontSize!;

    test('stay where they are with room enough', () {
      final held = overlayHoldingMarks(p, 100, 80, 160);
      expect(identical(held.painter, p), isTrue);
      expect(held.textTop, 100);
      expect(held.from, closeTo(100 - room.above, 0.01));
      expect(held.to, closeTo(100 + p.height + room.below, 0.01));
      // Text with no marks needs no room: as it is.
      final plain = laid('Ecran', 400, size: 40);
      final unmarked = overlayHoldingMarks(plain, 100, 100, 100 + plain.height);
      expect(identical(unmarked.painter, plain), isTrue);
      expect(unmarked.textTop, 100);
    });

    for (final (side, lo, hi) in [
      ('above', 99.0, 160.0),
      ('below', 80.0, 142.0),
    ]) {
      test('are drawn smaller about their middle, as large as they still '
          'fit, where the room $side is short', () {
        final held = overlayHoldingMarks(p, 100, lo, hi);
        expect(sizeOf(held.painter), lessThan(40));
        expect(sizeOf(held.painter), greaterThan(40 * 0.85));
        expect(held.from, greaterThanOrEqualTo(lo - 0.01));
        expect(held.to, lessThanOrEqualTo(hi + 0.01));
        final heldRoom = overlayMarksRoom(held.painter);
        expect(
          held.to - held.from,
          closeTo(held.painter.height + heldRoom.above + heldRoom.below, 0.01),
        );
        expect(
          held.textTop + held.painter.height / 2,
          closeTo(100 + p.height / 2, 0.01),
        );
        // The side that is short is filled, to a pixel.
        expect(
          side == 'above' ? held.from : held.to,
          closeTo(side == 'above' ? lo : hi, 1),
        );
      });
    }

    test("keep a paragraph's line spacing when drawn smaller", () {
      final spread = layoutOverlayText(
        'Équipe de vente et du service',
        fontSize: 40,
        width: 200,
        direction: TextDirection.ltr,
        alignment: TextAlign.start,
        color: const Color(0xFF000000),
        lineHeight: 44 / 40,
      );
      final rows = spread.computeLineMetrics();
      expect(rows.length, greaterThan(1));
      final held = overlayHoldingMarks(spread, 0, 0, spread.height);
      expect(sizeOf(held.painter), lessThan(40));
      final lines = held.painter.computeLineMetrics();
      expect(lines.length, rows.length);
      expect(lines[1].baseline - lines[0].baseline, closeTo(44, 0.5));
      expect(held.textTop, closeTo(0, 0.01));
      expect(held.from, greaterThanOrEqualTo(-0.01));
      expect(held.to, lessThanOrEqualTo(spread.height + 0.01));
    });
  });
}
