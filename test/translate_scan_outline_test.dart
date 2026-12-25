import 'package:buddy/features/translate/translate_scan_layer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Owner, 2026-11-24: the OCR tool draws Translate's scan over its
/// pictures and keeps the outlines of the lines found: a tilted line's
/// along its slant, and those of a card read earlier at once.
void main() {
  // A line turned about its middle: corners as it reads (top-left,
  // top-right, bottom-right, bottom-left), normalized.
  const quad = [0.1, 0.2, 0.9, 0.5, 0.85, 0.65, 0.05, 0.35];
  const bounds = [0.05, 0.2, 0.85, 0.45];

  Future<RenderObject> pump(
    WidgetTester tester, {
    List<List<double>?> quads = const [],
    bool reveal = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            width: 200,
            height: 100,
            child: TranslateScanLayer(
              found: const [bounds],
              foundQuads: quads,
              boxes: const [],
              revealFound: reveal,
            ),
          ),
        ),
      ),
    );
    return tester.renderObject(
      find.descendant(
        of: find.byType(TranslateScanLayer),
        matching: find.byType(CustomPaint),
      ),
    );
  }

  testWidgets('a tilted line is outlined along its corners', (tester) async {
    final layer = await pump(tester, quads: const [quad]);
    expect(
      layer,
      paints..path(
        // Its middle, and not the corner of its bounds the slant leaves out.
        includes: const [Offset(100, 42.5)],
        excludes: const [Offset(165, 25)],
      ),
    );
  });

  testWidgets('a level line keeps its rounded box', (tester) async {
    final layer = await pump(tester);
    expect(layer, paints..rrect());
  });

  testWidgets('lines found before the layer was built are outlined at once '
      'when asked; else they come in', (tester) async {
    var layer = await pump(tester);
    expect(layer, paints..rrect());

    await tester.pumpWidget(const SizedBox());
    layer = await pump(tester, reveal: true);
    expect(layer, isNot(paints..rrect()));
    await tester.pump(const Duration(seconds: 1));
    expect(layer, paints..rrect());
  });
}
