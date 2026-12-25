import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/services/ocr/ocr_text_role.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

/// IMG-10 B (owner, 2026-11-22): a translation fits inside the frames and
/// rules around it at three quarters of its size or more, and crosses one
/// only when it cannot: three quarters of its matched size, also where it
/// starts from its source's (owner, 2026-12-01, SE-TR-52 B).
void main() {
  /// The test page's overlay: a 400 × 200 page, a source line at y 80–100
  /// from [left] (x 20 unless given) between two lines of other text (y
  /// 50–70 and 110–130, x [othersFrom]–[othersTo]), and a red rule down the
  /// page at x 200 (a wall when [wall]), with [extraWalls] drawn red too.
  Widget overlayOf(
    String tgt, {
    Key? key,
    bool wall = true,
    int left = 20,
    int width = 100,
    int othersFrom = 0,
    int othersTo = 400,
    OcrTextRole role = OcrTextRole.paragraph,
    List<List<double>> extraWalls = const [],
    bool others = true,
    List<int> othersY = const [50, 110],
    List<List<double>> extraObstacles = const [],
  }) {
    final page = img.Image(width: 400, height: 200);
    img.fill(page, color: img.ColorRgb8(250, 250, 250));
    for (final y in [if (others) ...othersY, 80]) {
      final right = y == 80 ? left + width : othersTo;
      for (var x = (y == 80 ? left : othersFrom); x < right; x += 6) {
        img.fillRect(
          page,
          x1: x,
          y1: y + 2,
          x2: x + 3,
          y2: y + 17,
          color: img.ColorRgb8(20, 20, 20),
        );
      }
    }
    img.fillRect(
      page,
      x1: 200,
      y1: 0,
      x2: 201,
      y2: 199,
      color: img.ColorRgb8(200, 40, 40),
    );
    for (final w in extraWalls) {
      img.fillRect(
        page,
        x1: (w[0] * 400).round(),
        y1: (w[1] * 200).round(),
        x2: ((w[0] + w[2]) * 400).round() - 1,
        y2: ((w[1] + w[3]) * 200).round() - 1,
        color: img.ColorRgb8(200, 40, 40),
      );
    }
    final own = [left / 400, 0.4, width / 400, 0.1];
    return TranslateImageOverlay(
      key: key,
      bytes: img.encodePng(page),
      boxes: [
        OcrBox(
          box: own,
          regionRect: own,
          sourceBoxes: [own],
          lineHeight: 0.1,
          src: 'source',
          tgt: tgt,
          ink: 0xFF141414,
          role: role,
        ),
      ],
      obstacles: [
        if (others)
          for (final y in othersY)
            [othersFrom / 400, y / 200, (othersTo - othersFrom) / 400, 0.1],
        own,
        ...extraObstacles,
      ],
      walls: [
        if (wall) const [0.5, 0.0, 0.005, 1.0],
        ...extraWalls,
      ],
      displaySize: const Size(400, 200),
    );
  }

  /// The leftmost and rightmost x of dark ink in [out] between the other
  /// lines (y 74–106).
  (int, int) spanIn(img.Image out) {
    var leftmost = 400, right = -1;
    for (var y = 74; y < 106; y++) {
      for (var x = 0; x < 400; x++) {
        final p = out.getPixel(x, y);
        if (p.r < 80 && p.g < 80 && p.b < 80) {
          if (x > right) right = x;
          if (x < leftmost) leftmost = x;
        }
      }
    }
    return (leftmost, right);
  }

  /// [spanIn] the exported [overlayOf].
  Future<(int, int)> inkSpan(
    WidgetTester tester,
    String tgt, {
    bool wall = true,
    int left = 20,
    int width = 100,
    int othersFrom = 0,
    int othersTo = 400,
    OcrTextRole role = OcrTextRole.paragraph,
    List<List<double>> extraWalls = const [],
    bool others = true,
    List<int> othersY = const [50, 110],
    List<List<double>> extraObstacles = const [],
  }) async {
    final key = GlobalKey<TranslateImageOverlayState>();
    await tester.pumpWidget(
      MaterialApp(
        home: overlayOf(
          tgt,
          key: key,
          wall: wall,
          left: left,
          width: width,
          othersFrom: othersFrom,
          othersTo: othersTo,
          role: role,
          extraWalls: extraWalls,
          others: others,
          othersY: othersY,
          extraObstacles: extraObstacles,
        ),
      ),
    );
    final png = await tester.runAsync<Uint8List?>(
      () => key.currentState!.exportPng(),
    );
    await tester.pumpWidget(const SizedBox());
    return spanIn(img.decodePng(png!)!);
  }

  /// A 400 × 200 page: a source line x 20–120, y 80–100, between two lines
  /// of other text the full width (y 50–70 and 110–130), and a red rule down
  /// the page at x 200. Returns the rightmost x of dark ink drawn between
  /// the other lines.
  Future<int> rightmostInk(
    WidgetTester tester,
    String tgt, {
    bool wall = true,
    List<List<double>> extraWalls = const [],
  }) async =>
      (await inkSpan(tester, tgt, wall: wall, extraWalls: extraWalls)).$2;

  testWidgets('a word that fits inside the rule at three quarters of its '
      'size or more stays inside it', (tester) async {
    // 10 letters: about 204 px at the source's 20.4 px, which the line
    // starts from (the owner's TR-52 A, 2026-11-30), 176 px of room inside.
    const word = 'ABCDEFGHIJ';
    expect(await rightmostInk(tester, word, wall: false), greaterThan(200));
    expect(await rightmostInk(tester, word), lessThan(200));
  });

  testWidgets('a word that fits inside at three quarters of its matched size '
      'stays inside the rule, below three quarters of the source\'s size it '
      'starts from', (tester) async {
    // 12 letters fit inside at about 14.4 px: three quarters of their
    // matched 17 px or more, though under three quarters of the source's
    // 20.4 px they start from (TR-52 A). The walls hold a translation down
    // to three quarters of its matched size (the owner's SE-TR-52 B,
    // 2026-12-01): TR-52 A had moved them with the floor (IMG-7 A), and on
    // the owner's picture an item crossed the red frame it stayed inside.
    const word = 'ABCDEFGHIJKL';
    expect(await rightmostInk(tester, word, wall: false), greaterThan(200));
    expect(await rightmostInk(tester, word), lessThan(200));
  });

  testWidgets('a word that cannot fit inside at three quarters crosses the '
      'rule, as before walls', (tester) async {
    // 20 letters: 255 px even at three quarters of 17 px.
    expect(
      await rightmostInk(tester, 'ABCDEFGHIJKLMNOPQRST'),
      greaterThan(200),
    );
  });

  testWidgets('inside the walls the translation keeps its start where the '
      'source\'s was, rather than sliding over what lies before it', (
    tester,
  ) async {
    // The source x 120–170 and the lines above and below it x 120–175, the
    // rule at 200, open picture to their left. The 12 letters need 153 px
    // even at 3/4 of 17 px: sliding left they would fit inside; held at
    // their start they cannot, and cross the rule as before walls.
    final (left, right) = await inkSpan(
      tester,
      'ABCDEFGHIJKL',
      left: 120,
      width: 50,
      othersFrom: 120,
      othersTo: 175,
    );
    expect(left, greaterThanOrEqualTo(118));
    expect(right, greaterThan(200));
    // With room enough between its start and the rule, it stays between them.
    final (l2, r2) = await inkSpan(tester, 'ABCDEFGH', left: 60, width: 60);
    expect(l2, greaterThanOrEqualTo(58));
    expect(r2, lessThan(200));
  });

  testWidgets('a short line widening a little to the left and aligned back '
      'to its start is not held: it stays one line, as without walls', (
    tester,
  ) async {
    // The source x 100–200 alone, room around it, and a wall far below it
    // that limits nothing. 'ABCD EFG', at the source's 20.4 px (TR-52 A),
    // needs about 67 px more than its source: half its width (50 px) after
    // it and the rest before, then it is aligned back to its start, x
    // 100–267. Wrapped, it would end near x 190.
    for (final walls in const [
      <List<double>>[],
      [
        [0.0, 0.95, 1.0, 0.01],
      ],
    ]) {
      final (left, right) = await inkSpan(
        tester,
        'ABCD EFG',
        wall: false,
        left: 100,
        others: false,
        extraWalls: walls,
      );
      expect(left, greaterThanOrEqualTo(98), reason: 'walls: $walls');
      expect(right, inInclusiveRange(250, 290), reason: 'walls: $walls');
    }
  });

  testWidgets('where the walls change nothing, a translation is placed as '
      'without them, its aligned edge not held', (tester) async {
    // A label x 300–350 ends where the lines above and below it end, an
    // icon just before it (x 270–298): 'AB C', at the source's 20.4 px
    // (TR-52 A), widens past its end by about 20 px, walls or not, and is
    // drawn on one line. Held at its source's end it would wrap. The only
    // wall is a rule far below.
    for (final walls in const [
      <List<double>>[],
      [
        [0.0, 0.95, 1.0, 0.01],
      ],
    ]) {
      final (left, right) = await inkSpan(
        tester,
        'AB C',
        wall: false,
        left: 300,
        width: 50,
        othersFrom: 250,
        othersTo: 350,
        othersY: const [30, 150],
        role: OcrTextRole.label,
        extraObstacles: const [
          [270 / 400, 0.4, 28 / 400, 0.1],
        ],
        extraWalls: walls,
      );
      expect(left, greaterThanOrEqualTo(298), reason: 'walls: $walls');
      expect(right, greaterThan(360), reason: 'walls: $walls');
    }
  });

  testWidgets('a translation aligned to its end keeps that end inside the '
      'walls, rather than sliding past it', (tester) async {
    // The mirror: a label x 230–280 ends where the lines around it end
    // (x 215–280), the rule at 200 before them, open picture after them.
    // Held at its end the translation cannot fit between the rule and it,
    // and crosses the rule as before walls.
    final (left, right) = await inkSpan(
      tester,
      'ABCDEFGHIJKL',
      left: 230,
      width: 50,
      othersFrom: 215,
      othersTo: 280,
      role: OcrTextRole.label,
    );
    expect(right, lessThanOrEqualTo(282));
    expect(left, lessThan(200));
  });

  testWidgets('a rule through the source itself, a frame side its text '
      'sits on, is not a wall for it: it is placed as without walls', (
    tester,
  ) async {
    // The source x 320–370 near the picture's right edge: its translation
    // slides left, at its matched size, to fit. A red rule across the page
    // through the source's lower part does not hold it at its start.
    Future<int> leftmost(List<List<double>> walls) async => (await inkSpan(
      tester,
      'ABCDE',
      wall: false,
      left: 320,
      width: 50,
      extraWalls: walls,
    )).$1;
    final without = await leftmost(const []);
    expect(without, lessThan(318));
    expect(
      await leftmost(const [
        [0.0, 0.48, 1.0, 0.01],
      ]),
      without,
    );
  });

  testWidgets('the picture on screen is drawn again when its walls arrive', (
    tester,
  ) async {
    final picture = overlayOf('ABCDEFGHIJ') as TranslateImageOverlay;
    Future<int> rightmostOnScreen({
      required bool wall,
      required bool Function(int right) drawn,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 400,
              height: 200,
              child: TranslateImageOverlay(
                key: const ValueKey('overlay'),
                bytes: picture.bytes,
                boxes: picture.boxes,
                obstacles: picture.obstacles,
                walls: wall ? picture.walls : const [],
              ),
            ),
          ),
        ),
      );
      // What shows until the drawing is ready: the photo, then the last
      // drawing.
      var right = -1;
      for (var i = 0; i < 30 && !drawn(right); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        // A drawing finished during the wait is shown a frame later.
        await tester.pump();
        await tester.pump();
        // A copy: the overlay lets its drawing go when the next is ready.
        final shown = tester
            .widget<RawImage>(find.byType(RawImage))
            .image!
            .clone();
        final rgba = await tester.runAsync(
          () => shown.toByteData(format: ui.ImageByteFormat.rawRgba),
        );
        shown.dispose();
        right = spanIn(
          img.Image.fromBytes(
            width: shown.width,
            height: shown.height,
            bytes: rgba!.buffer,
            numChannels: 4,
          ),
        ).$2;
      }
      return right;
    }

    // The same overlay, its walls given after it was first drawn: the same
    // picture, boxes and obstacles.
    expect(
      await rightmostOnScreen(wall: false, drawn: (right) => right > 125),
      greaterThan(200),
    );
    // Past the source's end (x 120) but short of the rule: the translation
    // drawn again inside it, not the photo or the last drawing.
    expect(
      await rightmostOnScreen(
        wall: true,
        drawn: (right) => right > 125 && right < 200,
      ),
      inInclusiveRange(130, 199),
    );
    await tester.pumpWidget(const SizedBox());
  });

  test('walls survive a restart with their image', () {
    const entry = ImageEntry(
      id: 'i1',
      walls: [
        [0.5, 0.0, 0.005, 1.0],
      ],
    );
    expect(ImageEntry.fromJson(entry.toJson()).walls, entry.walls);
    expect(const ImageEntry(id: 'i2').toJson().keys, isNot(contains('walls')));
  });
}
