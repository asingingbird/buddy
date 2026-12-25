import 'dart:math' as math;

import 'package:buddy/services/ocr/ocr_chains.dart';
import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:flutter_test/flutter_test.dart';

/// Which lines may be one text flow (design §5.11): geometry only, so it
/// works for any language; the translation model decides the sentences.
void main() {
  var next = 0;
  OcrTextLine line(
    String text,
    double x,
    double y, {
    double w = 0.3,
    double h = 0.02,
    int? ink,
    double? weight,
  }) => OcrTextLine(
    id: 'l${next++}',
    text: text,
    rect: [x, y, w, h],
    readingOrder: next,
    estimatedLineHeight: h,
    ink: ink,
    weight: weight,
  );

  OcrDocument page(
    List<OcrTextLine> lines, {
    List<List<int>>? regions,
    int width = 1000,
    int height = 1000,
  }) => OcrDocument(
    width: width,
    height: height,
    lines: lines,
    regions: [
      for (final (k, members)
          in (regions ??
                  [
                    [for (var i = 0; i < lines.length; i++) i],
                  ])
              .indexed)
        OcrLayoutRegion(
          id: 'r$k',
          kind: OcrRegionKind.text,
          rect: const [0, 0, 1, 1],
          lineIds: [for (final i in members) lines[i].id],
          readingOrder: k,
        ),
    ],
  );

  List<List<String>> texts(OcrDocument document) => [
    for (final chain in ocrChains(document))
      [for (final l in chain.lines) l.text],
  ];

  setUp(() => next = 0);

  /// A column of vertical text [w] × [h] px from [x], [y] on a [pageW] ×
  /// [pageH] picture, read down (angle 90) unless [angle] says otherwise.
  OcrTextLine column(
    String text,
    double x,
    double y, {
    double w = 26,
    double h = 400,
    double pageW = 1000,
    double pageH = 1000,
    double angle = 90,
    int? ink,
  }) => OcrTextLine(
    id: 'l${next++}',
    text: text,
    rect: [x / pageW, y / pageH, w / pageW, h / pageH],
    readingOrder: next,
    estimatedLineHeight: w / pageH,
    angle: angle,
    ink: ink,
  );

  test('two columns whose lines alternate row by row are two chains, the '
      'left one first', () {
    // As OCR lists them: row by row, left then right.
    final lines = [
      for (var row = 0; row < 3; row++) ...[
        line('left $row', 0.05, 0.1 + row * 0.025),
        line('right $row', 0.55, 0.1 + row * 0.025),
      ],
    ];
    expect(texts(page(lines)), [
      ['left 0', 'left 1', 'left 2'],
      ['right 0', 'right 1', 'right 2'],
    ]);
  });

  test('the left column comes first even when the right one starts '
      'higher', () {
    final lines = [
      for (var row = 0; row < 3; row++) ...[
        line('left $row', 0.05, 0.12 + row * 0.025),
        line('right $row', 0.55, 0.1 + row * 0.025),
      ],
    ];
    expect(texts(page(lines)), [
      ['left 0', 'left 1', 'left 2'],
      ['right 0', 'right 1', 'right 2'],
    ]);
  });

  test('under a title spanning both columns, each line follows the line '
      'above it in its own column', () {
    final lines = [
      line('Title across', 0.05, 0.05, w: 0.8, h: 0.04),
      for (var row = 0; row < 3; row++) ...[
        line('left $row', 0.05, 0.1 + row * 0.025),
        line('right $row', 0.55, 0.11 + row * 0.025),
      ],
    ];
    expect(texts(page(lines)), [
      ['Title across'],
      ['left 0', 'left 1', 'left 2'],
      ['right 0', 'right 1', 'right 2'],
    ]);
  });

  test('a line continues one flow at most: of two lines side by side under '
      'it, the first follows it', () {
    final lines = [
      line('Wide line', 0.1, 0.1, w: 0.8),
      line('left', 0.1, 0.125),
      line('right', 0.5, 0.125),
    ];
    expect(texts(page(lines)), [
      ['Wide line', 'left'],
      ['right'],
    ]);
  });

  test('a line of another colour is another flow, at the same weight', () {
    final lines = [
      line('red line', 0.1, 0.1, ink: 0xFFD32F2F),
      line('black line', 0.1, 0.125, ink: 0xFF202020),
    ];
    expect(texts(page(lines)), [
      ['red line'],
      ['black line'],
    ]);
  });

  test('a phone article set a line and a half apart is one chain per '
      'paragraph; print set tight breaks at a blank line', () {
    // Lines 1.5 heights apart, paragraphs 3.3 apart.
    final article = [
      for (var k = 0; k < 3; k++) line('first $k', 0.1, 0.1 + k * 0.05),
      for (var k = 0; k < 2; k++) line('second $k', 0.1, 0.29 + k * 0.05),
    ];
    expect(texts(page(article)), [
      ['first 0', 'first 1', 'first 2'],
      ['second 0', 'second 1'],
    ]);
    next = 0;
    // Lines touching, then a blank line and the usual spacing.
    final leaflet = [
      for (var k = 0; k < 3; k++) line('item $k', 0.1, 0.1 + k * 0.02),
      line('next', 0.1, 0.19),
    ];
    expect(texts(page(leaflet)), [
      ['item 0', 'item 1', 'item 2'],
      ['next'],
    ]);
  });

  test('a heading in another colour is its own chain; one only bolder is '
      'not split off, as stroke weight misreads short lines', () {
    final lines = [
      line('Warning', 0.1, 0.1, ink: 0xFFD32F2F, weight: 1.3),
      line('Keep out of reach', 0.1, 0.125, ink: 0xFF202020, weight: 0.7),
      line('of children.', 0.1, 0.15, ink: 0xFF202020, weight: 0.7),
      line('Storage', 0.1, 0.175, ink: 0xFF202020, weight: 1.3),
      line('Keep it cool.', 0.1, 0.2, ink: 0xFF202020, weight: 0.7),
      // Bold over bold, and a slightly heavier line, stay one flow.
      line('Bold one', 0.1, 0.225, ink: 0xFF202020, weight: 1.2),
      line('bold two', 0.1, 0.25, ink: 0xFF202020, weight: 1.1),
      line('lighter', 0.1, 0.275, ink: 0xFF202020, weight: 0.9),
    ];
    expect(texts(page(lines)), [
      ['Warning'],
      [
        'Keep out of reach',
        'of children.',
        'Storage',
        'Keep it cool.',
        'Bold one',
        'bold two',
        'lighter',
      ],
    ]);
  });

  test('a line far smaller or larger is another flow; so is one beside, '
      'not under', () {
    final lines = [
      line('Title', 0.1, 0.1, h: 0.04),
      line('body', 0.1, 0.15),
      line('beside', 0.5, 0.175),
    ];
    expect(texts(page(lines)), [
      ['Title'],
      ['body'],
      ['beside'],
    ]);
  });

  test('a vertical page: its title column, then the body\'s columns right '
      'to left as one chain, however OCR lists them', () {
    // As the OCR read a 900 × 820 page of vertical Japanese: a red title
    // column, six body columns 70 px apart, listed out of order.
    OcrTextLine body(String text, double x, double h) =>
        column(text, x, 88, h: h, pageW: 900, pageH: 820, ink: 0xFF1E1E1E);
    final lines = [
      column(
        '春の京都散歩',
        810,
        71,
        w: 40,
        h: 372,
        pageW: 900,
        pageH: 820,
        ink: 0xFF961E1E,
      ),
      body('哲学の道を訪れます', 635, 403),
      body('朝早く行くと人が少なく', 424, 485),
      body('川沿いの小道を歩きながら', 566, 528),
      body('桜の季節になると多くの人が', 706, 577),
      body('静かな寺や小さな店を楽しめます', 496, 650),
      body('ゆっくり写真を撮ることができます', 356, 690),
    ];
    final document = page(lines, width: 900, height: 820);
    // The chains hold the document's own lines, not the turned frame's.
    for (final chain in ocrChains(document)) {
      for (final l in chain.lines) {
        expect(lines.any((x) => identical(x, l)), isTrue, reason: l.text);
      }
    }
    expect(texts(document), [
      ['春の京都散歩'],
      [
        '桜の季節になると多くの人が',
        '哲学の道を訪れます',
        '川沿いの小道を歩きながら',
        '静かな寺や小さな店を楽しめます',
        '朝早く行くと人が少なく',
        'ゆっくり写真を撮ることができます',
      ],
    ]);
  });

  test('columns in two tiers on a tall page are cut between the tiers, '
      'measured in pixels, and the upper tier comes first', () {
    // 1000 × 3000: 40 px columns; the tiers 60 px apart, a gutter of one
    // and a half column widths (in normalized units, 0.02 of the height
    // against 0.04 of the width, it would look too narrow to cut). The
    // lower tier starts further right.
    OcrTextLine col(String text, double x, double y, double h) =>
        column(text, x, y, w: 40, h: h, pageH: 3000);
    final lines = [
      col('upper 1', 800, 100, 300),
      col('upper 2', 730, 100, 300),
      col('lower 1', 900, 460, 440),
      col('lower 2', 830, 460, 440),
    ];
    expect(texts(page(lines, height: 3000)), [
      ['upper 1', 'upper 2'],
      ['lower 1', 'lower 2'],
    ]);
  });

  test('lines reading up, as on a spine, chain left to right; one column '
      'misread as reading up stays in its run', () {
    final spines = [
      column('third', 240, 100, angle: 270),
      column('first', 100, 100, angle: 270),
      column('second', 170, 100, angle: 270),
    ];
    expect(texts(page(spines)), [
      ['first', 'second', 'third'],
    ]);
    // A sideways page's two tiers reading up: the lower tier is read first,
    // as the left column of the upright page.
    next = 0;
    final tiers = [
      column('upper first', 100, 100, h: 300, angle: 270),
      column('upper second', 170, 100, h: 300, angle: 270),
      column('lower first', 100, 500, h: 300, angle: 270),
      column('lower second', 170, 500, h: 300, angle: 270),
    ];
    expect(texts(page(tiers)), [
      ['lower first', 'lower second'],
      ['upper first', 'upper second'],
    ]);
    next = 0;
    final columns = [
      column('one', 700, 100),
      column('two', 640, 100, angle: 270),
      column('three', 580, 100),
    ];
    expect(texts(page(columns)), [
      ['one', 'two', 'three'],
    ]);
  });

  test('a region\'s level lines come before its columns and never join '
      'them', () {
    final lines = [
      column('column right', 600, 200),
      line('A level heading', 0.3, 0.1, h: 0.03),
      column('column left', 540, 200),
    ];
    expect(texts(page(lines)), [
      ['A level heading'],
      ['column right', 'column left'],
    ]);
  });

  test('lines no layout region covers are cut into blocks by column, '
      'however their rows interleave', () {
    // Two columns as OCR lists them, row by row; the right one's items hang
    // indented, its rows offset half a line from the left one's.
    final lines = [
      line('left 0', 0.05, 0.100),
      line('right 0', 0.55, 0.112),
      line('left 1', 0.05, 0.125),
      line('right 1, hanging', 0.58, 0.137),
      line('left 2', 0.05, 0.150),
      line('right 2', 0.55, 0.162),
      // Far below the left column, after a wide empty band.
      line('left footer', 0.05, 0.4),
    ];
    expect(
      [
        for (final block in ocrBlocks(lines)) [for (final l in block) l.text],
      ],
      [
        ['left 0', 'left 1', 'left 2'],
        ['right 0', 'right 1, hanging', 'right 2'],
        ['left footer'],
      ],
    );
    expect(ocrBlocks(const []), isEmpty);
  });

  test('a piece OCR split off a line\'s right end follows it, across a '
      'gutter, so the model may join them; pieces far apart, or unlike, do '
      'not', () {
    // A table head's letter-spaced word read as two pieces over a column
    // of cells: the right piece sits in a gutter of its own.
    OcrTextLine at(String text, double x, double y, double w, {int? ink}) =>
        line(text, x, y, w: w, h: 0.027, ink: ink);
    final lines = [
      at('sym', 0.407, 0.1, 0.025),
      at('ptoms', 0.454, 0.1, 0.029),
      at('cell one', 0.25, 0.135, 0.175),
      at('cell two', 0.25, 0.165, 0.175),
    ];
    // The head's first piece leads the cells under it, as on the owner's
    // leaflet; the second follows it there.
    expect(texts(page(lines)), [
      ['sym', 'ptoms', 'cell one', 'cell two'],
    ]);
    // A gap wider than a line height: two menu items.
    next = 0;
    expect(
      texts(page([at('Home', 0.1, 0.1, 0.05), at('Movies', 0.18, 0.1, 0.06)])),
      [
        ['Home'],
        ['Movies'],
      ],
    );
    // An icon OCR read as a letter, in another colour, beside its label.
    next = 0;
    expect(
      texts(
        page([
          at('@', 0.1, 0.1, 0.02, ink: 0xFF909090),
          at('Accounts', 0.135, 0.1, 0.1, ink: 0xFF101010),
        ]),
      ),
      [
        ['@'],
        ['Accounts'],
      ],
    );
  });

  test('a piece on another row, or the head of a flow of its own, does not '
      'follow the line beside it', () {
    // Half a line lower: not on the label's row.
    expect(
      texts(
        page([
          line('Total', 0.1, 0.1, w: 0.05),
          line('42', 0.16, 0.11, w: 0.03),
        ]),
      ),
      [
        ['Total'],
        ['42'],
      ],
    );
    // A label beside the first line of a value that runs on: the value is
    // a flow of its own, and keeps every line.
    next = 0;
    expect(
      texts(
        page([
          line('Name:', 0.1, 0.1, w: 0.05),
          line('value one', 0.16, 0.1, w: 0.3),
          line('value two', 0.16, 0.125, w: 0.3),
        ]),
      ),
      [
        ['Name:'],
        ['value one', 'value two'],
      ],
    );
  });

  /// A line [length] × [thick] px along its axis from the middle of its
  /// first side at [x], [y], turned [angle]° clockwise, on a 1000 × 1000
  /// page: its quad, and the box around it.
  OcrTextLine slanted(
    String text,
    double x,
    double y,
    double length,
    double angle, {
    double thick = 40,
  }) {
    final a = angle * math.pi / 180;
    final ux = math.cos(a), uy = math.sin(a);
    // Across the axis, toward the line's foot.
    final nx = -uy, ny = ux;
    final ex = x + ux * length, ey = y + uy * length;
    final corners = [
      [x - nx * thick / 2, y - ny * thick / 2],
      [ex - nx * thick / 2, ey - ny * thick / 2],
      [ex + nx * thick / 2, ey + ny * thick / 2],
      [x + nx * thick / 2, y + ny * thick / 2],
    ];
    final xs = corners.map((c) => c[0]), ys = corners.map((c) => c[1]);
    final left = xs.reduce(math.min), top = ys.reduce(math.min);
    final right = xs.reduce(math.max), bottom = ys.reduce(math.max);
    return OcrTextLine(
      id: 'l${next++}',
      text: text,
      rect: [
        left / 1000,
        top / 1000,
        (right - left) / 1000,
        (bottom - top) / 1000,
      ],
      readingOrder: next,
      estimatedLineHeight: thick / 1000,
      angle: angle,
      quad: [
        for (final c in corners) ...[c[0] / 1000, c[1] / 1000],
      ],
    );
  }

  test('a curved label\'s pieces, read at different slants, follow each '
      'other along their axes, though the last one\'s box sat under the line '
      'above it (IMG-11 A)', () {
    // "Berkel en Rodenrijs," (-4°) over "BEST BEFORE / LOT: On" (+10°), a
    // lone "t", and "he bottom of the bottle" (-10°), as on a bottle's
    // label: the last piece's box, swollen by its tilt, sits under the
    // address's, which it would continue.
    final address = slanted('Berkel en Rodenrijs,', 437, 350, 300, -4);
    final best = slanted('BEST BEFORE / LOT: On', 100, 400, 300, 10);
    final t = line('t', 0.41, 0.435, w: 0.02, h: 0.04);
    final bottom = slanted('he bottom of the bottle', 440, 455, 300, -10);
    expect(texts(page([address, bottom])), [
      ['Berkel en Rodenrijs,', 'he bottom of the bottle'],
    ], reason: 'without the pieces before it');
    expect(
      texts(page([address, best, t, bottom])),
      unorderedEquals([
        ['Berkel en Rodenrijs,'],
        ['BEST BEFORE / LOT: On', 't', 'he bottom of the bottle'],
      ]),
    );
    // A thinner line begun at a piece's end is another flow.
    next = 0;
    expect(
      texts(
        page([
          slanted('BEST BEFORE / LOT: On', 100, 400, 300, 10),
          slanted('small print', 405, 453, 200, 10, thick: 15),
        ]),
      ),
      unorderedEquals([
        ['BEST BEFORE / LOT: On'],
        ['small print'],
      ]),
    );
  });

  test('a level paragraph\'s last line beside the end of a level line on '
      'its row stays in its paragraph; so does one read upside down', () {
    for (final angle in [0.0, 180.0]) {
      next = 0;
      final lines = [
        line('first of a paragraph', 0.437, 0.33, w: 0.3, h: 0.04),
        OcrTextLine(
          id: 'l${next++}',
          text: 'its last line',
          rect: const [0.437, 0.383, 0.3, 0.04],
          readingOrder: next,
          estimatedLineHeight: 0.04,
          angle: angle,
        ),
        line('a label', 0.1, 0.383, w: 0.325, h: 0.04),
      ];
      expect(
        texts(page(lines)),
        unorderedEquals([
          ['first of a paragraph', 'its last line'],
          ['a label'],
        ]),
        reason: 'angle $angle',
      );
    }
    // A slanted line ending where a paragraph's middle line begins: the
    // paragraph keeps every line.
    next = 0;
    expect(
      texts(
        page([
          line('one', 0.437, 0.33, w: 0.3, h: 0.04),
          line('two', 0.437, 0.383, w: 0.3, h: 0.04),
          line('three', 0.437, 0.436, w: 0.3, h: 0.04),
          slanted('a slanted line', 134.6, 350.9, 300, 10),
        ]),
      ),
      unorderedEquals([
        ['one', 'two', 'three'],
        ['a slanted line'],
      ]),
    );
  });

  test('the gap beside a piece is measured in pixels, as its height is', () {
    // 1000 × 3000: a 25 px gap beside 30 px lines is under a line height,
    // though in normalized units (0.025 of the width against 0.01 of the
    // height) it would look two and a half times wider.
    OcrTextLine at(String text, double x, double w) => OcrTextLine(
      id: 'l${next++}',
      text: text,
      rect: [x / 1000, 300 / 3000, w / 1000, 30 / 3000],
      readingOrder: next,
      estimatedLineHeight: 30 / 3000,
    );
    final lines = [at('sym', 100, 30), at('ptoms', 155, 40)];
    expect(texts(page(lines, height: 3000)), [
      ['sym', 'ptoms'],
    ]);
  });

  test('regions are never crossed, and come in reading order', () {
    final lines = [
      line('a', 0.1, 0.1),
      line('b', 0.1, 0.125),
      line('c', 0.1, 0.15),
    ];
    final document = page(
      lines,
      regions: [
        [0, 1],
        [2],
      ],
    );
    expect(texts(document), [
      ['a', 'b'],
      ['c'],
    ]);
    expect(ocrChains(document).map((c) => c.regionId), ['r0', 'r1']);
  });

  test('every line is in exactly one chain, a line in no region too', () {
    final lines = [
      line('in', 0.1, 0.1),
      line('also in', 0.6, 0.4),
      line('stray', 0.1, 0.8),
    ];
    final document = page(
      lines,
      regions: [
        [0, 1],
      ],
    );
    final chains = ocrChains(document);
    expect([for (final c in chains) ...c.lines.map((l) => l.id)]..sort(), [
      'l0',
      'l1',
      'l2',
    ]);
    expect({for (final c in chains) c.id}, hasLength(chains.length));
    expect(texts(document).last, ['stray']);
  });

  // Review 2026-11-23: a tilted line's upright bounds are its length × sine
  // taller than its text, so a paragraph photographed 15° off level chained
  // alternate lines.
  test('a paragraph photographed tilted chains its lines in order', () {
    for (final deg in [2.0, 15.0, 25.0]) {
      final a = deg * math.pi / 180;
      final c = math.cos(a), s = math.sin(a);
      // Six lines 600 × 24 px, 40 px apart, on a 1000 px picture, turned
      // about its centre.
      List<double> turned(double x, double y) {
        final dx = x - 500, dy = y - 500;
        return [(500 + dx * c - dy * s) / 1000, (500 + dx * s + dy * c) / 1000];
      }

      final lines = [
        for (var i = 0; i < 6; i++)
          () {
            final top = 380.0 + i * 40, bottom = top + 24;
            final quad = [
              ...turned(200, top),
              ...turned(800, top),
              ...turned(800, bottom),
              ...turned(200, bottom),
            ];
            final xs = [for (var k = 0; k < 8; k += 2) quad[k]];
            final ys = [for (var k = 1; k < 8; k += 2) quad[k]];
            final x0 = xs.reduce(math.min), y0 = ys.reduce(math.min);
            return OcrTextLine(
              id: 'l$i',
              text: 'line $i',
              rect: [
                x0,
                y0,
                xs.reduce(math.max) - x0,
                ys.reduce(math.max) - y0,
              ],
              readingOrder: i,
              estimatedLineHeight: 0.024,
              angle: deg,
              quad: quad,
            );
          }(),
      ];
      expect(texts(page(lines)), [
        [for (var i = 0; i < 6; i++) 'line $i'],
      ], reason: '$deg°');
    }
  });

  // Review 2026-11-23: a gutter was a width across against a height down,
  // in fractions of the picture: 0.45 of a line on a phone screenshot, 1.6
  // on a desktop one.
  test('a gutter is as wide in line heights on a phone screenshot as on a '
      'desktop one', () {
    // Two words on one row 40 px apart, lines 40 px high: one line of text,
    // not two columns, on a 1080 × 2400 picture too.
    for (final (width, height) in [(1600, 1000), (1080, 2400)]) {
      final h = 40 / height;
      final left = line('Settings', 100 / width, 0.4, w: 300 / width, h: h);
      final right = line('saved', 440 / width, 0.4, w: 200 / width, h: h);
      expect(
        ocrBlocks([left, right], across: width / height),
        hasLength(1),
        reason: '$width × $height',
      );
      // A gutter of three line heights cuts.
      final far = line('Done', 520 / width, 0.4, w: 200 / width, h: h);
      expect(
        ocrBlocks([left, far], across: width / height),
        hasLength(2),
        reason: '$width × $height',
      );
    }
  });

  test('chains cut columns at the same gutter on any picture', () {
    // Right-hand lines a row above the left-hand ones and beside the first,
    // 1.3 line heights apart: no gutter, so the higher line comes first;
    // at 2 line heights the left column is a block of its own and comes
    // first.
    for (final (width, height) in [(1600, 1000), (1080, 2400)]) {
      for (final (gap, leftFirst) in [(52.0, false), (80.0, true)]) {
        next = 0;
        final h = 40 / height;
        final right = (300 + gap) / width;
        final lines = [
          line('right', right, 0.3, w: 200 / width, h: h),
          line('left 1', 100 / width, 0.3 + 2 * h, w: 200 / width, h: h),
          line('right 2', right, 0.3 + 2 * h, w: 200 / width, h: h),
          line('left 2', 100 / width, 0.3 + 4 * h, w: 200 / width, h: h),
        ];
        expect(
          texts(page(lines, width: width, height: height)).first.first,
          leftFirst ? 'left 1' : 'right',
          reason: '$width × $height, $gap px',
        );
      }
    }
  });

  // Review 2026-11-23: a line OCR split in two had the line under it follow
  // whichever piece ended lower, and the other piece stayed a chain of its
  // own; a column split in two was never joined.
  test('a line OCR split in two is one flow with the lines under it', () {
    final a = line('The quick brown', 0.1, 0.30, w: 0.25, h: 0.02);
    final b = line('fox jumps over', 0.365, 0.30, w: 0.23, h: 0.021);
    final c = line('the lazy dog and', 0.1, 0.33, w: 0.5, h: 0.02);
    final d = line('runs away.', 0.1, 0.36, w: 0.3, h: 0.02);
    expect(texts(page([a, b, c, d])), [
      ['The quick brown', 'fox jumps over', 'the lazy dog and', 'runs away.'],
    ]);
  });

  test('a column OCR split in two is one flow', () {
    final top = slanted('春风吹过安静', 500, 100, 260, 90);
    final bottom = slanted('的街道', 500, 380, 130, 90);
    final beside = slanted('孩子们在河边玩耍', 440, 100, 400, 90);
    // The column beside it continues the flow, after both pieces.
    expect(texts(page([top, bottom, beside])), [
      ['春风吹过安静', '的街道', '孩子们在河边玩耍'],
    ]);
    // A column far beside a flow of close columns is no row of it.
    next = 0;
    expect(
      texts(
        page([
          slanted('甲乙丙丁戊', 700, 100, 300, 90),
          slanted('一二三四五', 520, 100, 300, 90),
          slanted('六七八九十', 470, 100, 300, 90),
          slanted('天地玄黄宇', 420, 100, 300, 90),
        ]),
      ),
      unorderedEquals([
        ['甲乙丙丁戊'],
        ['一二三四五', '六七八九十', '天地玄黄宇'],
      ]),
    );
  });

  // Review 2026-11-23: signals the chains had thrown away.
  test('a wall between two lines ends the flow; between two pieces on a row '
      'it keeps them apart', () {
    final a = line('Settings', 0.1, 0.30, w: 0.3);
    final b = line('Display', 0.1, 0.33, w: 0.3);
    OcrDocument walled(List<OcrTextLine> lines, List<List<double>> rules) =>
        OcrDocument(
          width: 1000,
          height: 1000,
          lines: lines,
          regions: page(lines).regions,
          rules: rules,
        );
    expect(texts(walled([a, b], const [])), [
      ['Settings', 'Display'],
    ]);
    expect(
      texts(
        walled(
          [a, b],
          const [
            [0.05, 0.3245, 0.5, 0.001],
          ],
        ),
      ),
      [
        ['Settings'],
        ['Display'],
      ],
    );
    next = 0;
    final label = line('Name', 0.1, 0.5, w: 0.1);
    final piece = line('Value', 0.21, 0.5, w: 0.1);
    expect(texts(walled([label, piece], const [])), [
      ['Name', 'Value'],
    ]);
    expect(
      texts(
        walled(
          [label, piece],
          const [
            [0.2045, 0.49, 0.001, 0.04],
          ],
        ),
      ),
      [
        ['Name'],
        ['Value'],
      ],
    );
    // A line split at a wall stays apart, the line under it too.
    next = 0;
    final split = [
      line('The quick brown', 0.1, 0.30, w: 0.25, h: 0.02),
      line('fox jumps over', 0.365, 0.30, w: 0.23, h: 0.021),
      line('the lazy dog and', 0.1, 0.33, w: 0.5, h: 0.02),
    ];
    expect(
      texts(
        walled(split, const [
          [0.357, 0.29, 0.001, 0.04],
        ]),
      ).first,
      ['The quick brown'],
    );
  });

  test('lines on clearly different backgrounds are different flows; a page '
      'in light and in shade is one', () {
    OcrTextLine on(String text, double y, int background) => OcrTextLine(
      id: 'l${next++}',
      text: text,
      rect: [0.1, y, 0.4, 0.02],
      readingOrder: next,
      estimatedLineHeight: 0.02,
      ink: 0xFF202020,
      background: background,
    );
    expect(
      texts(
        page([
          on('A callout on blue', 0.30, 0xFFD6E8FF - 0x606000),
          on('the page under it', 0.33, 0xFFFFFFFF),
        ]),
      ),
      [
        ['A callout on blue'],
        ['the page under it'],
      ],
    );
    next = 0;
    expect(
      texts(
        page([
          on('A page in light', 0.30, 0xFFF2F2F2),
          on('and in shade', 0.33, 0xFFAAAAAA),
        ]),
      ),
      [
        ['A page in light', 'and in shade'],
      ],
    );
  });

  test('lines left and right of a gutter, each on rows of their own, read '
      'down the page in turn', () {
    // A chat: bubbles left and right, never side by side.
    final bubbles = [
      line('left one', 0.05, 0.10, w: 0.35),
      line('right one', 0.6, 0.18, w: 0.35),
      line('left two', 0.05, 0.26, w: 0.35),
      line('right two', 0.6, 0.34, w: 0.35),
    ];
    expect(ocrBlocks(bubbles).map((b) => b.map((l) => l.text).toList()), [
      ['left one'],
      ['right one'],
      ['left two'],
      ['right two'],
    ]);
  });
}
