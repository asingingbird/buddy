import 'package:buddy/services/ocr/ocr_rules.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

/// IMG-10 B (owner, 2026-11-22): frames, table rules and box borders are
/// walls a translation tries to stay inside. They are found in the picture's
/// pixels: thin straight lines, long, clearly apart from both sides of them.
void main() {
  img.Image page() {
    final p = img.Image(width: 800, height: 600);
    img.fill(p, color: img.ColorRgb8(245, 242, 235));
    return p;
  }

  void hLine(img.Image p, int x1, int x2, int y, {int thick = 2}) =>
      img.fillRect(
        p,
        x1: x1,
        y1: y,
        x2: x2,
        y2: y + thick - 1,
        color: img.ColorRgb8(200, 40, 40),
      );
  void vLine(img.Image p, int x, int y1, int y2, {int thick = 2}) =>
      img.fillRect(
        p,
        x1: x,
        y1: y1,
        x2: x + thick - 1,
        y2: y2,
        color: img.ColorRgb8(200, 40, 40),
      );

  List<List<int>> inPixels(List<List<double>> rules, img.Image p) => [
    for (final r in rules)
      [
        (r[0] * p.width).round(),
        (r[1] * p.height).round(),
        (r[2] * p.width).round(),
        (r[3] * p.height).round(),
      ],
  ];

  test('a frame\'s four sides and a table\'s rule are found', () {
    final p = page();
    hLine(p, 100, 700, 100);
    hLine(p, 100, 700, 500);
    vLine(p, 100, 100, 500);
    vLine(p, 698, 100, 500);
    hLine(p, 100, 700, 300, thick: 1);
    final found = inPixels(ocrRules(p), p);
    expect(found, hasLength(5), reason: '$found');
    // The middle rule: across the frame at y 300, a pixel thick.
    expect(
      found.any((r) => (r[1] - 300).abs() <= 1 && r[2] > 550 && r[3] <= 3),
      isTrue,
      reason: '$found',
    );
    // A side: down the frame at x 100.
    expect(
      found.any((r) => (r[0] - 100).abs() <= 1 && r[3] > 350 && r[2] <= 3),
      isTrue,
      reason: '$found',
    );
  });

  test('letter strokes, a dotted leader and the edge between two areas are '
      'not walls', () {
    final p = page();
    // Text: short strokes, 30 px at most.
    for (var x = 100; x < 600; x += 40) {
      img.fillRect(
        p,
        x1: x,
        y1: 200,
        x2: x + 29,
        y2: 202,
        color: img.ColorRgb8(20, 20, 20),
      );
      img.fillRect(
        p,
        x1: x,
        y1: 190,
        x2: x + 2,
        y2: 220,
        color: img.ColorRgb8(20, 20, 20),
      );
    }
    // A dotted leader: dots 3 px, 5 px apart.
    for (var x = 100; x < 700; x += 8) {
      img.fillRect(
        p,
        x1: x,
        y1: 400,
        x2: x + 2,
        y2: 402,
        color: img.ColorRgb8(20, 20, 20),
      );
    }
    // A dark band below y 500: an edge, not a line.
    img.fillRect(
      p,
      x1: 0,
      y1: 500,
      x2: 799,
      y2: 599,
      color: img.ColorRgb8(30, 30, 60),
    );
    expect(ocrRules(p), isEmpty);
  });

  test('a light border 30 levels from the page is a wall; a faint seam 20 '
      'levels from it, or a line between two areas, darker than both, also '
      'counts only when it stands out 25 levels', () {
    final p = page();
    // Light grey borders, as screenshots draw them: 30 and 20 levels.
    img.fillRect(
      p,
      x1: 100,
      y1: 100,
      x2: 700,
      y2: 100,
      color: img.ColorRgb8(215, 212, 205),
    );
    img.fillRect(
      p,
      x1: 100,
      y1: 200,
      x2: 700,
      y2: 200,
      color: img.ColorRgb8(225, 222, 215),
    );
    // A dark rule between a shaded band and the page.
    img.fillRect(
      p,
      x1: 0,
      y1: 300,
      x2: 799,
      y2: 399,
      color: img.ColorRgb8(200, 200, 200),
    );
    img.fillRect(
      p,
      x1: 100,
      y1: 400,
      x2: 700,
      y2: 401,
      color: img.ColorRgb8(40, 40, 40),
    );
    final found = inPixels(ocrRules(p), p);
    expect(found, hasLength(2), reason: '$found');
    expect(found.any((r) => (r[1] - 100).abs() <= 1), isTrue, reason: '$found');
    expect(found.any((r) => (r[1] - 400).abs() <= 1), isTrue, reason: '$found');
  });

  test('a rule up to five pixels thick is a wall, found by its middle', () {
    final p = page();
    hLine(p, 100, 700, 200, thick: 4);
    vLine(p, 400, 300, 560, thick: 5);
    final found = inPixels(ocrRules(p), p);
    expect(found, hasLength(2), reason: '$found');
    // Inside the rule: its middle rows are those with page on both sides.
    expect(
      found.any((r) => r[1] >= 200 && r[1] + r[3] <= 204 && r[2] > 550),
      isTrue,
      reason: '$found',
    );
    expect(
      found.any((r) => r[0] >= 400 && r[0] + r[2] <= 405 && r[3] > 220),
      isTrue,
      reason: '$found',
    );
  });

  test('a short line is not a wall: it must run at least 6% of the picture '
      'and 40 px', () {
    final p = page();
    hLine(p, 100, 140, 100); // 41 px of 800: under 6%
    hLine(p, 100, 160, 300); // 61 px: over 6% (48 px) and 40 px
    final found = inPixels(ocrRules(p), p);
    expect(found, hasLength(1), reason: '$found');
    expect((found.single[1] - 300).abs() <= 1, isTrue, reason: '$found');
  });

  test('a wall lying mostly inside recognized text is its strokes, and is '
      'left out; one outside or barely touching it stays', () {
    const line = [0.1, 0.1, 0.5, 0.05];
    final kept = ocrRulesOutsideText(
      const [
        [0.12, 0.12, 0.4, 0.004], // a row of dense strokes inside the line
        [0.1, 0.2, 0.5, 0.004], // a rule below it
        [0.3, 0.0, 0.004, 0.5], // a column rule crossing it: a tenth inside
      ],
      const [line],
    );
    expect(kept, const [
      [0.1, 0.2, 0.5, 0.004],
      [0.3, 0.0, 0.004, 0.5],
    ]);
  });

  test('a picture larger than the working size is read scaled down; the '
      'walls come back in its own proportions', () {
    final p = img.Image(width: 3200, height: 2400);
    img.fill(p, color: img.ColorRgb8(245, 242, 235));
    img.fillRect(
      p,
      x1: 400,
      y1: 1200,
      x2: 2800,
      y2: 1205,
      color: img.ColorRgb8(20, 20, 20),
    );
    final found = ocrRules(p);
    expect(found, hasLength(1));
    expect(found.single[1], closeTo(1200 / 2400, 0.003));
    expect(found.single[0], closeTo(400 / 3200, 0.004));
    expect(found.single[2], closeTo(2400 / 3200, 0.006));
  });
}
