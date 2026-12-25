import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/features/translate/translate_scan_layer.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

/// IMG-13 A (owner, 2026-11-22): while a picture is translated, a light
/// sweeps down it as OCR reads; then each line found is outlined, top to
/// bottom, until its translation arrives with a light edge passing across
/// it; each batch's translations fade in.
void main() {
  const blue = Color(0xFF0000FF);
  final theme = ThemeData(colorScheme: const ColorScheme.light(primary: blue));
  final boundary = GlobalKey();

  Future<void> pumpScan(
    WidgetTester tester, {
    List<List<double>> found = const [],
    List<OcrBox> boxes = const [],
  }) => tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: Align(
        alignment: Alignment.topLeft,
        child: RepaintBoundary(
          key: boundary,
          child: SizedBox(
            width: 200,
            height: 100,
            child: ColoredBox(
              color: Colors.white,
              child: TranslateScanLayer(found: found, boxes: boxes),
            ),
          ),
        ),
      ),
    ),
  );

  /// How strongly each pixel of the 200 × 100 layer is tinted by the light:
  /// its blue over its red.
  Future<List<List<int>>> tint(WidgetTester tester) async {
    final rgba = await tester.runAsync(() async {
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await render.toImage();
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      return data!;
    });
    return [
      for (var y = 0; y < 100; y++)
        [
          for (var x = 0; x < 200; x++)
            rgba!.getUint8((y * 200 + x) * 4 + 2) -
                rgba.getUint8((y * 200 + x) * 4),
        ],
    ];
  }

  /// Whether each pixel is tinted at all.
  Future<List<List<bool>>> tinted(WidgetTester tester) async => [
    for (final row in await tint(tester)) [for (final v in row) v > 40],
  ];

  /// The row the light's line is on: the most strongly tinted.
  Future<int> lightRow(WidgetTester tester) async {
    final t = await tint(tester);
    var best = -1, most = 0;
    for (var y = 0; y < t.length; y++) {
      final sum = t[y].fold(0, (a, b) => a + b);
      if (sum > most) {
        most = sum;
        best = y;
      }
    }
    return best;
  }

  testWidgets('while OCR reads, a light sweeps down the picture, again and '
      'again', (tester) async {
    await pumpScan(tester);
    await tester.pump(scanSweepPeriod * 0.25);
    final early = await lightRow(tester);
    await tester.pump(scanSweepPeriod * 0.5);
    final later = await lightRow(tester);
    expect(early, inInclusiveRange(10, 30));
    expect(later, inInclusiveRange(70, 92));
    // A pass later it is back where it was.
    await tester.pump(scanSweepPeriod * 0.5);
    expect(await lightRow(tester), closeTo(early, 3));
    await tester.pumpWidget(const SizedBox());
  });

  /// Whether the outline around [r] (normalized, on the 200 × 100 layer)
  /// shows: its left side, beside the line's middle.
  bool outlined(List<List<bool>> t, List<double> r) {
    final x = (r[0] * 200).round() - 3, y = ((r[1] + r[3] / 2) * 100).round();
    return t[y][x] || t[y][x - 1] || t[y][x + 1];
  }

  testWidgets('once OCR is done each line found is outlined, top to bottom, '
      'until its translation arrives; the light stops', (tester) async {
    const top = [0.3, 0.1, 0.4, 0.1];
    const bottom = [0.3, 0.8, 0.4, 0.1];
    const middle = [0.3, 0.45, 0.4, 0.1];
    await pumpScan(tester);
    await tester.pump(const Duration(milliseconds: 100));
    await pumpScan(tester, found: const [top, middle, bottom]);
    // A fifth of the stagger: the top line outlined, the bottom not yet.
    await tester.pump(scanOutlineStagger * 0.3);
    var t = await tinted(tester);
    expect(outlined(t, top), isTrue);
    expect(outlined(t, bottom), isFalse);
    await tester.pump(scanOutlineStagger + scanOutlineFade);
    t = await tinted(tester);
    expect(outlined(t, top), isTrue);
    expect(outlined(t, bottom), isTrue);
    // No light: nothing tinted away from the outlines.
    expect(t[70].where((v) => v), isEmpty);

    // The middle line's translation arrives: its outline goes; the others
    // stay as they were, not drawn in again.
    await pumpScan(
      tester,
      found: const [top, middle, bottom],
      boxes: const [
        OcrBox(box: middle, sourceBoxes: [middle], src: 's', tgt: 't'),
      ],
    );
    await tester.pump(const Duration(milliseconds: 16));
    t = await tinted(tester);
    expect(outlined(t, top), isTrue);
    expect(outlined(t, bottom), isTrue);
    await tester.pump(scanRevealEdge * 2);
    t = await tinted(tester);
    expect(outlined(t, middle), isFalse);
    expect(outlined(t, top), isTrue);
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a translation arrives with a light edge passing across it', (
    tester,
  ) async {
    const line = [0.1, 0.4, 0.8, 0.2];
    await pumpScan(tester, found: const [line]);
    await tester.pump(scanOutlineStagger + scanOutlineFade);
    await pumpScan(
      tester,
      found: const [line],
      boxes: const [
        OcrBox(box: line, sourceBoxes: [line], src: 's', tgt: 't'),
      ],
    );
    // The edge runs left to right across the line's area.
    int edgeAt(List<List<bool>> t, {int y = 50}) {
      final row = t[y];
      for (var x = 199; x >= 0; x--) {
        if (row[x]) return x;
      }
      return -1;
    }

    await tester.pump(scanRevealEdge * 0.1);
    final early = edgeAt(await tinted(tester));
    await tester.pump(scanRevealEdge * 0.4);
    final later = edgeAt(await tinted(tester));
    expect(early, greaterThan(10));
    expect(later, greaterThan(early + 30));
    await tester.pump(scanRevealEdge);
    expect(edgeAt(await tinted(tester)), -1);
    // The next batch's translation gets its own edge; the last one's does
    // not pass again.
    const next = [0.1, 0.05, 0.8, 0.1];
    await pumpScan(
      tester,
      found: const [line, next],
      boxes: const [
        OcrBox(box: line, sourceBoxes: [line], src: 's', tgt: 't'),
        OcrBox(box: next, sourceBoxes: [next], src: 's', tgt: 'u'),
      ],
    );
    await tester.pump(scanRevealEdge * 0.3);
    final t = await tinted(tester);
    expect(edgeAt(t), -1);
    expect(edgeAt(t, y: 10), greaterThan(10));
    await tester.pumpWidget(const SizedBox());
  });

  // Review 2026-11-23: it repainted every frame for the whole run, minutes
  // of waiting on a model included.
  testWidgets('once nothing moves it stops ticking; a translation arriving '
      'starts it again for its edge', (tester) async {
    const line = [0.1, 0.4, 0.8, 0.2];
    await pumpScan(tester, found: const [line]);
    expect(tester.binding.hasScheduledFrame, isTrue);
    await tester.pump(scanOutlineStagger + scanOutlineFade);
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.binding.hasScheduledFrame, isFalse, reason: 'idle');
    expect(outlined(await tinted(tester), line), isTrue);

    await pumpScan(
      tester,
      found: const [line],
      boxes: const [
        OcrBox(box: line, sourceBoxes: [line], src: 's', tgt: 't'),
      ],
    );
    expect(tester.binding.hasScheduledFrame, isTrue, reason: 'the edge');
    await tester.pump(scanRevealEdge * 0.4);
    final row = (await tinted(tester))[50];
    expect(row.lastIndexWhere((v) => v), greaterThan(40));
    await tester.pump(scanRevealEdge);
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.binding.hasScheduledFrame, isFalse, reason: 'idle again');
    await tester.pumpWidget(const SizedBox());
  });

  group('the overlay while translations arrive', () {
    /// A 200 × 100 picture: a black line at x 20–180, y 40–60 on white.
    Uint8List picture() {
      final p = img.Image(width: 200, height: 100);
      img.fill(p, color: img.ColorRgb8(255, 255, 255));
      img.fillRect(
        p,
        x1: 20,
        y1: 40,
        x2: 180,
        y2: 60,
        color: img.ColorRgb8(0, 0, 0),
      );
      return img.encodePng(p);
    }

    final bytes = picture();
    const line = [0.1, 0.4, 0.8, 0.2];
    OcrBox box(String tgt) => OcrBox(
      box: line,
      sourceBoxes: const [line],
      lineHeight: 0.2,
      src: 'source',
      tgt: tgt,
      ink: 0xFF000000,
    );

    Future<void> pump(
      WidgetTester tester,
      List<OcrBox> boxes, {
      bool fade = false,
    }) => tester.pumpWidget(
      MaterialApp(
        home: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 200,
            height: 100,
            child: TranslateImageOverlay(
              key: const ValueKey('overlay'),
              bytes: bytes,
              boxes: boxes,
              obstacles: const [line],
              fadeChanges: fade,
            ),
          ),
        ),
      ),
    );

    /// How dark the source line's middle shows: 0 white, 255 black.
    Future<int> darkness(WidgetTester tester) async {
      final images = tester
          .widgetList<RawImage>(find.byType(RawImage))
          .map((r) => r.image!.clone())
          .toList();
      final top = images.last;
      final rgba = await tester.runAsync(
        () => top.toByteData(format: ui.ImageByteFormat.rawRgba),
      );
      for (final i in images) {
        i.dispose();
      }
      final x = top.width ~/ 2, y = top.height ~/ 2;
      return 255 - rgba!.getUint8((y * top.width + x) * 4);
    }

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
        await tester.pump();
      }
    }

    testWidgets('a new set of translations keeps the last drawing shown '
        'until it is drawn, never the bare photo; none shows the photo '
        'at once', (tester) async {
      await pump(tester, [box('A')]);
      await settle(tester);
      // The plate covers the black line.
      expect(await darkness(tester), lessThan(128));
      await pump(tester, [box('B')]);
      expect(await darkness(tester), lessThan(128));
      await settle(tester);
      await pump(tester, const []);
      expect(await darkness(tester), greaterThan(128));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('showing the original and then the same translation again '
        'puts the drawing back at once, with no new drawing', (tester) async {
      final shown = [box('A')];
      await pump(tester, shown);
      await settle(tester);
      expect(await darkness(tester), lessThan(128));
      await pump(tester, const []);
      expect(await darkness(tester), greaterThan(128));
      // The same boxes again: drawn in this frame, not after a redraw.
      await pump(tester, shown);
      expect(await darkness(tester), lessThan(128));
      // Different boxes are drawn anew, the last drawing shown meanwhile.
      await pump(tester, const []);
      await pump(tester, [box('B')]);
      expect(await darkness(tester), greaterThan(128));
      await settle(tester);
      expect(await darkness(tester), lessThan(128));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('with fades, a new drawing fades in over the last one', (
      tester,
    ) async {
      await pump(tester, [box('A')], fade: true);
      await settle(tester);
      expect(find.byType(RawImage), findsOneWidget);
      await pump(tester, [box('B')], fade: true);
      // Drawn, it fades in over the last.
      for (
        var i = 0;
        i < 40 && find.byType(RawImage).evaluate().length < 2;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(find.byType(RawImage), findsNWidgets(2));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(RawImage), findsOneWidget);
      // Without fades it replaces it at once.
      await pump(tester, [box('C')]);
      await settle(tester);
      expect(find.byType(RawImage), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
