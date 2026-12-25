import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/services/ocr/ocr_text_role.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';

/// The owner's TR-52 A (2026-11-30): a one-line label whose source's size
/// was measured starts from that size, at most 1.5 times its matched size,
/// and widens, wraps or shrinks from there; one with no measured size keeps
/// its matched size. Before, only a translation that fit its source's width
/// grew to the source's size: eight 28 px English labels translated into
/// German came out 18.8 to 28.1 px, a wider translation left at 0.85 of its
/// OCR box, which hugs the ink, so smaller still without descenders. Each
/// drawn size is the drawn ink's height over the translation's ink height
/// per px, drawn at 100 px in the same font. Drawn in Roboto, as on a phone
/// ([debugOverlayFontFamily]).
void main() {
  setUpAll(loadRealFonts);
  setUp(() => debugOverlayFontFamily = 'Roboto');
  tearDown(() => debugOverlayFontFamily = null);

  const ink = Color(0xFF202124);

  /// A white [w] × [h] picture with [lines] (text, where, size, family).
  Future<img.Image> paint(
    int w,
    int h,
    List<(String, Offset, double, String)> lines, {
    List<Color> colours = const [],
    List<Rect> panels = const [],
  }) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..drawRect(
        Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
        Paint()..color = const Color(0xFFFFFFFF),
      );
    for (final p in panels) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(p, const Radius.circular(24)),
        Paint()..color = const Color(0xFFF1F3F4),
      );
    }
    for (final (i, (text, at, size, family)) in lines.indexed) {
      (TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            fontFamily: family,
            fontSize: size,
            color: i < colours.length ? colours[i] : ink,
          ),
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

  /// The bounds of [out]'s dark pixels within [band].
  Rect inkIn(img.Image out, Rect band, {bool greyOnly = false}) {
    var l = out.width, t = out.height, r = -1, b = -1;
    for (var y = band.top.floor(); y < band.bottom.ceil(); y++) {
      for (var x = band.left.floor(); x < band.right.ceil(); x++) {
        final p = out.getPixel(x, y);
        if (0.299 * p.r + 0.587 * p.g + 0.114 * p.b < 128 &&
            (!greyOnly || p.b - p.r < 60)) {
          if (x < l) l = x;
          if (x > r) r = x;
          if (y < t) t = y;
          if (y > b) b = y;
        }
      }
    }
    expect(r, greaterThanOrEqualTo(0), reason: 'no ink in $band');
    return Rect.fromLTRB(l.toDouble(), t.toDouble(), r + 1.0, b + 1.0);
  }

  /// [page] translated as [boxes] into [locale], exported.
  Future<img.Image> translated(
    WidgetTester tester,
    img.Image page,
    List<OcrBox> boxes,
    Locale locale,
  ) async {
    final key = GlobalKey<TranslateImageOverlayState>();
    await tester.pumpWidget(
      MaterialApp(
        home: TranslateImageOverlay(
          key: key,
          bytes: img.encodePng(page),
          boxes: boxes,
          obstacles: [for (final b in boxes) ...b.sourceBoxes],
          textLocale: locale,
          displaySize: Size(page.width.toDouble(), page.height.toDouble()),
        ),
      ),
    );
    final png = await tester.runAsync<Uint8List?>(
      () => key.currentState!.exportPng(),
    );
    await tester.pumpWidget(const SizedBox());
    return img.decodePng(png!)!;
  }

  /// [pairs] (source, translation) as a list of 28 px labels in [family],
  /// [pitch] apart, each its own OCR box round its ink in the list's column,
  /// and [values] (source, translation) beside them at the list's right
  /// edge, translated into [locale]: each translation's drawn size, the
  /// labels' then the values'.
  Future<List<double>> drawnSizes(
    WidgetTester tester,
    List<(String, String)> pairs,
    String family,
    Locale locale, {
    List<(String, String)> values = const [],
    double pitch = 100,
  }) async {
    const size = 28.0;
    final w = values.isEmpty ? 520 : 640;
    final h = (pitch * pairs.length + 60).round();
    double widthOf(String text) {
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

    final page = (await tester.runAsync(
      () => paint(w, h, [
        for (final (i, (source, _)) in pairs.indexed)
          (source, Offset(40, 30 + pitch * i), size, family),
        for (final (i, (source, _)) in values.indexed)
          (
            source,
            Offset(w - 40 - widthOf(source), 30 + pitch * i),
            size,
            family,
          ),
      ]),
    ))!;
    // The labels' column, and the values' at the right.
    final split = values.isEmpty ? w - 10.0 : 360.0;
    final sources = [
      for (var i = 0; i < pairs.length; i++)
        inkIn(
          page,
          Rect.fromLTRB(20, 26 + pitch * i, split, 26 + pitch * i + size * 1.3),
        ),
      for (var i = 0; i < values.length; i++)
        inkIn(
          page,
          Rect.fromLTRB(
            split,
            26 + pitch * i,
            w - 10.0,
            26 + pitch * i + size * 1.3,
          ),
        ),
    ];
    final all = [...pairs, ...values];
    List<double> norm(Rect r) => [
      r.left / w,
      r.top / h,
      r.width / w,
      r.height / h,
    ];
    final out = await translated(tester, page, [
      for (final (i, r) in sources.indexed)
        OcrBox(
          box: norm(r),
          regionRect: norm(
            i < pairs.length
                ? Rect.fromLTWH(20, r.top - 10, w - 40.0, r.height + 20)
                : r,
          ),
          sourceBoxes: [norm(r)],
          lineHeight: r.height / h,
          src: all[i].$1,
          tgt: all[i].$2,
          role: OcrTextRole.label,
          ink: ink.toARGB32(),
        ),
    ], locale);
    // Each translation's ink height per px of size, in Roboto.
    final references = (await tester.runAsync(
      () => paint(3000, 140 * all.length, [
        for (final (i, (_, translation)) in all.indexed)
          (translation, Offset(10, 140.0 * i), 100, 'Roboto'),
      ]),
    ))!;
    return [
      for (final (i, r) in sources.indexed)
        inkIn(
              out,
              Rect.fromLTRB(
                i < pairs.length ? 0 : split,
                r.center.dy - pitch / 2 + 1,
                i < pairs.length ? split : w.toDouble(),
                r.center.dy + pitch / 2 - 1,
              ),
            ).height /
            (inkIn(references, Rect.fromLTWH(0, 140.0 * i, 3000, 140)).height /
                100),
    ];
  }

  void expectOneSize(List<double> sizes, {required double source}) {
    final smallest = sizes.reduce((a, b) => a < b ? a : b);
    final largest = sizes.reduce((a, b) => a > b ? a : b);
    // One size, within the measure's own spread (the source's size is read
    // from its letters' shapes); a label wrapped onto two lines would read
    // twice as tall.
    expect(largest / smallest, lessThanOrEqualTo(1.15), reason: '$sizes');
    expect(smallest, greaterThanOrEqualTo(source * 0.85), reason: '$sizes');
  }

  testWidgets('eight 28 px English labels translated into German are drawn '
      'at one size, those wider than their source widened onto one line', (
    tester,
  ) async {
    final sizes = await drawnSizes(
      tester,
      const [
        ('Settings', 'Einstellungen'),
        ('Storage', 'Speicher'),
        ('Account and privacy', 'Konto und Datenschutz'),
        ('Notifications', 'Benachrichtigungen'),
        ('Network and internet', 'Netzwerk und Internet'),
        ('Language', 'Sprache'),
        ('Software updates', 'Softwareupdates'),
        ('Display', 'Anzeige'),
      ],
      'Roboto',
      const Locale('de'),
    );
    expectOneSize(sizes, source: 28);
  });

  testWidgets('values beside the labels are drawn at one size with them, '
      'also those that fit their source\'s width only at their matched size', (
    tester,
  ) async {
    // "Ein" fits the box of "On" at 0.85 of it, not at the source's size:
    // it was drawn only as large as fit that width, 20 px beside 27 px.
    final sizes = await drawnSizes(
      tester,
      const [
        ('Settings', 'Einstellungen'),
        ('Storage', 'Speicher'),
        ('Account and privacy', 'Konto und Datenschutz'),
        ('Notifications', 'Benachrichtigungen'),
        ('Network and internet', 'Netzwerk und Internet'),
        ('Language', 'Sprache'),
      ],
      'Roboto',
      const Locale('de'),
      values: const [
        ('On', 'Ein'),
        ('12 GB', '12 GB'),
        ('Signed in', 'Angemeldet'),
        ('Allowed', 'Erlaubt'),
        ('Wi-Fi', 'WLAN'),
        ('English', 'Englisch'),
      ],
      pitch: 64,
    );
    expectOneSize(sizes, source: 28);
  });

  testWidgets('eight 28 px Chinese labels translated into English are drawn '
      'at their source\'s size', (tester) async {
    final sizes = await drawnSizes(
      tester,
      const [
        ('设置', 'Settings'),
        ('通知', 'Notifications'),
        ('网络和互联网', 'Network and internet'),
        ('显示', 'Display'),
        ('存储', 'Storage'),
        ('隐私', 'Privacy'),
        ('账户', 'Accounts'),
        ('语言', 'Language'),
      ],
      'Noto Sans CJK SC',
      const Locale('en'),
    );
    expectOneSize(sizes, source: 28);
  });

  /// A 900 × 400 page with [heading] at 34 px centred on x 450, its ink's
  /// top at y 60, and [below] at 28 px under it, its ink [gap] px under the
  /// heading's, starting at [belowLeft] (centred when null), translated as
  /// [headingTo] and [belowTo] into German: the heading's drawn size, its
  /// drawn ink's height over the translation's ink height per px.
  Future<double> headingSize(
    WidgetTester tester, {
    required String heading,
    required String headingTo,
    required String below,
    required String belowTo,
    required double gap,
    double? belowLeft,
  }) async {
    const w = 900, h = 400;
    double widthOf(String text, double size) {
      final p = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(fontFamily: 'Roboto', fontSize: size),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final width = p.width;
      p.dispose();
      return width;
    }

    // Each text's ink, drawn alone at y 0: where its ink starts and ends.
    Future<Rect> inkOf(String text, double size) async => inkIn(
      (await tester.runAsync(
        () => paint(2000, 100, [(text, Offset.zero, size, 'Roboto')]),
      ))!,
      const Rect.fromLTWH(0, 0, 2000, 100),
    );
    final headingAlone = await inkOf(heading, 34);
    final belowAlone = await inkOf(below, 28);
    final top = Offset(450 - widthOf(heading, 34) / 2, 60 - headingAlone.top);
    final under = Offset(
      belowLeft ?? 450 - widthOf(below, 28) / 2,
      60 + headingAlone.height + gap - belowAlone.top,
    );
    // The line under it in blue, its translation too, so the heading's
    // translation is measured alone.
    const blue = Color(0xFF1414A0);
    final page = (await tester.runAsync(
      () => paint(
        w,
        h,
        [(heading, top, 34, 'Roboto'), (below, under, 28, 'Roboto')],
        colours: const [ink, blue],
      ),
    ))!;
    final headingInk = inkIn(
      page,
      Rect.fromLTWH(0, 55, w + 0.0, headingAlone.height + 4),
    );
    final belowInk = inkIn(
      page,
      Rect.fromLTWH(0, headingInk.bottom + 1, w + 0.0, gap + 60),
    );
    List<double> norm(Rect r) => [
      r.left / w,
      r.top / h,
      r.width / w,
      r.height / h,
    ];
    final out = await translated(tester, page, [
      for (final (r, source, translation, colour) in [
        (headingInk, heading, headingTo, ink),
        (belowInk, below, belowTo, blue),
      ])
        OcrBox(
          box: norm(r),
          regionRect: norm(const Rect.fromLTWH(40, 20, 820, 360)),
          sourceBoxes: [norm(r)],
          lineHeight: r.height / h,
          src: source,
          tgt: translation,
          role: OcrTextRole.label,
          ink: colour.toARGB32(),
        ),
    ], const Locale('de'));
    final reference = (await tester.runAsync(
      () =>
          paint(3000, 200, [(headingTo, const Offset(10, 10), 100, 'Roboto')]),
    ))!;
    final perPx =
        inkIn(reference, const Rect.fromLTWH(0, 0, 3000, 200)).height / 100;
    return inkIn(
          out,
          Rect.fromLTWH(0, 0, w + 0.0, h + 0.0),
          greyOnly: true,
        ).height /
        perPx;
  }

  testWidgets("a dialog's centred title widened for its translation keeps it "
      'on one line, though its line is taller than its box', (tester) async {
    // At the source's size the title's line is taller than its OCR box, so
    // its plate grows down; narrowed within that height it wrapped under
    // itself ("Chat / löschen", REG-313 A), its widened width short of its
    // line's by a rounding. The dialog's other text in blue, so the title's
    // translation is measured alone.
    const w = 900, h = 520;
    const blue = Color(0xFF1414A0);
    const panel = Rect.fromLTWH(150, 60, 600, 380);
    double widthOf(String text, double size) {
      final p = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(fontFamily: 'Roboto', fontSize: size),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final width = p.width;
      p.dispose();
      return width;
    }

    final lines = [
      ('Delete chat', Offset(450 - widthOf('Delete chat', 34) / 2, 100), 34.0),
      for (final (i, text) in const [
        'Delete this conversation?',
        "You can't undo this.",
      ].indexed)
        (text, Offset(450 - widthOf(text, 28) / 2, 190.0 + 45 * i), 28.0),
      ('Cancel', Offset(300 - widthOf('Cancel', 28) / 2, 350), 28.0),
      ('Delete', Offset(600 - widthOf('Delete', 28) / 2, 350), 28.0),
    ];
    final page = (await tester.runAsync(() async {
      final page = await paint(
        w,
        h,
        [for (final (text, at, size) in lines) (text, at, size, 'Roboto')],
        colours: [ink, for (var i = 1; i < lines.length; i++) blue],
        panels: [panel],
      );
      return page;
    }))!;
    final ink0 = [
      for (final (text, at, size) in lines)
        inkIn(
          page,
          Rect.fromLTWH(
            at.dx - 6,
            at.dy - 4,
            widthOf(text, size) + 12,
            size * 1.4,
          ),
        ),
    ];
    List<double> norm(Rect r) => [
      r.left / w,
      r.top / h,
      r.width / w,
      r.height / h,
    ];
    final message = ink0[1].expandToInclude(ink0[2]);
    final out = await translated(tester, page, [
      OcrBox(
        box: norm(ink0[0]),
        regionRect: norm(panel.deflate(20)),
        sourceBoxes: [norm(ink0[0])],
        lineHeight: ink0[0].height / h,
        src: 'Delete chat',
        tgt: 'Chat löschen',
        role: OcrTextRole.label,
        ink: ink.toARGB32(),
      ),
      OcrBox(
        box: norm(message),
        regionRect: norm(message.inflate(12)),
        sourceBoxes: [norm(ink0[1]), norm(ink0[2])],
        lineHeight: ink0[1].height / h,
        src: "Delete this conversation? You can't undo this.",
        tgt: 'Diesen Chat löschen? Das kann nicht rückgängig gemacht werden.',
        role: OcrTextRole.paragraph,
        ink: blue.toARGB32(),
      ),
      for (final (r, source, translation) in [
        (ink0[3], 'Cancel', 'Abbrechen'),
        (ink0[4], 'Delete', 'Löschen'),
      ])
        OcrBox(
          box: norm(r),
          regionRect: norm(r.inflate(30)),
          sourceBoxes: [norm(r)],
          lineHeight: r.height / h,
          src: source,
          tgt: translation,
          role: OcrTextRole.button,
          ink: blue.toARGB32(),
        ),
    ], const Locale('de'));
    final reference = (await tester.runAsync(
      () => paint(3000, 200, [
        ('Chat löschen', const Offset(10, 10), 100, 'Roboto'),
      ]),
    ))!;
    final perPx =
        inkIn(reference, const Rect.fromLTWH(0, 0, 3000, 200)).height / 100;
    final size =
        inkIn(
          out,
          Rect.fromLTWH(0, 0, w + 0.0, h + 0.0),
          greyOnly: true,
        ).height /
        perPx;
    expect(size, inInclusiveRange(34 * 0.8, 34 * 1.2));
  });

  testWidgets('a heading snapped to the width of the line under it keeps its '
      'translation on one line', (tester) async {
    // The line right under it is wider and starts where it starts: the
    // heading's plate takes its width (RULE 1), which holds the translation
    // on one line; with no room below, the plate grows up for its line,
    // and narrowed within that height it wrapped under itself.
    final size = await headingSize(
      tester,
      heading: 'Notifications',
      headingTo: 'Mitteilungen und Töne',
      below: 'Choose how apps can alert you',
      belowTo: 'Wie Apps Sie benachrichtigen',
      gap: 3,
      belowLeft: 450 - 102,
    );
    expect(size, inInclusiveRange(34 * 0.8, 34 * 1.2));
  });

  testWidgets('a label whose source\'s size is not measured keeps its '
      'matched size; measured, the same label starts from the source\'s', (
    tester,
  ) async {
    // A 60 × 22 px box hugging 21 px of ink, its translation far wider: 0.85
    // of the box is 18.7 px; as capitals the ink is a source of about 27 px
    // (21 / 0.72, less a tenth). Cyrillic has no known shape, so its size
    // is not measured.
    const w = 600, h = 300;
    const box = Rect.fromLTWH(100, 100, 60, 22);
    final page = img.Image(width: w, height: h);
    img.fill(page, color: img.ColorRgb8(255, 255, 255));
    for (var x = box.left.toInt(); x < box.right; x += 6) {
      img.fillRect(
        page,
        x1: x,
        y1: 100,
        x2: x + 2,
        y2: 120,
        color: img.ColorRgb8(20, 20, 20),
      );
    }
    final norm = [box.left / w, box.top / h, box.width / w, box.height / h];
    final reference = (await tester.runAsync(
      () => paint(2000, 200, [
        ('Einstellungen', const Offset(10, 10), 100, 'Roboto'),
      ]),
    ))!;
    final perPx =
        inkIn(reference, const Rect.fromLTWH(0, 0, 2000, 200)).height / 100;
    Future<double> drawnAt(String source) async {
      final out = await translated(tester, page, [
        OcrBox(
          box: norm,
          sourceBoxes: [norm],
          lineHeight: box.height / h,
          src: source,
          tgt: 'Einstellungen',
          role: OcrTextRole.label,
          ink: 0xFF141414,
        ),
      ], const Locale('de'));
      return inkIn(out, const Rect.fromLTWH(0, 60, 600, 110)).height / perPx;
    }

    final unmeasured = await drawnAt('Настройки');
    expect(unmeasured, closeTo(0.85 * 22, 1.5));
    expect(await drawnAt('General'), greaterThan(unmeasured * 1.3));
  });
}
