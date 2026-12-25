import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/services/ocr/ocr_text_role.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';

/// The owner's TR-54.3 A (2026-11-30): a paragraph of two or more lines is
/// centred when its lines' middles agree, within a tenth of the widest line
/// and better than their edges, drawn from its end when their right edges
/// do, else from its start. Before, every paragraph was drawn from its
/// start: a dialog's centred message, translated, started at its widest
/// line's left edge while its title and buttons stayed centred. Drawn in
/// Roboto with Noto Sans CJK SC behind it, as on a phone
/// ([debugOverlayFontFamily]).
void main() {
  setUpAll(loadRealFonts);
  setUp(() => debugOverlayFontFamily = 'Roboto');
  tearDown(() => debugOverlayFontFamily = null);

  const ink = Color(0xFF202124);
  const w = 900, h = 520, size = 28.0;

  double widthOf(String text, [String family = 'Roboto']) {
    final p = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(fontFamily: family, fontSize: size),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final width = p.width;
    p.dispose();
    return width;
  }

  /// [lines] (text, where) drawn at 28 px in [family] on a white page.
  Future<img.Image> paint(
    List<(String, Offset)> lines, [
    String family = 'Roboto',
  ]) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..drawRect(
        Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
        Paint()..color = const Color(0xFFFFFFFF),
      );
    for (final (text, at) in lines) {
      (TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(fontFamily: family, fontSize: size, color: ink),
        ),
        textDirection: TextDirection.ltr,
      )..layout()).paint(canvas, at);
    }
    final picture = recorder.endRecording();
    final image = await picture.toImage(w, h);
    final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    image.dispose();
    picture.dispose();
    return img.Image.fromBytes(
      width: w,
      height: h,
      bytes: data.buffer,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
  }

  /// The bounds of [out]'s dark pixels within [band], or null.
  Rect? inkIn(img.Image out, Rect band) {
    var l = out.width, t = out.height, r = -1, b = -1;
    for (var y = band.top.floor(); y < band.bottom.ceil(); y++) {
      for (var x = band.left.floor(); x < band.right.ceil(); x++) {
        final p = out.getPixel(x, y);
        if (0.299 * p.r + 0.587 * p.g + 0.114 * p.b < 128) {
          if (x < l) l = x;
          if (x > r) r = x;
          if (y < t) t = y;
          if (y > b) b = y;
        }
      }
    }
    if (r < 0) return null;
    return Rect.fromLTRB(l.toDouble(), t.toDouble(), r + 1.0, b + 1.0);
  }

  /// A paragraph of [lines] at 28 px in [family], each placed by [x] from
  /// its width, translated as [translation] into [locale]: the bounds of the
  /// drawn ink on each source line, and the source lines' block.
  Future<(List<Rect>, Rect)> drawnRows(
    WidgetTester tester,
    List<String> lines,
    double Function(double width) x,
    String translation,
    Locale locale, {
    String family = 'Roboto',
  }) async {
    final at = [
      for (final (i, line) in lines.indexed)
        Offset(x(widthOf(line, family)), 190.0 + 45 * i),
    ];
    final page = (await tester.runAsync(
      () =>
          paint([for (final (i, line) in lines.indexed) (line, at[i])], family),
    ))!;
    final sources = [
      for (final (i, line) in lines.indexed)
        inkIn(
          page,
          Rect.fromLTWH(
            at[i].dx - 6,
            at[i].dy - 4,
            widthOf(line, family) + 12,
            40,
          ),
        )!,
    ];
    List<double> norm(Rect r) => [
      r.left / w,
      r.top / h,
      r.width / w,
      r.height / h,
    ];
    final block = sources.reduce((a, b) => a.expandToInclude(b));
    final key = GlobalKey<TranslateImageOverlayState>();
    await tester.pumpWidget(
      MaterialApp(
        home: TranslateImageOverlay(
          key: key,
          bytes: img.encodePng(page),
          boxes: [
            OcrBox(
              box: norm(block),
              regionRect: norm(block.inflate(12)),
              sourceBoxes: [for (final r in sources) norm(r)],
              lineHeight: sources.first.height / h,
              src: lines.join(' '),
              tgt: translation,
              role: OcrTextRole.paragraph,
              ink: ink.toARGB32(),
            ),
          ],
          obstacles: [for (final r in sources) norm(r)],
          textLocale: locale,
          displaySize: const Size(900, 520),
        ),
      ),
    );
    final png = await tester.runAsync<Uint8List?>(
      () => key.currentState!.exportPng(),
    );
    await tester.pumpWidget(const SizedBox());
    final out = img.decodePng(png!)!;
    final rows = [
      for (final r in sources)
        inkIn(out, Rect.fromLTRB(0, r.top - 6, w + 0.0, r.bottom + 6)),
    ].nonNulls.toList();
    return (rows, block);
  }

  const message = ['Delete this conversation?', "You can't undo this."];

  for (final (translation, locale) in const [
    ('Diesen Chat löschen? Das kann nicht rückgängig gemacht werden.', 'de'),
    ('要删除这个对话吗？此操作无法撤销。', 'zh'),
  ]) {
    testWidgets("a dialog's centred two-line message translated into "
        '$locale is drawn centred on it', (tester) async {
      final (rows, block) = await drawnRows(
        tester,
        message,
        (width) => 450 - width / 2,
        translation,
        Locale(locale),
      );
      final middles = [for (final r in rows) r.center.dx];
      final middle = block.center.dx;
      expect(middles, hasLength(2));
      // Within 0.4 em: a full-width stop inks only the corner of its cell,
      // so a row ending with one is inked up to that far off its middle.
      // Drawn from its start, a row was off by 14 to 80 px.
      for (final m in middles) {
        expect(m, closeTo(middle, size * 0.4), reason: '$middles');
      }
    });
  }

  testWidgets('a left-aligned paragraph translated is still drawn from its '
      'start', (tester) async {
    final (rows, _) = await drawnRows(
      tester,
      const [
        'The quick brown fox jumps over the dog',
        'and runs into the forest.',
      ],
      (_) => 120,
      'Der schnelle braune Fuchs springt über den Hund und läuft in den '
      'Wald.',
      const Locale('de'),
    );
    // Rows of different widths from one left edge: their middles apart.
    final middles = [for (final r in rows) r.center.dx];
    expect(middles, hasLength(2));
    expect((middles.first - middles.last).abs(), greaterThan(40));
  });

  testWidgets('a two-line Chinese paragraph indented two characters, '
      'translated into English, is drawn from its start', (tester) async {
    // The owner's BD-TR-54.3 B (2026-12-01): its first line starts two
    // characters in and its second is full, so their right edges agree as
    // a right-aligned block's do, and it was drawn from its end, its rows
    // ragged on the left. A two-line paragraph whose first line starts
    // later than its second keeps its start.
    final (rows, block) = await drawnRows(
      tester,
      const ['今天我们去公园散步，天气很好，阳光明媚。', '公园里有很多人在锻炼身体，也有很多孩子玩耍。'],
      (width) => 760 - width,
      'Today we went for a walk in the park; the weather was fine and '
      'sunny. Many people were exercising there, and many children were '
      'playing.',
      const Locale('en'),
      family: 'Noto Sans CJK SC',
    );
    expect(rows, hasLength(2));
    // Both rows from the block's start, within a few pixels of its left
    // edge and of each other; drawn from its end they started apart.
    for (final r in rows) {
      expect(r.left, closeTo(block.left, size * 0.4), reason: '$rows');
    }
    expect((rows.first.left - rows.last.left).abs(), lessThan(4));
  });
}
