import 'dart:math' as math;
import 'dart:typed_data';

import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

/// IMG-6 A (owner, 2026-11-21): a column of vertical text translated into
/// English runs across in whole words, on a plate widened into the gaps
/// beside it; into Chinese or Japanese it stands upright down the column.
void main() {
  const drawn = Size(400, 200);

  /// A column x 180–220, y 20–180 in a 400 × 200 picture, as OCR gives
  /// one: read from its top, its right side the strip's top edge.
  const column = [
    220 / 400, 20 / 200, // top-left as read: the top right corner
    220 / 400, 180 / 200, // top-right: bottom right
    180 / 400, 180 / 200, // bottom-right: bottom left
    180 / 400, 20 / 200, // bottom-left: top left
  ];

  OcrBox box(String src, String tgt, {List<double> quad = column}) => OcrBox(
    box: const [0.45, 0.1, 0.1, 0.8],
    sourceBoxes: const [
      [0.45, 0.1, 0.1, 0.8],
    ],
    lineHeight: 0.2,
    src: src,
    tgt: tgt,
    ink: 0xFF101010,
    quads: [quad],
  );

  test('vertical CJK is a column; vertical Latin and tilted CJK are not', () {
    expect(isOcrColumn(box('春の旅', 'A spring trip'), drawn), isTrue);
    expect(isOcrColumn(box('SPRING', 'Frühling'), drawn), isFalse);
    const tilted = [
      0.2, 0.2, 0.7, 0.29, 0.69, 0.44, 0.19, 0.35, //
    ];
    expect(isOcrColumn(box('春の旅', 'A trip', quad: tilted), drawn), isFalse);
    // Leaning columns: 75° from level still reads as a column, 50° does not.
    List<double> leaning(double degrees) {
      final a = degrees * math.pi / 180;
      final ex = 160 * math.cos(a) / 400, ey = 160 * math.sin(a) / 200;
      return [0.55, 0.1, 0.55 + ex, 0.1 + ey, 0.45 + ex, 0.1 + ey, 0.45, 0.1];
    }

    expect(isOcrColumn(box('春の旅', 'A trip', quad: leaning(75)), drawn), isTrue);
    expect(
      isOcrColumn(box('春の旅', 'A trip', quad: leaning(105)), drawn),
      isTrue,
    );
    expect(
      isOcrColumn(box('春の旅', 'A trip', quad: leaning(50)), drawn),
      isFalse,
    );
    expect(
      isOcrColumn(box('春の旅', 'A trip', quad: leaning(130)), drawn),
      isFalse,
    );
    const level = OcrBox(box: [0.45, 0.1, 0.1, 0.8], src: '春の旅', tgt: 'A trip');
    expect(isOcrColumn(level, drawn), isFalse);
  });

  test('the plate widens into 0.42 of the gap on each side, or of the '
      'column\'s width where nothing is beside it', () {
    const col = Rect.fromLTRB(180, 20, 220, 180);
    const image = Rect.fromLTWH(0, 0, 400, 200);
    expect(
      columnPlate(col, const [
        // The nearest on each side counts, not one further out.
        Rect.fromLTRB(40, 20, 70, 180),
        Rect.fromLTRB(100, 20, 130, 180),
        Rect.fromLTRB(300, 30, 330, 170),
        Rect.fromLTRB(350, 30, 380, 170),
        // Above, not beside: ignored.
        Rect.fromLTRB(150, 0, 170, 19),
      ], image),
      Rect.fromLTRB(180 - 50 * 0.42, 20, 220 + 80 * 0.42, 180),
    );
    expect(
      columnPlate(col, const [], image),
      Rect.fromLTRB(180 - 40 * 0.42, 20, 220 + 40 * 0.42, 180),
    );
    expect(
      columnPlate(const Rect.fromLTRB(5, 20, 45, 180), const [], image).left,
      closeTo(5 - 5 * 0.42, 0.001),
    );
  });

  test('an upright translation splits into about equal columns, and no '
      'column starts with closing punctuation', () {
    List<String> cols(String text, int count) => [
      for (final c in uprightColumns(text.split(''), count)) c.join(),
    ];
    expect(cols('春天的旅行很好玩', 2), ['春天的旅', '行很好玩']);
    expect(cols('春天的旅行', 2), ['春天的', '旅行']);
    // The comma that would start the second column ends the first.
    expect(cols('清早前往，人少', 2), ['清早前往，', '人少']);
    expect(cols('人很少。', 2), ['人很', '少。']);
    expect(cols('春', 3), ['春']);
    expect(cols('', 2), isEmpty);
  });

  Future<img.Image> render(
    WidgetTester tester,
    OcrBox b, {
    List<int> columnsAt = const [188],
    List<List<double>> others = const [],
  }) async {
    final page = img.Image(width: 400, height: 200);
    img.fill(page, color: img.ColorRgb8(245, 240, 230));
    for (final x in columnsAt) {
      for (var y = 30; y < 170; y += 30) {
        img.fillRect(
          page,
          x1: x,
          y1: y,
          x2: x + 24,
          y2: y + 20,
          color: img.ColorRgb8(16, 16, 16),
        );
      }
    }
    final key = GlobalKey<TranslateImageOverlayState>();
    await tester.pumpWidget(
      MaterialApp(
        home: TranslateImageOverlay(
          key: key,
          bytes: img.encodePng(page),
          boxes: [b],
          obstacles: [...b.sourceBoxes, ...others],
          displaySize: drawn,
        ),
      ),
    );
    final png = await tester.runAsync<Uint8List?>(
      () => key.currentState!.exportPng(),
    );
    await tester.pumpWidget(const SizedBox());
    return img.decodePng(png!)!;
  }

  Rect inkBounds(img.Image out) {
    var l = out.width, t = out.height, r = -1, bt = -1;
    for (var y = 0; y < out.height; y++) {
      for (var x = 0; x < out.width; x++) {
        final p = out.getPixel(x, y);
        if (p.r < 60 && p.g < 60 && p.b < 60) {
          l = x < l ? x : l;
          t = y < t ? y : t;
          r = x > r ? x : r;
          bt = y > bt ? y : bt;
        }
      }
    }
    return Rect.fromLTRB(l.toDouble(), t.toDouble(), r + 1.0, bt + 1.0);
  }

  testWidgets('into English the column runs across, wider than the column', (
    tester,
  ) async {
    final out = await render(tester, box('春の旅', 'A trip in spring'));
    final ink = inkBounds(out);
    // Wider than the 40 px column, and the source's strokes are covered.
    expect(ink.width, greaterThan(48));
    expect(ink.height, lessThan(ink.width));
  });

  testWidgets('a long upright translation shrinks to stay in its column', (
    tester,
  ) async {
    final out = await render(tester, box('春の旅', '春天的旅行很好玩'));
    final ink = inkBounds(out);
    // The plate: the 20–180 column grown by 0.15 of its 40 px width.
    expect(ink.top, greaterThanOrEqualTo(14));
    expect(ink.bottom, lessThanOrEqualTo(186));
    expect(ink.height, greaterThan(120));
  });

  testWidgets('two columns into Chinese stand upright in two columns, right '
      'to left, at the size of the source\'s glyphs', (tester) async {
    // Strokes 24 px wide in columns x 228–252 and 168–192; their OCR boxes
    // only 16 px wide, as a detector hugs vertical text, and the line
    // height it estimates only 12 px.
    List<double> quad(double x) => [
      (x + 16) / 400, 30 / 200, (x + 16) / 400, 170 / 200, //
      x / 400, 170 / 200, x / 400, 30 / 200,
    ];
    final b = OcrBox(
      box: const [172 / 400, 0.15, 76 / 400, 0.7],
      sourceBoxes: const [
        [232 / 400, 0.15, 16 / 400, 0.7],
        [172 / 400, 0.15, 16 / 400, 0.7],
      ],
      lineHeight: 12 / 200,
      src: '春の旅を楽しむ',
      // Three characters for the first column, two for the second.
      tgt: '春天的旅行',
      ink: 0xFF101010,
      quads: [quad(232), quad(172)],
    );
    final out = await render(tester, b, columnsAt: [228, 168]);
    // Ink in two runs across: one about each source column.
    final across = List.filled(400, false);
    final bottom = List.filled(400, -1);
    for (var y = 0; y < 200; y++) {
      for (var x = 0; x < 400; x++) {
        final p = out.getPixel(x, y);
        if (p.r < 60 && p.g < 60 && p.b < 60) {
          across[x] = true;
          bottom[x] = y;
        }
      }
    }
    final runs = <(int, int)>[];
    for (var x = 0; x < 400; x++) {
      if (across[x] && (x == 0 || !across[x - 1])) runs.add((x, x));
      if (across[x]) runs[runs.length - 1] = (runs.last.$1, x);
    }
    expect(runs, hasLength(2), reason: '$runs');
    // Set at about the source glyphs' 24 px (ink some 0.75 of that), not
    // at the 12 px line height (ink some 9 px).
    for (final (from, to) in runs) {
      expect(to - from + 1, greaterThan(15), reason: '$runs');
    }
    final (left, right) = (runs.first, runs.last);
    expect(left.$2, lessThan(200));
    expect(right.$1, greaterThan(210));
    // Read right to left: the right column holds three characters, so it
    // reaches further down than the left one's two.
    int foot((int, int) run) =>
        [for (var x = run.$1; x <= run.$2; x++) bottom[x]].reduce(math.max);
    expect(foot(right), greaterThan(foot(left) + 18));
  });

  testWidgets('a column\'s plate grows over the strokes its OCR box missed', (
    tester,
  ) async {
    // Strokes y 30–170; the line's box only 32–168, and its quad, as OCR
    // gives one, tighter still: x 186–214, y 34–166.
    const tight = [
      214 / 400, 34 / 200, 214 / 400, 166 / 200, //
      186 / 400, 166 / 200, 186 / 400, 34 / 200,
    ];
    final out = await render(
      tester,
      const OcrBox(
        box: [0.45, 0.16, 0.1, 0.68],
        sourceBoxes: [
          [0.45, 0.16, 0.1, 0.68],
        ],
        lineHeight: 0.1,
        src: '春の旅',
        tgt: 'A trip',
        ink: 0xFF101010,
        quads: [tight],
      ),
    );
    // Below the box's foot, where only the source's last stroke was.
    for (final x in [192, 200, 208]) {
      final p = out.getPixel(x, 168);
      expect(p.r, greaterThan(150), reason: '($x, 168)');
    }
  });

  testWidgets('a column grows over its strokes only up to the next line, '
      'whose strokes touch it', (tester) async {
    // Strokes x 188–212 and, touching them, another line's at 213–237; this
    // column's box 192–208, the other's 216–234.
    const quad = [
      208 / 400, 30 / 200, 208 / 400, 170 / 200, //
      192 / 400, 170 / 200, 192 / 400, 30 / 200,
    ];
    final out = await render(
      tester,
      const OcrBox(
        box: [0.48, 0.15, 0.04, 0.7],
        sourceBoxes: [
          [0.48, 0.15, 0.04, 0.7],
        ],
        lineHeight: 0.2,
        src: '春の旅',
        tgt: 'A trip',
        ink: 0xFF101010,
        quads: [quad],
      ),
      columnsAt: [188, 213],
      others: [
        [0.54, 0.15, 0.045, 0.7],
      ],
    );
    // The other line's strokes are left as they were.
    final p = out.getPixel(228, 100);
    expect([p.r, p.g, p.b], [16, 16, 16]);
  });

  testWidgets('a translation shorter than its columns stands in the first, '
      'the right one', (tester) async {
    List<double> quad(double x) => [
      (x + 16) / 400, 30 / 200, (x + 16) / 400, 170 / 200, //
      x / 400, 170 / 200, x / 400, 30 / 200,
    ];
    final out = await render(
      tester,
      OcrBox(
        box: const [172 / 400, 0.15, 76 / 400, 0.7],
        sourceBoxes: const [
          [232 / 400, 0.15, 16 / 400, 0.7],
          [172 / 400, 0.15, 16 / 400, 0.7],
        ],
        lineHeight: 12 / 200,
        src: '春の旅を楽しむ',
        tgt: '春',
        ink: 0xFF101010,
        quads: [quad(232), quad(172)],
      ),
      columnsAt: [228, 168],
    );
    final ink = inkBounds(out);
    expect(ink.center.dx, greaterThan(225), reason: '$ink');
  });

  testWidgets('upright text is never wider than its column, however tall a '
      'line OCR estimated', (tester) async {
    final b = box('春の旅', '春旅');
    final out = await render(
      tester,
      OcrBox(
        box: b.box,
        sourceBoxes: b.sourceBoxes,
        lineHeight: 0.5,
        src: b.src,
        tgt: b.tgt,
        ink: b.ink,
        quads: b.quads,
      ),
    );
    // The plate: the 40 px column grown by 0.15 of its width each side.
    expect(inkBounds(out).width, lessThanOrEqualTo(52));
  });

  testWidgets('into Chinese the column stands upright, one character under '
      'the next', (tester) async {
    final out = await render(tester, box('春の旅', '春之旅'));
    final ink = inkBounds(out);
    expect(ink.height, greaterThan(ink.width * 2));
    expect(ink.width, lessThanOrEqualTo(48));
  });

  /// Each run of rows without ink inside [ink]: where it starts, from
  /// [ink]'s top, and how tall it is.
  List<(double, double)> gaps(img.Image out, Rect ink) {
    final found = <(double, double)>[];
    int? from;
    for (var y = ink.top.toInt(); y < ink.bottom; y++) {
      var inked = false;
      for (var x = ink.left.toInt(); x < ink.right && !inked; x++) {
        final p = out.getPixel(x, y);
        inked = p.r < 60 && p.g < 60 && p.b < 60;
      }
      if (!inked) {
        from ??= y;
      } else if (from != null) {
        found.add((from - ink.top, (y - from).toDouble()));
        from = null;
      }
    }
    return found;
  }

  // The owner's TR-44.2 B (2026-11-25): Korean stands upright down the
  // column as Chinese and Japanese do, and keeps its words apart, each
  // space an empty cell; Chinese and Japanese, which use no spaces, keep
  // dropping them.
  testWidgets('into Korean the column stands upright, an empty cell for '
      'each space between its words', (tester) async {
    final out = await render(tester, box('非常口', '비상 출구'));
    final ink = inkBounds(out);
    expect(ink.height, greaterThan(ink.width * 2), reason: 'upright');
    expect(ink.width, lessThanOrEqualTo(48));
    // Four syllables a cell each, and between 상 and 출 a cell with none:
    // a gap a glyph taller than the others, half way down.
    final found = gaps(out, ink);
    expect(found, hasLength(3), reason: '$found');
    final (at, tall) = found[1];
    expect(tall, greaterThan(found[0].$2 + ink.width * 0.8), reason: '$found');
    expect(found[2].$2, found[0].$2);
    expect(at / ink.height, inInclusiveRange(0.3, 0.6), reason: '$found');
  });

  testWidgets('into Chinese a space in the translation leaves no cell', (
    tester,
  ) async {
    final out = await render(tester, box('非常口', '紧急 出口'));
    final ink = inkBounds(out);
    expect(ink.height, greaterThan(ink.width * 2));
    // Four characters a cell each, set evenly.
    final found = gaps(out, ink);
    expect(found, hasLength(3), reason: '$found');
    expect({for (final (_, tall) in found) tall}, hasLength(1));
  });

  test('a column never starts or ends with an empty cell: the break '
      'itself parts the words', () {
    List<String> cols(List<String> cells, int count) => [
      for (final c in uprightColumns(cells, count)) c.join(),
    ];
    expect(cols(['비', '상', '\u3000', '출', '구'], 2), ['비상', '출구']);
    expect(cols(['비', '\u3000', '출', '구'], 2), ['비', '출구']);
    expect(cols(['비', '\u3000', '출', '구'], 1), ['비\u3000출구']);
  });
}
