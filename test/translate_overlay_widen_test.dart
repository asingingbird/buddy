import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

/// A short heading sitting above a wide paragraph.
///
/// Its source box is only as wide as the few words it contains, so a longer
/// translation wraps onto a second row — even though the paragraph directly
/// below proves the column is far wider and the space beside the heading is
/// empty. Widening to the neighbour's edge is both available and obviously
/// right; wrapping into two cramped rows is not.
void main() {
  /// Rows of the rendered image that contain dark (text) pixels, so a test can
  /// count how many lines the overlay actually drew.
  Future<List<int>> inkRows(WidgetTester tester) async {
    final rendered = tester.widget<RawImage>(find.byType(RawImage)).image!;
    final data = await tester.runAsync(
      () => rendered.toByteData(format: ui.ImageByteFormat.rawRgba),
    );
    final rows = <int>[];
    for (var y = 0; y < rendered.height; y++) {
      for (var x = 0; x < rendered.width; x++) {
        final o = (y * rendered.width + x) * 4;
        if (data!.getUint8(o) < 80 &&
            data.getUint8(o + 1) < 80 &&
            data.getUint8(o + 2) < 80) {
          rows.add(y);
          break;
        }
      }
    }
    return rows;
  }

  /// Groups ink rows into bands separated by blank rows — one band per rendered
  /// text line.
  int lineCount(List<int> rows) {
    if (rows.isEmpty) return 0;
    var bands = 1;
    for (var i = 1; i < rows.length; i++) {
      if (rows[i] - rows[i - 1] > 1) bands++;
    }
    return bands;
  }

  testWidgets('a short heading widens to its paragraph instead of wrapping', (
    tester,
  ) async {
    // A narrow heading box (30% wide) directly above a wide paragraph (80%).
    // Sized so it CANNOT fit the 30%-wide source box but COMFORTABLY fits the
    // 80% the paragraph below establishes — isolating the widen decision from
    // "the text is simply too long for one line at any width".
    const heading = OcrBox(
      box: [0.10, 0.10, 0.30, 0.14],
      sourceBoxes: [
        [0.10, 0.10, 0.30, 0.14],
      ],
      lineHeight: 0.14,
      src: 'Getting started',
      tgt: 'Longer heading',
    );
    const paragraph = OcrBox(
      box: [0.10, 0.34, 0.80, 0.40],
      sourceBoxes: [
        [0.10, 0.34, 0.80, 0.40],
      ],
      lineHeight: 0.40,
      src: 'body',
      tgt: 'Body copy that establishes how wide this column really is.',
    );

    final source = img.Image(width: 400, height: 200);
    img.fill(source, color: img.ColorRgb8(255, 255, 255));
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 400,
          height: 200,
          child: TranslateImageOverlay(
            bytes: Uint8List.fromList(img.encodePng(source)),
            boxes: const [heading, paragraph],
            obstacles: const [
              [0.10, 0.10, 0.30, 0.14],
              [0.10, 0.34, 0.80, 0.40],
            ],
          ),
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 250)),
    );
    await tester.pump();

    final withNeighbour = await inkRows(tester);
    expect(withNeighbour, isNotEmpty, reason: 'the overlay drew nothing');

    // The heading's own band: its source box is y 0.10–0.24 (20–48px), and a
    // one-line result stays inside it. The paragraph's plate grows upward past
    // that, so the cut is the heading source box's bottom edge — anything below
    // belongs to the paragraph, not to a wrap.
    final headingRows = withNeighbour.where((y) => y <= 48).toList();
    expect(headingRows, isNotEmpty, reason: 'the heading drew nothing');
    expect(
      lineCount(headingRows),
      1,
      reason:
          'the paragraph below shows the column is 80% wide, so the '
          'heading should widen to it instead of wrapping in its own '
          '30%-wide box',
    );

    expect(tester.takeException(), isNull);
  });

  testWidgets('an isolated label does not sprawl across empty background', (
    tester,
  ) async {
    // The other half of the rule. Widening is justified by a NEIGHBOUR that
    // shows how wide the column is; empty space on its own is not a reason to
    // occupy it. A lone label mid-image must stay near where the reader saw it
    // rather than stretch edge to edge just because nothing is in the way.
    const label = OcrBox(
      box: [0.40, 0.44, 0.20, 0.12],
      sourceBoxes: [
        [0.40, 0.44, 0.20, 0.12],
      ],
      lineHeight: 0.12,
      src: 'OK',
      tgt: 'A translation that is quite a lot longer than the label',
    );

    final source = img.Image(width: 400, height: 200);
    img.fill(source, color: img.ColorRgb8(255, 255, 255));
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 400,
          height: 200,
          child: TranslateImageOverlay(
            bytes: Uint8List.fromList(img.encodePng(source)),
            boxes: const [label],
            obstacles: const [
              [0.40, 0.44, 0.20, 0.12],
            ],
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
        final o = (y * rendered.width + x) * 4;
        if (data!.getUint8(o) < 80 &&
            data.getUint8(o + 1) < 80 &&
            data.getUint8(o + 2) < 80) {
          left = x < left ? x : left;
          right = x > right ? x : right;
        }
      }
    }
    expect(right, greaterThan(left), reason: 'the label drew nothing');

    // This translation cannot fit one line at any width the box could reach,
    // so the widen rule must DECLINE and leave it to the ordinary growth
    // strategy — the rule exists to avoid a needless wrap, not to chase an
    // impossible one. Asserting the ink still starts at or after the source
    // box's left edge pins that it was not dragged leftwards by the rule.
    expect(
      left,
      greaterThanOrEqualTo(160 - 4),
      reason: 'the plate should not have been widened leftwards at all',
    );

    expect(tester.takeException(), isNull);
  });
}
