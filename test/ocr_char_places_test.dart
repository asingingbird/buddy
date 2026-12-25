import 'package:buddy/features/ocr/ocr_line_overlay.dart' show ocrUsableEdges;
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_geometry.dart';
import 'package:buddy/services/ocr/ocr_ink.dart' show ocrInkColumns;
import 'package:buddy/services/ocr/ocr_postprocess.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;

/// Owner, 2026-11-24: a selection on the OCR tool's picture begins where its
/// letter is. The recognizer says at which step of the line it read each
/// character; that is carried through the crop to the line, and kept.
void main() {
  group('the decoder places each character', () {
    const dict = ['<blank>', 'a', 'b', ' ', '😀'];

    /// A probability grid: one class sure at each step.
    List<double> grid(List<int> classes) => [
      for (final k in classes)
        for (var i = 0; i < dict.length; i++) i == k ? 0.97 : 0.03 / 4,
    ];

    test('runs, blanks and the padding after the text', () {
      // a a _ _ b _ _ " " _ a, then blanks to the input's end: the strip's
      // padding and the space the recognizer reads after a line.
      const steps = [
        0,
        0,
        1,
        1,
        0,
        0,
        2,
        0,
        0,
        3,
        0,
        1,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
      ];
      final placed = ctcDecodePlaced(
        grid(steps),
        steps.length,
        dict.length,
        dict,
      );
      expect(placed.text, 'ab a');
      // Middles 3, 6.5, 9.5 and 11.5 steps; parted halfway between them,
      // the first begun and the last ended half the next gap out; b, before
      // the space, ends half its gap to a out from its middle.
      expect(placed.edges, hasLength(5));
      for (final (i, e) in [1.25, 4.75, 8.25, 10.5, 12.5].indexed) {
        expect(placed.edges[i], closeTo(e / 20, 1e-9), reason: '$i');
      }
      // The same text and confidence as the scored decoder.
      final scored = ctcDecodeScored(grid(steps), 20, dict.length, dict);
      expect(placed.text, scored.text);
      expect(placed.confidence, scored.confidence);
    });

    test('a repeat after a blank is two characters; one character takes its '
        'run; nothing, no span', () {
      final two = ctcDecodePlaced(grid([0, 1, 0, 1, 0]), 5, dict.length, dict);
      expect(two.text, 'aa');
      expect(two.edges, [
        closeTo(0.5 / 5, 1e-9),
        closeTo(2.5 / 5, 1e-9),
        closeTo(4.5 / 5, 1e-9),
      ]);
      final one = ctcDecodePlaced(grid([0, 2, 2, 0]), 4, dict.length, dict);
      expect(one.text, 'b');
      expect(one.edges, [0.25, 0.75]);
      final none = ctcDecodePlaced(grid([0, 0]), 2, dict.length, dict);
      expect(none.text, '');
      expect(none.edges, [0]);
    });

    test('a space read anywhere in its gap: the letters beside it keep '
        'their own widths; a gap read narrower than them meets halfway', () {
      // a b, then the space read late in the gap, just before c d.
      final late = ctcDecodePlaced(
        grid([0, 0, 1, 0, 2, 0, 0, 0, 0, 3, 1, 0, 2, 0]),
        14,
        dict.length,
        dict,
      );
      expect(late.text, 'ab ab');
      // Middles 2.5, 4.5, 9.5, 10.5 and 12.5: b ends a step after its
      // middle, the second a begins a step before its own, not halfway to
      // the space's.
      expect(late.edges[2], closeTo(5.5 / 14, 1e-9));
      expect(late.edges[3], closeTo(9.5 / 14, 1e-9));
      final narrow = ctcDecodePlaced(
        grid([0, 0, 1, 0, 2, 3, 1, 0, 0, 0, 2, 0]),
        12,
        dict.length,
        dict,
      );
      expect(narrow.text, 'ab ab');
      // b would end at 5.5 and the second a begin at 4.5: they meet at 5.
      expect(narrow.edges[2], closeTo(5 / 12, 1e-9));
      expect(narrow.edges[3], closeTo(5 / 12, 1e-9));
      for (var i = 1; i < narrow.edges.length; i++) {
        expect(narrow.edges[i], greaterThanOrEqualTo(narrow.edges[i - 1]));
      }
    });

    test('a character of two code units shares its place between them', () {
      final placed = ctcDecodePlaced(
        grid([0, 1, 0, 4, 0, 2, 0]),
        7,
        dict.length,
        dict,
      );
      expect(placed.text, 'a😀b');
      expect(placed.edges, hasLength(placed.text.length + 1));
      // 😀 runs from 2.5 to 4.5 steps: its halves part at 3.5.
      expect(placed.edges[1], closeTo(2.5 / 7, 1e-9));
      expect(placed.edges[2], closeTo(3.5 / 7, 1e-9));
      expect(placed.edges[3], closeTo(4.5 / 7, 1e-9));
    });
  });

  group('through the crop to the line', () {
    test('a level line: the crop padded beside it, resized whole', () {
      // The crop spans x 90 to 290 (10 px of padding each side of the line
      // drawn from 100 to 280): a place along the crop lands on the line.
      final along = ocrEdgesAlong(
        [0.05, 0.5, 0.95, 1.0],
        turned: false,
        strip: const [90, 40, 290, 40],
        axis: const [100, 40, 280, 40],
      )!;
      expect(along[0], closeTo(0, 1e-9));
      expect(along[1], closeTo(90 / 180, 1e-9));
      expect(along[2], closeTo(1, 1e-9));
      // Clamped to the line: the padding is not in it.
      expect(along[3], 1);
    });

    test('a strip read turned runs the other way; a tilted line along its '
        'axis', () {
      final turned = ocrEdgesAlong(
        [0.05, 0.5],
        turned: true,
        strip: const [90, 40, 290, 40],
        // As it reads: right to left.
        axis: const [280, 40, 100, 40],
      )!;
      expect(turned[0], closeTo(0, 1e-9));
      expect(turned[1], closeTo(90 / 180, 1e-9));
      // Along a line turned 30°: the strip's top edge runs parallel to the
      // axis, above it and 10 px longer at each end.
      const c = 0.8660254037844387, s = 0.5;
      final axis = [100.0, 100.0, 100 + 200 * c, 100 + 200 * s];
      final strip = [
        100 - 10 * c + 5 * s, 100 - 10 * s - 5 * c, //
        100 + 210 * c + 5 * s, 100 + 210 * s - 5 * c,
      ];
      final tilted = ocrEdgesAlong(
        [10 / 220, 0.5, 210 / 220],
        turned: false,
        strip: strip,
        axis: axis,
      )!;
      expect(tilted[0], closeTo(0, 1e-9));
      expect(tilted[1], closeTo(0.5, 1e-9));
      expect(tilted[2], closeTo(1, 1e-9));
    });

    test('places that would run backward along the line are dropped', () {
      // A level line read upside down is drawn left to right.
      expect(
        ocrEdgesAlong(
          [0.1, 0.5, 0.9],
          turned: true,
          strip: const [90, 40, 290, 40],
          axis: const [100, 40, 280, 40],
        ),
        isNull,
      );
    });

    test("a word's ends move onto its ink: the recognizer reads a space "
        'anywhere in its gap', () {
      // "ab cd" on a strip 100 columns wide: a and b inked from 10 to 29,
      // the gap to 49, c and d from 50 to 69.
      final inked = [
        for (var c = 0; c < 100; c++)
          (c >= 10 && c < 30) || (c >= 50 && c < 70),
      ];
      final read = [12.0, 20, 33, 47, 60, 72].map((c) => c / 100).toList();
      final snapped = ocrEdgesOnInk('ab cd', read, inked, reach: 6);
      expect(snapped, [0.1, 0.2, 0.3, 0.5, 0.6, 0.7]);
      // No ink's edge near: the edge stays.
      final far = ocrEdgesOnInk('ab cd', read, inked, reach: 1);
      expect(far, read);
      // Places that don't fit the text are left as they are.
      expect(ocrEdgesOnInk('ab', read, inked, reach: 6), read);
    });

    test("a strip's ink: its middle rows, against its border", () {
      final strip = image.Image(width: 20, height: 10);
      image.fill(strip, color: image.ColorRgb8(250, 248, 240));
      image.fillRect(
        strip,
        x1: 5,
        y1: 4,
        x2: 7,
        y2: 6,
        color: image.ColorRgb8(30, 30, 30),
      );
      // The next line's ink, in the padding at the top.
      strip.setPixel(15, 0, image.ColorRgb8(30, 30, 30));
      // Faint, under 60 levels from the background.
      strip.setPixel(12, 5, image.ColorRgb8(220, 220, 220));
      final inked = ocrInkColumns(strip);
      expect(
        [
          for (var c = 0; c < 20; c++)
            if (inked[c]) c,
        ],
        [5, 6, 7],
      );
    });

    test('the text trimmed keeps the places of what it keeps', () {
      expect(ocrEdgesTrimmed(' ab ', [0, .1, .2, .3, .4]), [.1, .2, .3]);
      expect(ocrEdgesTrimmed('ab', [0, .1]), isNull);
      expect(ocrEdgesTrimmed('ab', null), isNull);
    });
  });

  group('the OCR tool keeps the places', () {
    OcrTextLine line(String text, List<double>? edges) => OcrTextLine(
      id: 'l0',
      text: text,
      rect: const [0.1, 0.1, 0.6, 0.05],
      readingOrder: 0,
      estimatedLineHeight: 0.05,
      regionId: 'r0',
      charEdges: edges,
    );

    OcrDocument document(OcrTextLine line) => OcrDocument(
      width: 1000,
      height: 1000,
      lines: [line],
      regions: const [
        OcrLayoutRegion(
          id: 'r0',
          kind: OcrRegionKind.text,
          rect: [0.1, 0.1, 0.6, 0.05],
          lineIds: ['l0'],
          readingOrder: 0,
        ),
      ],
    );

    test("each line's box carries its places", () {
      final boxes = ocrToolBoxes(
        document(line('Left one', [0, .14, .28, .42, .56, .7, .8, .9, 1])),
      );
      expect(boxes.single.single.edges, [0, .14, .28, .42, .56, .7, .8, .9, 1]);
      // A vision model's lines have none.
      expect(
        ocrToolBoxes(document(line('Left one', null))).single.single.edges,
        isNull,
      );
    });

    test('the history keeps them, in thousandths; an older history, and '
        'places that run backward, keep none', () {
      const box = OcrLineBox(
        [0.1, 0.2, 0.3, 0.04],
        quad: [0.1, 0.2, 0.4, 0.21, 0.4, 0.25, 0.1, 0.24],
        edges: [0.0123, 0.2, 0.5, 0.9876],
      );
      final kept = OcrLineBox.fromJson(box.toJson())!;
      expect(kept.rect, box.rect);
      expect(kept.quad, box.quad);
      expect(kept.edges, [0.012, 0.2, 0.5, 0.988]);
      // Level, with places.
      final level = OcrLineBox.fromJson(
        const OcrLineBox([0.1, 0.2, 0.3, 0.04], edges: [0, 0.5, 1]).toJson(),
      )!;
      expect(level.quad, isNull);
      expect(level.edges, [0, 0.5, 1]);
      // Kept before the places were.
      final older = OcrLineBox.fromJson([0.1, 0.2, 0.3, 0.04])!;
      expect(older.edges, isNull);
      expect(
        OcrLineBox.fromJson({
          'r': [0.1, 0.2, 0.3, 0.04],
          'e': [500, -100, 300],
        })!.edges,
        isNull,
      );
      // Through a whole card.
      const entry = OcrEntry(
        id: 'a',
        attachmentId: 'att',
        blocks: [
          ['ab'],
        ],
        boxes: [
          [
            OcrLineBox([0.1, 0.2, 0.3, 0.04], edges: [0.1, 0.5, 0.9]),
          ],
        ],
        phase: OcrPhase.done,
      );
      expect(OcrEntry.fromJson(entry.toJson())!.boxes.single.single.edges, [
        0.1,
        0.5,
        0.9,
      ]);
    });

    test('places that do not fit the text are not used', () {
      expect(ocrUsableEdges('ab', [0, 0.5, 1]), [0, 0.5, 1]);
      expect(ocrUsableEdges('ab', [0, 1]), isNull, reason: 'too few');
      expect(ocrUsableEdges('ab', [0, 0.6, 0.5]), isNull, reason: 'backward');
      expect(ocrUsableEdges('ab', [0, 0.5, 1.2]), isNull, reason: 'outside');
      expect(ocrUsableEdges('ab', [0.5, 0.5, 0.5]), isNull, reason: 'no span');
      expect(ocrUsableEdges('ab', null), isNull);
    });
  });
}
