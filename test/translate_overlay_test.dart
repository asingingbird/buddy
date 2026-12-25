import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/features/translate/translate_overlay_helpers.dart';
import 'package:buddy/services/ocr/ocr_text_role.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

void main() {
  group('overlay text measurement and final layout', () {
    test('short text keeps its meaningful width below the maximum', () {
      final painter = measureOverlayText(
        'Short',
        fontSize: 18,
        maxWidth: 200,
        direction: TextDirection.ltr,
        alignment: TextAlign.start,
        color: Colors.black,
      );

      expect(painter.width, lessThan(200));
    });

    test('unbreakable long text does not falsely fit a one-line slot', () {
      final painter = measureOverlayText(
        'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789',
        fontSize: 18,
        maxWidth: 80,
        direction: TextDirection.ltr,
        alignment: TextAlign.start,
        color: Colors.black,
      );

      expect(painter.height, greaterThan(20));
    });
  });

  test('matches translated font size to the detected source line height', () {
    expect(sourceMatchedTranslationFontSize(20), 17);
    expect(sourceMatchedTranslationFontSize(40), 34);
  });

  test('normalizes OCR noise without flattening source type hierarchy', () {
    expect(sourceMatchedTranslationFontSizes([19, 20, 21, 40]), [
      17,
      17,
      17,
      34,
    ]);
  });

  group('expandedLineMasks', () {
    test('expands masks proportionally and clamps to image bounds', () {
      final masks = expandedLineMasks([
        [0.1, 0.1, 0.2, 0.1],
      ], 0.1);
      expect(masks.length, 1);
      final r = masks[0];
      // padY = 0.1 * 0.15 = 0.015, padX = 0.1 * 0.25 = 0.025
      // left = 0.1 - 0.025 = 0.075
      // top = 0.1 - 0.015 = 0.085
      // right = 0.3 + 0.025 = 0.325 -> width = 0.25
      // bottom = 0.2 + 0.015 = 0.215 -> height = 0.13
      expect(r[0], closeTo(0.075, 0.001));
      expect(r[1], closeTo(0.085, 0.001));
      expect(r[2], closeTo(0.25, 0.001));
      expect(r[3], closeTo(0.13, 0.001));
    });

    test('stops the expansion at a neighboring unchanged box', () {
      // The source line sits at x 0.1..0.3; an unrelated, untranslated line
      // (an "obstacle") starts right after it at x 0.32. Unpadded, the mask
      // would expand to x 0.325, just grazing the obstacle — with the
      // obstacle listed, the expansion must stop at the obstacle's edge
      // instead of covering any of its pixels.
      final masks = expandedLineMasks(
        [
          [0.1, 0.1, 0.2, 0.1],
        ],
        0.1,
        obstacles: [
          [0.32, 0.1, 0.2, 0.1],
        ],
      );
      expect(masks.length, 1);
      final r = masks[0];
      final right = r[0] + r[2];
      expect(right, lessThanOrEqualTo(0.32));
      // Every other edge still expands normally: the obstacle only
      // constrains the side it actually collides with.
      expect(r[0], closeTo(0.075, 0.001));
      expect(r[1], closeTo(0.085, 0.001));
      expect(r[3], closeTo(0.13, 0.001));
    });

    test('never produces negative width or height under obstacle pressure', () {
      // Obstacles pressing in from both the left and right sides in the same
      // pass could otherwise cross each other and invert the mask; the
      // helper must clamp so width/height can shrink to zero but never go
      // negative.
      final masks = expandedLineMasks(
        [
          [0.1, 0.1, 0.02, 0.1],
        ],
        0.1,
        obstacles: [
          [0.0, 0.1, 0.11, 0.1], // presses in from the left
          [0.11, 0.1, 0.2, 0.1], // presses in from the right
        ],
      );
      expect(masks.length, 1);
      final r = masks[0];
      expect(r[2], greaterThanOrEqualTo(0.0));
      expect(r[3], greaterThanOrEqualTo(0.0));
    });
  });

  group('detectTextAlign', () {
    test('left-aligned single-line label uses start alignment', () {
      // The line sits flush with the container's left edge — well outside
      // the 10% center tolerance — so it reads as start-aligned, not center.
      final align = detectTextAlign(OcrTextRole.label, [
        const Rect.fromLTWH(0, 0, 40, 20),
      ], const Rect.fromLTWH(0, 0, 200, 20));
      expect(align, TextAlign.start);
    });

    test('centered single-line button uses center alignment', () {
      // The button's center coincides with the container's center.
      final align = detectTextAlign(OcrTextRole.button, [
        const Rect.fromLTWH(80, 0, 40, 20),
      ], const Rect.fromLTWH(0, 0, 200, 20));
      expect(align, TextAlign.center);
    });

    test('right-aligned single-line label uses end alignment', () {
      // The line's center sits well past the container's right-hand
      // tolerance band, so it reads as end-aligned.
      final align = detectTextAlign(OcrTextRole.label, [
        const Rect.fromLTWH(160, 0, 40, 20),
      ], const Rect.fromLTWH(0, 0, 200, 20));
      expect(align, TextAlign.end);
    });

    test('paragraph uses start alignment', () {
      final align = detectTextAlign(OcrTextRole.paragraph, [
        const Rect.fromLTWH(0, 0, 100, 20),
      ], const Rect.fromLTWH(0, 0, 100, 20));
      expect(align, TextAlign.start);
    });

    test('multi-line paragraph start detects start alignment from cues', () {
      final align = detectTextAlign(OcrTextRole.metadata, [
        const Rect.fromLTWH(10, 0, 100, 20),
        const Rect.fromLTWH(11, 20, 50, 20),
      ], const Rect.fromLTWH(0, 0, 150, 40));
      expect(align, TextAlign.start);
    });

    // The owner's TR-54.3 A (2026-11-30): a paragraph of two or more lines
    // takes the cues the other roles have. Before, every paragraph was drawn
    // from its start, so a dialog's centred message, a poster's two-line
    // title or a slide's centred heading lost its centring.
    test('a paragraph of centred lines is centred', () {
      const region = Rect.fromLTWH(0, 0, 1000, 1000);
      for (final (name, lines) in const [
        (
          "a dialog's message",
          [Rect.fromLTWH(330, 300, 340, 30), Rect.fromLTWH(380, 345, 240, 30)],
        ),
        (
          "a poster's title",
          [Rect.fromLTWH(300, 200, 400, 80), Rect.fromLTWH(360, 300, 280, 80)],
        ),
        (
          "a slide's heading",
          [
            Rect.fromLTWH(250, 400, 500, 50),
            Rect.fromLTWH(350, 460, 300, 50),
            Rect.fromLTWH(300, 520, 400, 50),
          ],
        ),
      ]) {
        expect(
          detectTextAlign(OcrTextRole.paragraph, lines, region),
          TextAlign.center,
          reason: name,
        );
      }
    });

    test('a paragraph whose right edges agree is drawn from its end', () {
      expect(
        detectTextAlign(OcrTextRole.paragraph, const [
          Rect.fromLTWH(400, 100, 500, 30),
          Rect.fromLTWH(620, 140, 280, 30),
          Rect.fromLTWH(540, 180, 361, 30),
        ], const Rect.fromLTWH(0, 0, 1000, 300)),
        TextAlign.end,
      );
    });

    // The owner's BD-TR-54.3 B (2026-12-01): a two-line paragraph whose
    // right edges agree and whose first line starts later than its second
    // keeps its start. A Chinese paragraph indents its first line two
    // characters, so with a full second line it looked just like a
    // right-aligned two-line block and its translation was drawn from its
    // end, ragged on the left. The cost: a right-aligned two-line block
    // whose first line is the shorter, of the same shape, is drawn from its
    // start too.
    test('a two-line paragraph whose first line is indented keeps its '
        'start, its right edges agreeing', () {
      const region = Rect.fromLTWH(0, 0, 1000, 300);
      for (final lines in const [
        [Rect.fromLTWH(160, 100, 540, 30), Rect.fromLTWH(100, 140, 600, 30)],
        // Listed bottom line first.
        [Rect.fromLTWH(100, 140, 600, 30), Rect.fromLTWH(160, 100, 540, 30)],
      ]) {
        expect(
          detectTextAlign(OcrTextRole.paragraph, lines, region),
          TextAlign.start,
          reason: '$lines',
        );
      }
    });

    test('a two-line paragraph whose right edges agree and whose first '
        'line is the longer is drawn from its end', () {
      expect(
        detectTextAlign(OcrTextRole.paragraph, const [
          Rect.fromLTWH(400, 100, 500, 30),
          Rect.fromLTWH(620, 140, 280, 30),
        ], const Rect.fromLTWH(0, 0, 1000, 300)),
        TextAlign.end,
      );
    });

    test('a paragraph of three lines whose right edges agree, its first '
        'the shortest, is drawn from its end', () {
      // Lines after the first that do not start together: not prose.
      expect(
        detectTextAlign(OcrTextRole.paragraph, const [
          Rect.fromLTWH(620, 100, 280, 30),
          Rect.fromLTWH(400, 140, 500, 30),
          Rect.fromLTWH(540, 180, 361, 30),
        ], const Rect.fromLTWH(0, 0, 1000, 300)),
        TextAlign.end,
      );
    });

    test('two lines of a label or a button whose right edges agree keep '
        'their end, the first indented or not', () {
      const region = Rect.fromLTWH(0, 0, 1000, 300);
      for (final role in [OcrTextRole.label, OcrTextRole.button]) {
        for (final lines in const [
          [Rect.fromLTWH(160, 100, 540, 30), Rect.fromLTWH(100, 140, 600, 30)],
          [Rect.fromLTWH(400, 100, 500, 30), Rect.fromLTWH(620, 140, 280, 30)],
        ]) {
          expect(
            detectTextAlign(role, lines, region),
            TextAlign.end,
            reason: '${role.name} $lines',
          );
        }
      }
    });

    test('a paragraph of prose stays start-aligned: ragged, justified, '
        'indented or hanging', () {
      const region = Rect.fromLTWH(0, 0, 1000, 400);
      for (final (name, lines) in const [
        (
          'ragged on the right',
          [
            Rect.fromLTWH(100, 100, 600, 30),
            Rect.fromLTWH(101, 140, 520, 30),
            Rect.fromLTWH(100, 180, 300, 30),
          ],
        ),
        // Lines of one width make the middles and both edges agree alike:
        // a tie keeps the start.
        (
          'justified, its lines of one width',
          [
            Rect.fromLTWH(100, 100, 600, 30),
            Rect.fromLTWH(101, 140, 598, 30),
            Rect.fromLTWH(100, 180, 600, 30),
          ],
        ),
        (
          'justified, its first line indented and its last nearly full',
          [
            Rect.fromLTWH(160, 100, 540, 30),
            Rect.fromLTWH(100, 140, 600, 30),
            Rect.fromLTWH(101, 180, 584, 30),
          ],
        ),
        (
          'its first line hanging, as a list item',
          [
            Rect.fromLTWH(100, 100, 600, 30),
            Rect.fromLTWH(140, 140, 560, 30),
            Rect.fromLTWH(140, 180, 520, 30),
          ],
        ),
      ]) {
        expect(
          detectTextAlign(OcrTextRole.paragraph, lines, region),
          TextAlign.start,
          reason: name,
        );
      }
    });
  });

  group('region-aware production alignment', () {
    OcrBox boxFor(List<double> lineRect, List<double> regionRect) => OcrBox(
      box: lineRect,
      regionRect: regionRect,
      sourceBoxes: [lineRect],
      lineHeight: lineRect[3],
      src: 'source',
      tgt: 'target',
      role: OcrTextRole.label,
    );

    for (final expectation in <(String, List<double>, TextAlign)>[
      ('left', [0.10, 0.2, 0.15, 0.05], TextAlign.start),
      ('center', [0.425, 0.2, 0.15, 0.05], TextAlign.center),
      ('right', [0.75, 0.2, 0.15, 0.05], TextAlign.end),
    ]) {
      test(
        '${expectation.$1} source alignment uses the layout region bounds',
        () {
          final box = boxFor(expectation.$2, const [0.10, 0.15, 0.80, 0.15]);
          expect(detectOcrBoxTextAlign(box, 1000, 1000), expectation.$3);
        },
      );
    }

    test('a box\'s own lines are not its neighbours', () {
      // Right of its region's middle, and among the lines it is given only
      // itself: the region rule, not a match with its own left edge.
      final box = boxFor(
        const [0.75, 0.2, 0.15, 0.05],
        const [0.10, 0.15, 0.80, 0.15],
      );
      expect(
        detectOcrBoxTextAlign(
          box,
          1000,
          1000,
          lines: const [
            [0.75, 0.2, 0.15, 0.05],
          ],
        ),
        TextAlign.end,
      );
      // Another line starting where it starts: start.
      expect(
        detectOcrBoxTextAlign(
          box,
          1000,
          1000,
          lines: const [
            [0.75, 0.2, 0.15, 0.05],
            [0.751, 0.26, 0.05, 0.05],
          ],
        ),
        TextAlign.start,
      );
    });

    test('a region without alignment bounds preserves start alignment', () {
      const box = OcrBox(
        box: [0.4, 0.2, 0.2, 0.05],
        sourceBoxes: [
          [0.4, 0.2, 0.2, 0.05],
        ],
        src: 'Source',
        tgt: '译文',
        role: OcrTextRole.button,
      );

      expect(detectOcrBoxTextAlign(box, 1000, 1000), TextAlign.start);
    });

    test('the block keeps the source line\'s own start, centre or end, '
        'wherever the line sits in its region', () {
      const source = Rect.fromLTWH(120, 20, 40, 20);
      const image = Rect.fromLTWH(0, 0, 400, 100);

      Rect place(TextAlign alignment) => alignedOverlayRect(
        source: source,
        blockSize: const Size(30, 20),
        alignment: alignment,
        image: image,
      );

      expect(place(TextAlign.start).left, source.left);
      expect(place(TextAlign.center).center.dx, source.center.dx);
      expect(place(TextAlign.end).right, source.right);
    });

    test('a single line takes its alignment from the lines just above and '
        'below it in its column, before its region', () {
      // A label right of its region's centre, as a sidebar's are in a
      // region as wide as the window: the region alone says end.
      const label = Rect.fromLTWH(700, 100, 120, 20);
      const region = Rect.fromLTWH(0, 0, 1000, 600);
      expect(
        detectTextAlign(OcrTextRole.label, [label], region),
        TextAlign.end,
      );
      // The value under it starts where it starts: a list, read from the left.
      expect(
        detectTextAlign(
          OcrTextRole.label,
          [label],
          region,
          neighbours: const [Rect.fromLTWH(702, 130, 200, 20)],
        ),
        TextAlign.start,
      );
      // Right edges that match: a column of figures.
      expect(
        detectTextAlign(
          OcrTextRole.metadata,
          [label],
          region,
          neighbours: const [Rect.fromLTWH(640, 130, 178, 20)],
        ),
        TextAlign.end,
      );
      // A right edge shared on the region's left side: still end.
      expect(
        detectTextAlign(
          OcrTextRole.metadata,
          [const Rect.fromLTWH(100, 100, 120, 20)],
          region,
          neighbours: const [Rect.fromLTWH(40, 130, 178, 20)],
        ),
        TextAlign.end,
      );
      // Only the centres match: a centred heading over a wider line.
      expect(
        detectTextAlign(
          OcrTextRole.label,
          [const Rect.fromLTWH(100, 100, 120, 20)],
          region,
          neighbours: const [Rect.fromLTWH(60, 130, 200, 20)],
        ),
        TextAlign.center,
      );
      // A middle off by more than a quarter of the line's height is chance:
      // an item whose icon OCR read apart from it, under a wider item.
      expect(
        detectTextAlign(
          OcrTextRole.label,
          [label],
          region,
          neighbours: const [Rect.fromLTWH(648, 130, 240, 20)],
        ),
        TextAlign.end,
      );
      // Too far below, or in another column: no evidence, the region rule.
      for (final far in const [
        Rect.fromLTWH(702, 200, 200, 20),
        Rect.fromLTWH(300, 130, 200, 20),
      ]) {
        expect(
          detectTextAlign(
            OcrTextRole.label,
            [label],
            region,
            neighbours: [far],
          ),
          TextAlign.end,
          reason: '$far',
        );
      }
    });

    test('oversized block saturates to finite image geometry', () {
      final rect = alignedOverlayRect(
        source: const Rect.fromLTWH(120, 20, 40, 20),
        blockSize: const Size(800, 300),
        alignment: TextAlign.center,
        image: const Rect.fromLTWH(0, 0, 400, 100),
      );

      expect(rect, const Rect.fromLTWH(0, 0, 400, 100));
      expect(
        [rect.left, rect.top, rect.width, rect.height].every((v) => v.isFinite),
        isTrue,
      );
    });
  });

  testWidgets('grown translated ink preserves center and end anchors', (
    tester,
  ) async {
    final scenarios =
        <
          ({
            String name,
            OcrBox box,
            List<List<double>> obstacles,
            double anchor,
            double tolerance,
          })
        >[
          (
            name: 'long centered button',
            box: const OcrBox(
              box: [0.45, 0.40, 0.10, 0.12],
              regionRect: [0.10, 0.36, 0.80, 0.20],
              sourceBoxes: [
                [0.45, 0.40, 0.10, 0.12],
              ],
              lineHeight: 0.12,
              src: 'OK',
              tgt: 'A much longer centered button translation',
              role: OcrTextRole.button,
            ),
            obstacles: const [],
            anchor: 200,
            tolerance: 16,
          ),
          (
            name: 'centered button boxed by vertical neighbors',
            box: const OcrBox(
              box: [0.45, 0.40, 0.10, 0.12],
              regionRect: [0.10, 0.36, 0.80, 0.20],
              sourceBoxes: [
                [0.45, 0.40, 0.10, 0.12],
              ],
              lineHeight: 0.12,
              src: 'OK',
              tgt: 'Long centered text forced to wrap between neighbors',
              role: OcrTextRole.button,
            ),
            obstacles: const [
              [0.12, 0.20, 0.76, 0.15],
              [0.12, 0.58, 0.76, 0.15],
            ],
            anchor: 200,
            tolerance: 20,
          ),
          (
            name: 'short end value',
            box: const OcrBox(
              box: [0.78, 0.40, 0.12, 0.12],
              regionRect: [0.10, 0.36, 0.80, 0.20],
              sourceBoxes: [
                [0.78, 0.40, 0.12, 0.12],
              ],
              lineHeight: 0.12,
              src: r'$8',
              tgt: r'$80',
              role: OcrTextRole.metadata,
            ),
            obstacles: const [],
            anchor: 360,
            tolerance: 12,
          ),
          (
            name: 'long end value grows left',
            box: const OcrBox(
              box: [0.78, 0.40, 0.12, 0.12],
              regionRect: [0.10, 0.36, 0.80, 0.20],
              sourceBoxes: [
                [0.78, 0.40, 0.12, 0.12],
              ],
              lineHeight: 0.12,
              src: r'$8',
              tgt: r'$123,456.78 translated total',
              role: OcrTextRole.metadata,
            ),
            obstacles: const [],
            anchor: 360,
            tolerance: 16,
          ),
          (
            name: 'one long word shrinks until it fits, end anchored',
            box: const OcrBox(
              box: [0.78, 0.40, 0.12, 0.12],
              regionRect: [0.10, 0.36, 0.80, 0.20],
              sourceBoxes: [
                [0.78, 0.40, 0.12, 0.12],
              ],
              lineHeight: 0.12,
              src: r'$8',
              tgt: r'$123456789012345678901234567890',
              role: OcrTextRole.metadata,
            ),
            obstacles: const [
              [0.10, 0.05, 0.80, 0.15],
              [0.10, 0.75, 0.80, 0.15],
              [0.00, 0.36, 0.35, 0.20],
            ],
            anchor: 360,
            tolerance: 18,
          ),
        ];

    for (final scenario in scenarios) {
      final source = img.Image(width: 400, height: 120);
      img.fill(source, color: img.ColorRgb8(255, 255, 255));
      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 400,
            height: 120,
            child: TranslateImageOverlay(
              bytes: Uint8List.fromList(img.encodePng(source)),
              boxes: [scenario.box],
              obstacles: scenario.obstacles,
            ),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 250)),
      );
      await tester.pump();

      final rendered = tester.widget<RawImage>(find.byType(RawImage)).image!;
      final data = await tester.runAsync(
        () => rendered.toByteData(format: ui.ImageByteFormat.rawRgba),
      );
      var left = rendered.width;
      var right = -1;
      for (var y = 0; y < rendered.height; y++) {
        for (var x = 0; x < rendered.width; x++) {
          final offset = (y * rendered.width + x) * 4;
          if (data!.getUint8(offset) < 80 &&
              data.getUint8(offset + 1) < 80 &&
              data.getUint8(offset + 2) < 80) {
            left = x < left ? x : left;
            right = x > right ? x : right;
          }
        }
      }
      expect(right, greaterThanOrEqualTo(left), reason: scenario.name);
      final inkAnchor = scenario.box.role == OcrTextRole.button
          ? (left + right + 1) / 2
          : right + 1.0;
      expect(
        inkAnchor,
        closeTo(scenario.anchor, scenario.tolerance),
        reason: scenario.name,
      );
      expect(tester.takeException(), isNull, reason: scenario.name);
    }
  });

  testWidgets('hostile oversized persisted geometry renders safely', (
    tester,
  ) async {
    final source = img.Image(width: 80, height: 40);
    img.fill(source, color: img.ColorRgb8(245, 244, 240));
    await tester.pumpWidget(
      MaterialApp(
        home: TranslateImageOverlay(
          bytes: Uint8List.fromList(img.encodePng(source)),
          boxes: const [
            OcrBox(
              box: [0.1, 0.1, 10, 10],
              regionRect: [0, 0, 20, 20],
              sourceBoxes: [
                [0.1, 0.1, 10, 10],
              ],
              lineHeight: 10,
              src: 'source',
              tgt: 'X',
              role: OcrTextRole.button,
            ),
          ],
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 250)),
    );
    await tester.pump();

    expect(find.byType(RawImage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'real overlay paints start center and end ink at distinct anchors',
    (tester) async {
      final source = img.Image(width: 400, height: 120);
      img.fill(source, color: img.ColorRgb8(255, 255, 255));
      const boxes = [
        OcrBox(
          box: [0.05, 0.10, 0.10, 0.15],
          regionRect: [0.05, 0.08, 0.90, 0.19],
          sourceBoxes: [
            [0.05, 0.10, 0.10, 0.15],
          ],
          lineHeight: 0.15,
          src: 'AAA',
          tgt: 'XXX',
          role: OcrTextRole.label,
        ),
        OcrBox(
          box: [0.45, 0.42, 0.10, 0.15],
          regionRect: [0.05, 0.40, 0.90, 0.19],
          sourceBoxes: [
            [0.45, 0.42, 0.10, 0.15],
          ],
          lineHeight: 0.15,
          src: 'AAA',
          tgt: 'XXX',
          role: OcrTextRole.button,
        ),
        OcrBox(
          box: [0.85, 0.74, 0.10, 0.15],
          regionRect: [0.05, 0.72, 0.90, 0.19],
          sourceBoxes: [
            [0.85, 0.74, 0.10, 0.15],
          ],
          lineHeight: 0.15,
          src: 'AAA',
          tgt: 'XXX',
          role: OcrTextRole.label,
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 400,
            height: 120,
            child: TranslateImageOverlay(
              bytes: Uint8List.fromList(img.encodePng(source)),
              boxes: boxes,
            ),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pump();

      final rendered = tester.widget<RawImage>(find.byType(RawImage)).image!;
      final data = await tester.runAsync(
        () => rendered.toByteData(format: ui.ImageByteFormat.rawRgba),
      );
      expect(data, isNotNull);

      Rect inkBounds(int top, int bottom) {
        var left = rendered.width;
        var right = -1;
        var inkTop = rendered.height;
        var inkBottom = -1;
        for (var y = top; y < bottom; y++) {
          for (var x = 0; x < rendered.width; x++) {
            final offset = (y * rendered.width + x) * 4;
            if (data!.getUint8(offset) < 80 &&
                data.getUint8(offset + 1) < 80 &&
                data.getUint8(offset + 2) < 80) {
              left = x < left ? x : left;
              right = x > right ? x : right;
              inkTop = y < inkTop ? y : inkTop;
              inkBottom = y > inkBottom ? y : inkBottom;
            }
          }
        }
        return Rect.fromLTRB(
          left.toDouble(),
          inkTop.toDouble(),
          (right + 1).toDouble(),
          (inkBottom + 1).toDouble(),
        );
      }

      final start = inkBounds(8, 34);
      final center = inkBounds(46, 72);
      final end = inkBounds(84, 116);
      expect(start.left, lessThan(80));
      expect(center.center.dx, closeTo(200, 12));
      expect(end.right, greaterThan(320));
      expect(start.center.dx, lessThan(center.center.dx));
      expect(center.center.dx, lessThan(end.center.dx));
    },
  );

  group('expandedSourceRectsForBox (overlay render seam)', () {
    test('threads the group obstacles into the pixel-space source rects', () {
      // Same geometry as the "stops the expansion at a neighboring
      // unchanged box" case above, but driven through the exact seam
      // TranslateImageOverlay's painter calls, converted into a 100x100
      // pixel canvas.
      const box = OcrBox(
        box: [0.1, 0.1, 0.2, 0.1],
        sourceBoxes: [
          [0.1, 0.1, 0.2, 0.1],
        ],
        lineHeight: 0.1,
        src: 'Label',
        tgt: 'Etiqueta',
      );
      final rects = expandedSourceRectsForBox(
        box,
        obstacles: const [
          [0.32, 0.1, 0.2, 0.1],
        ],
        dx: 0,
        dy: 0,
        drawnW: 100,
        drawnH: 100,
      );
      expect(rects, hasLength(1));
      // Unpadded this would reach x=32.5; the obstacle at x=32 must clip it.
      expect(rects.single.right, lessThanOrEqualTo(32));
    });

    test(
      'rejects invalid source geometry instead of constructing bad Rects',
      () {
        const box = OcrBox(
          box: [],
          sourceBoxes: [
            [0.1, 0.2],
            [0.2, 0.3, double.nan, 0.1],
          ],
          src: 'source',
          tgt: 'target',
        );
        expect(
          expandedSourceRectsForBox(
            box,
            obstacles: const [],
            dx: 0,
            dy: 0,
            drawnW: 100,
            drawnH: 100,
          ),
          isEmpty,
        );
      },
    );
  });

  testWidgets('painter skips boxes with invalid primary geometry', (
    tester,
  ) async {
    final source = img.Image(width: 80, height: 40);
    img.fill(source, color: img.ColorRgb8(245, 244, 240));
    await tester.pumpWidget(
      MaterialApp(
        home: TranslateImageOverlay(
          bytes: Uint8List.fromList(img.encodePng(source)),
          boxes: const [OcrBox(box: [], src: 'source', tgt: 'target')],
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump();
    expect(find.byType(RawImage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'renders through the real paint path with an obstacle pressed against '
    'a source line, exercising expandedLineMasks with obstacles',
    (tester) async {
      // The obstacle sits immediately to the right of the group's own source
      // line — close enough that an unclamped expansion would overlap it:
      // 1.6 px away, inside the mask's 4.5 px of side padding (it was 6.4
      // px away, past it). TranslateImageOverlay threads `obstacles` into
      // expandedLineMasks (the helper/render seam under test): the source
      // line's mask stops short of the obstacle, whose ink stays, while the
      // source line's own ink is masked and its translation drawn (TR-54
      // line 2).
      final source = img.Image(width: 320, height: 180);
      img.fill(source, color: img.ColorRgb8(245, 244, 240));
      // Red ink on the source line, blue on the obstacle.
      _paintInk(source, const Rect.fromLTRB(33, 38, 95, 52), red: true);
      _paintInk(source, const Rect.fromLTRB(98, 38, 160, 52), red: false);
      final bytes = Uint8List.fromList(img.encodePng(source));

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light(),
          home: Scaffold(
            body: SizedBox(
              width: 320,
              height: 180,
              child: TranslateImageOverlay(
                bytes: bytes,
                obstacles: const [
                  [0.305, 0.2, 0.2, 0.1],
                ],
                boxes: const [
                  OcrBox(
                    box: [0.1, 0.2, 0.2, 0.1],
                    sourceBoxes: [
                      [0.1, 0.2, 0.2, 0.1],
                    ],
                    lineHeight: 0.1,
                    src: 'Label',
                    tgt: 'Etiqueta',
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump();

      expect(find.byType(RawImage), findsOneWidget);
      expect(tester.takeException(), isNull);
      final drawn = await _drawnInk(tester);
      const obstacle = Rect.fromLTRB(97.6, 36, 161.6, 54);
      expect(drawn.count(const Rect.fromLTRB(32, 36, 96, 54), _red), 0);
      expect(
        drawn.count(obstacle, _blue),
        _inkIn(source, obstacle, _blue),
        reason: 'the obstacle keeps its ink',
      );
      expect(drawn.count(drawn.bounds, _dark), greaterThan(20));
      expect(drawn.count(obstacle, _dark), 0);
    },
  );

  testWidgets('renders structured line masks and a long translation', (
    tester,
  ) async {
    final source = img.Image(width: 320, height: 180);
    img.fill(source, color: img.ColorRgb8(245, 244, 240));
    // Red ink on the two source lines, blue on the other line beside them.
    const sourceLines = [
      Rect.fromLTRB(32, 36, 240, 54),
      Rect.fromLTRB(32, 61.2, 208, 79.2),
    ];
    for (final line in sourceLines) {
      _paintInk(source, line.deflate(2), red: true);
    }
    const other = Rect.fromLTRB(262.4, 36, 294.4, 54);
    _paintInk(source, other.deflate(2), red: false);
    final bytes = Uint8List.fromList(img.encodePng(source));

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        home: Scaffold(
          body: SizedBox(
            width: 320,
            height: 180,
            child: TranslateImageOverlay(
              bytes: bytes,
              obstacles: const [
                [0.1, 0.2, 0.65, 0.1],
                [0.1, 0.34, 0.55, 0.1],
                [0.82, 0.2, 0.1, 0.1],
              ],
              boxes: const [
                OcrBox(
                  box: [0.1, 0.2, 0.65, 0.24],
                  sourceBoxes: [
                    [0.1, 0.2, 0.65, 0.1],
                    [0.1, 0.34, 0.55, 0.1],
                  ],
                  lineHeight: 0.1,
                  src: 'A source paragraph split across two lines.',
                  tgt:
                      'A substantially longer translated paragraph that must wrap without ellipsis.',
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump();

    expect(find.byType(RawImage), findsOneWidget);
    expect(tester.takeException(), isNull);
    // Each source line's ink is masked; the other line keeps its own.
    final drawn = await _drawnInk(tester);
    for (final line in sourceLines) {
      expect(drawn.count(line, _red), 0, reason: '$line');
    }
    expect(drawn.count(other, _blue), _inkIn(source, other, _blue));
    // The long translation is drawn on several lines, clear of the other.
    final ink = drawn.inkBounds(_dark);
    expect(ink, isNotNull);
    expect(ink!.height, greaterThan(36), reason: 'more than one line');
    expect(drawn.count(other, _dark), 0);
  });

  testWidgets(
    'dense synthetic narrow and desktop composites preserve content and geometry',
    (tester) async {
      final scenarios = <(int, int)>[(360, 240), (960, 540)];
      for (final scenario in scenarios) {
        final width = scenario.$1;
        final height = scenario.$2;
        final source = img.Image(width: width, height: height);
        img.fill(source, color: img.ColorRgb8(248, 248, 246));
        img.fillRect(
          source,
          x1: width - 12,
          y1: height - 12,
          x2: width - 4,
          y2: height - 4,
          color: img.ColorRgb8(0, 80, 220),
        );

        const boxes = [
          OcrBox(
            box: [0.05, 0.05, 0.25, 0.08],
            regionRect: [0.04, 0.04, 0.42, 0.10],
            sourceBoxes: [
              [0.05, 0.05, 0.25, 0.08],
            ],
            lineHeight: 0.08,
            src: 'Settings',
            tgt: '设置',
            role: OcrTextRole.label,
          ),
          OcrBox(
            box: [0.55, 0.05, 0.35, 0.08],
            regionRect: [0.54, 0.04, 0.42, 0.10],
            sourceBoxes: [
              [0.55, 0.05, 0.35, 0.08],
            ],
            lineHeight: 0.08,
            src: 'Account',
            tgt: 'الحساب',
            rtl: true,
            role: OcrTextRole.label,
          ),
          OcrBox(
            box: [0.05, 0.30, 0.40, 0.22],
            regionRect: [0.04, 0.28, 0.43, 0.28],
            sourceBoxes: [
              [0.05, 0.30, 0.40, 0.08],
              [0.05, 0.44, 0.34, 0.08],
            ],
            lineHeight: 0.08,
            src: 'Dense interface copy remains complete.',
            tgt: '密集界面中的文本保持完整。',
          ),
          OcrBox(
            box: [0.55, 0.30, 0.35, 0.08],
            regionRect: [0.54, 0.28, 0.42, 0.12],
            sourceBoxes: [
              [0.55, 0.30, 0.35, 0.08],
            ],
            lineHeight: 0.08,
            src: r'$1,234.56',
            tgt: r'$1,234.56 USD',
            role: OcrTextRole.metadata,
          ),
        ];
        final sourceRects = <Rect>[
          for (final box in boxes)
            ...expandedSourceRectsForBox(
              box,
              obstacles: const [
                [0.05, 0.05, 0.25, 0.08],
                [0.55, 0.05, 0.35, 0.08],
                [0.05, 0.30, 0.40, 0.08],
                [0.05, 0.44, 0.34, 0.08],
                [0.55, 0.30, 0.35, 0.08],
              ],
              dx: 0,
              dy: 0,
              drawnW: width.toDouble(),
              drawnH: height.toDouble(),
            ),
        ];
        for (final rect in sourceRects) {
          img.fillRect(
            source,
            x1: rect.left.ceil(),
            y1: rect.top.ceil(),
            x2: rect.right.floor(),
            y2: rect.bottom.floor(),
            color: img.ColorRgb8(210, 20, 20),
          );
          expect(
            Rect.fromLTWH(
              0,
              0,
              width.toDouble(),
              height.toDouble(),
            ).contains(rect.topLeft),
            isTrue,
          );
          expect(rect.right, lessThanOrEqualTo(width));
          expect(rect.bottom, lessThanOrEqualTo(height));
        }
        expect(
          boxes.map((box) => box.src).join('|'),
          'Settings|Account|Dense interface copy remains complete.|\$1,234.56',
        );
        expect(boxes.map((box) => box.role), [
          OcrTextRole.label,
          OcrTextRole.label,
          OcrTextRole.paragraph,
          OcrTextRole.metadata,
        ]);
        expect(boxes.where((box) => box.rtl).map((box) => box.tgt), ['الحساب']);
        for (var i = 0; i < sourceRects.length; i++) {
          for (var j = i + 1; j < sourceRects.length; j++) {
            final overlap = sourceRects[i].intersect(sourceRects[j]);
            expect(overlap.width <= 0 || overlap.height <= 0, isTrue);
          }
        }

        await tester.pumpWidget(
          MaterialApp(
            home: Center(
              child: SizedBox(
                width: width.toDouble(),
                height: height.toDouble(),
                child: TranslateImageOverlay(
                  bytes: Uint8List.fromList(img.encodePng(source)),
                  boxes: boxes,
                ),
              ),
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 300)),
        );
        await tester.pump();
        final rendered = tester.widget<RawImage>(find.byType(RawImage)).image!;
        expect(rendered.width, width);
        expect(rendered.height, height);
        // Each unit's translation is drawn inside the region it came from,
        // and every source line's ink is masked (TR-54 line 2).
        final drawn = await _drawnInk(tester);
        for (final box in boxes) {
          final region = Rect.fromLTWH(
            box.regionRect[0] * width,
            box.regionRect[1] * height,
            box.regionRect[2] * width,
            box.regionRect[3] * height,
          );
          expect(
            drawn.count(region, _dark),
            greaterThan(10),
            reason: '${box.tgt} at ${width}x$height',
          );
        }
        for (final box in boxes) {
          for (final sourceRect in box.sourceBoxes) {
            final sourceLine = Rect.fromLTWH(
              sourceRect[0] * width,
              sourceRect[1] * height,
              sourceRect[2] * width,
              sourceRect[3] * height,
            );
            expect(
              sourceRects.any(
                (mask) =>
                    mask.contains(sourceLine.topLeft) &&
                    mask.contains(sourceLine.bottomRight),
              ),
              isTrue,
              reason: 'every source line must be covered by a render mask',
            );
            expect(
              drawn.count(sourceLine, _red),
              0,
              reason: '${box.src} at ${width}x$height: its ink is masked',
            );
          }
        }
        expect(tester.takeException(), isNull);
      }
    },
  );

  // A detector's box hugs a glyph's body: a 110 px bold headline's strokes ran
  // past its padded mask above and below, and showed around the translation.
  group('coverSourceInk', () {
    /// A white 100 × 100 picture with red ink in [ink] (left, top, right,
    /// bottom, exclusive).
    Uint8List picture(List<(int, int, int, int)> ink) {
      final bytes = Uint8List(100 * 100 * 4)..fillRange(0, 100 * 100 * 4, 255);
      for (final (l, t, r, b) in ink) {
        for (var y = t; y < b; y++) {
          for (var x = l; x < r; x++) {
            final i = (y * 100 + x) * 4;
            bytes[i + 1] = 30;
            bytes[i + 2] = 30;
          }
        }
      }
      return bytes;
    }

    Rect cover(
      Uint8List bytes,
      Rect source, {
      double maxGrow = 20,
      List<Rect> keepOut = const [],
    }) => coverSourceInk(
      source,
      const Color(0xFFFFFFFF),
      100,
      100,
      bytes.length,
      (i) => bytes[i],
      maxGrow: maxGrow,
      keepOut: keepOut,
    );

    test('grows to the strokes that run past the mask, and one pixel more', () {
      // Strokes from row 30 to 69; the mask covers rows 36 to 63.
      final bytes = picture([(40, 30, 44, 70), (50, 32, 54, 66)]);
      expect(
        cover(bytes, const Rect.fromLTRB(30, 36, 70, 64)),
        const Rect.fromLTRB(30, 29, 70, 71),
      );
    });

    test(
      'takes in the faint antialiased edge past the strokes, up to 3 px',
      () {
        // Strokes from row 30; faint edge pixels (40 levels off white) in rows
        // 26 to 29.
        final bytes = picture([(40, 30, 44, 60)]);
        for (var y = 26; y < 30; y++) {
          for (var x = 40; x < 44; x++) {
            final i = (y * 100 + x) * 4;
            bytes[i] = bytes[i + 1] = bytes[i + 2] = 232;
          }
        }
        expect(cover(bytes, const Rect.fromLTRB(30, 36, 70, 64)).top, 27);
      },
    );

    test('a mask covering its strokes still takes in a faint edge past it', () {
      final bytes = picture([(40, 38, 44, 60)]);
      for (var y = 33; y < 36; y++) {
        for (var x = 40; x < 44; x++) {
          final i = (y * 100 + x) * 4;
          bytes[i] = bytes[i + 1] = bytes[i + 2] = 232;
        }
      }
      expect(cover(bytes, const Rect.fromLTRB(30, 36, 70, 64)).top, 33);
    });

    testWidgets('the painted plate covers strokes past the line\'s box', (
      tester,
    ) async {
      // A red stroke from row 30 to 69 behind a line whose box holds rows 37
      // to 62; padding alone reaches rows 34 to 65.
      final source = img.Image(width: 200, height: 100);
      img.fill(source, color: img.ColorRgb8(255, 255, 255));
      img.fillRect(
        source,
        x1: 50,
        y1: 30,
        x2: 149,
        y2: 69,
        color: img.ColorRgb8(220, 30, 30),
      );
      const box = OcrBox(
        box: [0.25, 0.37, 0.5, 0.26],
        sourceBoxes: [
          [0.25, 0.37, 0.5, 0.26],
        ],
        lineHeight: 0.2,
        src: '红',
        tgt: 'Hi',
      );
      final key = GlobalKey<TranslateImageOverlayState>();
      await tester.pumpWidget(
        MaterialApp(
          home: TranslateImageOverlay(
            key: key,
            bytes: img.encodePng(source),
            boxes: const [box],
            obstacles: const [
              [0.25, 0.37, 0.5, 0.26],
            ],
          ),
        ),
      );
      Uint8List? png;
      for (var i = 0; i < 20 && png == null; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
        png = await tester.runAsync<Uint8List?>(
          () => key.currentState!.exportPng(),
        );
      }
      final out = img.decodePng(png!)!;
      for (final y in [31, 68]) {
        final p = out.getPixel(140, y);
        expect([p.r, p.g, p.b], [255, 255, 255], reason: 'row $y');
      }
      await tester.pumpWidget(const SizedBox());
    });

    test('a mask already covering its ink stays as it is', () {
      final bytes = picture([(40, 40, 44, 60)]);
      const source = Rect.fromLTRB(30, 36, 70, 64);
      expect(cover(bytes, source), source);
    });

    test('grows no further than [maxGrow]', () {
      final bytes = picture([(40, 10, 44, 90)]);
      expect(
        cover(bytes, const Rect.fromLTRB(30, 36, 70, 64), maxGrow: 5),
        const Rect.fromLTRB(30, 31, 70, 69),
      );
    });

    test('never grows into another line', () {
      final bytes = picture([(40, 20, 44, 70)]);
      expect(
        cover(
          bytes,
          const Rect.fromLTRB(30, 36, 70, 64),
          keepOut: [const Rect.fromLTRB(20, 10, 80, 33)],
        ),
        const Rect.fromLTRB(30, 33, 70, 71),
      );
    });

    test('grows sideways to strokes past its ends', () {
      final bytes = picture([(25, 40, 75, 44)]);
      expect(
        cover(bytes, const Rect.fromLTRB(30, 36, 70, 64)),
        const Rect.fromLTRB(24, 36, 76, 64),
      );
    });
  });

  group('sampleFlatBackground', () {
    test('returns color for low variance flat background', () {
      final color = sampleFlatBackground(
        100,
        100,
        40000,
        (i) => 200, // all pixels are rgb(200,200,200)
        [const Rect.fromLTWH(20, 20, 10, 10)],
      );
      expect(color, const Color.fromARGB(255, 200, 200, 200));
    });

    test('returns null for high variance noisy background', () {
      int idx = 0;
      final color = sampleFlatBackground(
        100,
        100,
        40000,
        (i) {
          idx++;
          return (idx % 2 == 0) ? 0 : 255;
        },
        [const Rect.fromLTWH(20, 20, 10, 10)],
        varianceThreshold: 900.0,
      );
      expect(color, isNull);
    });
  });
}

bool _red(int r, int g, int b) => r > 150 && g < 100 && b < 100;
bool _blue(int r, int g, int b) => b > 150 && r < 100 && g < 100;
bool _dark(int r, int g, int b) => r < 80 && g < 80 && b < 80;

/// Strokes of red ink, or blue, across [area] of [image]: 2 px wide, 6 px
/// apart, as letters leave the background between them.
void _paintInk(img.Image image, Rect area, {required bool red}) {
  final colour = red ? img.ColorRgb8(210, 20, 20) : img.ColorRgb8(20, 20, 210);
  for (var x = area.left.ceil(); x + 2 <= area.right.floor(); x += 6) {
    img.fillRect(
      image,
      x1: x,
      y1: area.top.ceil(),
      x2: x + 1,
      y2: area.bottom.floor() - 1,
      color: colour,
    );
  }
}

/// The pixels of [image] in [area] whose colour [kind] picks.
int _inkIn(
  img.Image image,
  Rect area,
  bool Function(int r, int g, int b) kind,
) {
  var n = 0;
  for (var y = area.top.floor(); y < area.bottom.ceil(); y++) {
    for (var x = area.left.floor(); x < area.right.ceil(); x++) {
      final p = image.getPixel(x, y);
      if (kind(p.r.toInt(), p.g.toInt(), p.b.toInt())) n++;
    }
  }
  return n;
}

/// The picture the overlay drew, as its RawImage holds it.
Future<_Drawn> _drawnInk(WidgetTester tester) async {
  final image = tester.widget<RawImage>(find.byType(RawImage)).image!;
  final data = await tester.runAsync(
    () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
  );
  return _Drawn(image.width, image.height, data!);
}

class _Drawn {
  _Drawn(this.width, this.height, this.data);
  final int width;
  final int height;
  final ByteData data;

  Rect get bounds => Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble());

  bool _is(int x, int y, bool Function(int r, int g, int b) kind) {
    final o = (y * width + x) * 4;
    return kind(data.getUint8(o), data.getUint8(o + 1), data.getUint8(o + 2));
  }

  /// The pixels in [area] whose colour [kind] picks.
  int count(Rect area, bool Function(int r, int g, int b) kind) {
    var n = 0;
    final top = area.top.floor().clamp(0, height);
    final bottom = area.bottom.ceil().clamp(0, height);
    final left = area.left.floor().clamp(0, width);
    final right = area.right.ceil().clamp(0, width);
    for (var y = top; y < bottom; y++) {
      for (var x = left; x < right; x++) {
        if (_is(x, y, kind)) n++;
      }
    }
    return n;
  }

  /// The smallest rectangle holding every pixel [kind] picks, if any.
  Rect? inkBounds(bool Function(int r, int g, int b) kind) {
    int? left, top, right, bottom;
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        if (!_is(x, y, kind)) continue;
        left = left == null || x < left ? x : left;
        right = right == null || x > right ? x : right;
        top ??= y;
        bottom = y;
      }
    }
    return left == null
        ? null
        : Rect.fromLTRB(
            left.toDouble(),
            top!.toDouble(),
            right! + 1.0,
            bottom! + 1.0,
          );
  }
}
