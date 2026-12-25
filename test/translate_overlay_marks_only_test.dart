import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/services/ocr/ocr_text_group.dart' show OcrTextRole;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';

/// The owner's REG-313 A (2026-11-27): room for marks only in text that
/// has them. TR-44.3 A counted every translation's first ascent and last
/// descent at the font's own height, 1.17 of its size in Roboto and 1.45 in
/// Noto Sans CJK against 1.05, so no one-line translation fitted its own
/// box: a longer one wrapped under itself instead of widening onto one
/// line ("Full / name"), and at tight line pitches some Chinese labels were
/// drawn at half the size of their neighbours. A capital with a mark above
/// it (À to Þ, the capitals of Ā to Ž) or a combining mark keeps the room.
///
/// Drawn as on a phone: the overlay in Roboto with Noto Sans CJK SC behind
/// it ([debugOverlayFontFamily]); the test font's own line is 1 em, which
/// hid the wrap.
void main() {
  setUpAll(loadRealFonts);
  setUp(() => debugOverlayFontFamily = 'Roboto');
  tearDown(() => debugOverlayFontFamily = null);

  test('marks are held only where a capital carries one or a combining '
      'mark is', () {
    for (final text in [
      'ÉCOLE',
      'Über',
      'À la carte',
      'ÑANDÚ',
      'Łódź',
      'Šťastný',
      'Ÿ',
      'étude',
    ]) {
      expect(overlayTextHoldsMarks(text), isTrue, reason: text);
    }
    for (final text in [
      'Full name',
      'Email address',
      'café crème',
      'größer',
      '3×4',
      '主题',
      'テーマ',
      '테마',
      '',
    ]) {
      expect(overlayTextHoldsMarks(text), isFalse, reason: text);
    }
  });

  test('a line with no marks is laid out 1.05 of its size tall, in Latin '
      'and in Chinese, and takes no room for marks; one with a marked '
      'capital is laid out alike, its marks counted beside it', () {
    TextPainter laid(String text, Locale locale) => layoutOverlayText(
      text,
      fontSize: 100,
      width: 2000,
      direction: TextDirection.ltr,
      alignment: TextAlign.start,
      color: const Color(0xFF000000),
      locale: locale,
    );
    for (final (text, locale) in [
      ('Full name', const Locale('en')),
      ('主题', const Locale('zh')),
    ]) {
      final p = laid(text, locale);
      expect(p.textHeightBehavior, isNull, reason: text);
      expect(p.height, closeTo(105, 0.5), reason: text);
      expect(overlayMarksRoom(p), (above: 0.0, below: 0.0), reason: text);
    }
    // Since the owner's REG-315.3 B (2026-11-28) its plate, not its
    // layout, holds its marks.
    final marked = laid('ÉCOLE', const Locale('fr'));
    expect(marked.height, closeTo(105, 0.5));
    final room = overlayMarksRoom(marked);
    expect(room.above + room.below, greaterThan(5));
  });

  Future<img.Image> drawn(
    WidgetTester tester,
    Uint8List bytes,
    List<OcrBox> boxes,
    List<List<double>> obstacles,
    Size size,
    Locale locale,
  ) async {
    final key = GlobalKey<TranslateImageOverlayState>();
    await tester.pumpWidget(
      MaterialApp(
        home: TranslateImageOverlay(
          key: key,
          bytes: bytes,
          boxes: boxes,
          obstacles: obstacles,
          textLocale: locale,
          displaySize: size,
        ),
      ),
    );
    final png = await tester.runAsync<Uint8List?>(
      () => key.currentState!.exportPng(),
    );
    await tester.pumpWidget(const SizedBox());
    return img.decodePng(png!)!;
  }

  bool dark(img.Image out, int x, int y) {
    final p = out.getPixel(x, y);
    return img.getLuminanceRgb(p.r, p.g, p.b) < 110;
  }

  testWidgets('a translation longer than its one-line source widens onto one '
      'line instead of wrapping under itself', (tester) async {
    const width = 480, height = 320;
    const labels = [
      ('姓名', 'Full name'),
      ('邮箱', 'Email address'),
      ('电话', 'Phone number'),
      ('地址', 'Home address'),
      ('备注', 'Other notes'),
    ];
    List<double> norm(Rect r) => [
      r.left / width,
      r.top / height,
      r.width / width,
      r.height / height,
    ];
    final page = img.Image(width: width, height: height);
    img.fill(page, color: img.ColorRgb8(255, 255, 255));
    final rects = [
      for (var i = 0; i < labels.length; i++)
        Rect.fromLTWH(40, 30.0 + i * 60, 48, 24),
    ];
    for (final r in rects) {
      for (var x = r.left.toInt(); x < r.right; x++) {
        if ((x - r.left.toInt()) % 6 >= 4) continue;
        for (var y = r.top.toInt(); y < r.bottom; y++) {
          page.setPixelRgb(x, y, 30, 30, 30);
        }
      }
    }
    final out = await drawn(
      tester,
      img.encodePng(page),
      [
        for (final (i, r) in rects.indexed)
          OcrBox(
            box: norm(r),
            regionRect: [0.05, 0.05, 0.9, 0.9],
            sourceBoxes: [norm(r)],
            lineHeight: r.height / height,
            src: labels[i].$1,
            tgt: labels[i].$2,
            role: OcrTextRole.label,
            ink: 0xFF1E1E1E,
          ),
      ],
      [for (final r in rects) norm(r)],
      const Size(480, 320),
      const Locale('en'),
    );
    // Each translation's lines by its own label: runs of inked rows parted
    // by blank ones (none of these words has a descender). "Phone number"
    // and "Home address" don't fit one line where they may widen: they
    // wrapped before TR-44.3 A's build too. Nor does "Email address" since
    // labels start from their source's size (the owner's TR-52 A,
    // 2026-11-30): 25 px here, its matched size 20.4.
    final lines = <String, int>{};
    for (final (i, r) in rects.indexed) {
      if (i == 1 || i == 2 || i == 3) continue;
      var runs = 0;
      var inked = false;
      for (var y = r.top.toInt() - 8; y < r.top + 30; y++) {
        var row = false;
        for (var x = 0; x < width && !row; x++) {
          row = dark(out, x, y);
        }
        if (row && !inked) runs++;
        inked = row;
      }
      lines[labels[i].$2] = runs;
    }
    expect(lines, {'Full name': 1, 'Other notes': 1});
  });

  testWidgets('Chinese labels down a tight list (14 px text on 20 px rows) '
      'are drawn the same size', (tester) async {
    const labels = [
      ('Appearance', '外观'),
      ('Themes', '主题'),
      ('Editing', '编辑'),
      ('Shortcuts', '快捷键'),
      ('Accounts', '账户'),
      ('Privacy', '隐私'),
      ('Network', '网络'),
      ('Storage', '存储'),
    ];
    const width = 360, pitch = 20.0, fontSize = 14.0;
    final height = (labels.length * pitch + 40).round();
    // The English list in Roboto, each label's OCR box its ink's bounds.
    final (bytes, rects) = (await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder)
        ..drawRect(
          Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
          Paint()..color = const Color(0xFFFFFFFF),
        );
      for (final (i, (en, _)) in labels.indexed) {
        (TextPainter(
          text: TextSpan(
            text: en,
            style: const TextStyle(
              fontFamily: 'Roboto',
              fontSize: fontSize,
              color: Color(0xFF202020),
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout()).paint(canvas, Offset(40, 20 + i * pitch));
      }
      final image = await recorder.endRecording().toImage(width, height);
      final rgba = (await image.toByteData())!;
      image.dispose();
      final rects = <Rect>[];
      for (var i = 0; i < labels.length; i++) {
        final y0 = (20 + i * pitch).floor() - 2;
        final y1 = (20 + (i + 1) * pitch).floor() - 2;
        int? t, b, l, r;
        for (var y = y0; y < y1; y++) {
          for (var x = 0; x < width; x++) {
            if (rgba.getUint8((y * width + x) * 4) < 160) {
              t ??= y;
              b = y + 1;
              l = l == null || x < l ? x : l;
              r = r == null || x + 1 > r ? x + 1 : r;
            }
          }
        }
        rects.add(
          Rect.fromLTRB(
            l!.toDouble(),
            t!.toDouble(),
            r!.toDouble(),
            b!.toDouble(),
          ),
        );
      }
      final page = img.Image.fromBytes(
        width: width,
        height: height,
        bytes: rgba.buffer,
        numChannels: 4,
      );
      return (img.encodePng(page), rects);
    }))!;
    List<double> norm(Rect r) => [
      r.left / width,
      r.top / height,
      r.width / width,
      r.height / height,
    ];
    final out = await drawn(
      tester,
      bytes,
      [
        for (final (i, r) in rects.indexed)
          OcrBox(
            box: norm(r),
            regionRect: [0.05, 0, 0.9, 1],
            sourceBoxes: [norm(r)],
            lineHeight: r.height / height,
            src: labels[i].$1,
            tgt: labels[i].$2,
            role: OcrTextRole.label,
            ink: 0xFF202020,
          ),
      ],
      [for (final r in rects) norm(r)],
      Size(width.toDouble(), height.toDouble()),
      const Locale('zh'),
    );
    // Each translation's ink height inside its label's row.
    final inks = <String, int>{};
    for (final (i, r) in rects.indexed) {
      final y0 = (r.center.dy - pitch / 2).floor();
      final y1 = (r.center.dy + pitch / 2).ceil();
      int? top, bottom;
      for (var y = y0; y < y1; y++) {
        for (var x = 0; x < width; x++) {
          if (dark(out, x, y)) {
            top ??= y;
            bottom = y + 1;
            break;
          }
        }
      }
      inks[labels[i].$2] = bottom! - top!;
    }
    final sizes = inks.values.toList()..sort();
    expect(
      sizes.last - sizes.first,
      lessThanOrEqualTo(2),
      reason: 'ink heights $inks',
    );
  });
}
