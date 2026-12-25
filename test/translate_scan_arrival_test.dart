import 'dart:math' as math;
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/attachments/image_dimensions.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_image_card.dart';
import 'package:buddy/features/translate/translate_scan_layer.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Store extends AttachmentStore {
  _Store(super.db);
  final bytes = Uint8List.fromList(
    img.encodePng(img.Image(width: 80, height: 40)),
  );
  @override
  Future<Uint8List?> bytesOf(String id) async => bytes;
  @override
  Future<ImageSize?> dimensionsOf(String id) async => const ImageSize(80, 40);
}

/// The light edge each translation arrives with (IMG-13 A). The owner's
/// TR-47.1 A (2026-11-27): on a page photographed off level it follows the
/// line's slant, inside its slanted outline, as the outlines have since
/// TR-41 line 10; an upright band over its bounds lit the lines above and
/// below. TR-47.2 A: a card built again mid-run (scrolled back into view,
/// Translate opened again) doesn't replay its scan: translations already
/// shown get no edge again, and lines already found are outlined at once.
void main() {
  const width = 600.0, height = 300.0;
  final key = GlobalKey();

  Widget layer(
    List<List<double>> found,
    List<OcrBox> boxes, {
    List<List<double>?> foundQuads = const [],
    bool revealFound = true,
  }) => MaterialApp(
    home: Align(
      alignment: Alignment.topLeft,
      child: RepaintBoundary(
        key: key,
        child: SizedBox(
          width: width,
          height: height,
          child: TranslateScanLayer(
            found: found,
            foundQuads: foundQuads,
            boxes: boxes,
            revealFound: revealFound,
          ),
        ),
      ),
    ),
  );

  /// The layer's alpha, pixel by pixel.
  Future<ByteData> alpha(WidgetTester tester) async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = (await tester.runAsync(() => boundary.toImage()))!;
    final bytes = (await tester.runAsync(() => image.toByteData()))!;
    image.dispose();
    return bytes;
  }

  bool lit(ByteData bytes, int x, int y) =>
      bytes.getUint8((y * width.toInt() + x) * 4 + 3) > 20;

  group('on a page photographed off level', () {
    /// A line 400 × 24 px from [x], [y] along [degrees].
    List<double> quad(double x, double y, double degrees) {
      final a = degrees * math.pi / 180;
      final ux = math.cos(a), uy = math.sin(a);
      final vx = -uy, vy = ux;
      return [
        for (final (px, py) in [
          (x, y),
          (x + ux * 400, y + uy * 400),
          (x + ux * 400 + vx * 24, y + uy * 400 + vy * 24),
          (x + vx * 24, y + vy * 24),
        ]) ...[px / width, py / height],
      ];
    }

    List<double> bounds(List<double> q) {
      final xs = [q[0], q[2], q[4], q[6]], ys = [q[1], q[3], q[5], q[7]];
      final l = xs.reduce(math.min), t = ys.reduce(math.min);
      return [l, t, xs.reduce(math.max) - l, ys.reduce(math.max) - t];
    }

    /// Whether ([x], [y]) is inside quad [q], moved out by [pad] px.
    bool inside(List<double> q, double x, double y, {double pad = 0}) {
      for (var k = 0; k < 4; k++) {
        final ax = q[2 * k] * width, ay = q[2 * k + 1] * height;
        final bx = q[(2 * k + 2) % 8] * width;
        final by = q[(2 * k + 3) % 8] * height;
        final ex = bx - ax, ey = by - ay;
        final len = math.sqrt(ex * ex + ey * ey);
        if ((ex * (y - ay) - ey * (x - ax)) / len < -pad) return false;
      }
      return true;
    }

    testWidgets("a translation's edge passes along its line's slant, "
        'inside its outline, lighting none of the lines beside it', (
      tester,
    ) async {
      // Three lines along 10°, 40 px apart; the middle one's arrives.
      final quads = [
        for (final y in [60.0, 100.0, 140.0]) quad(100, y, 10),
      ];
      final found = [for (final q in quads) bounds(q)];
      await tester.pumpWidget(
        layer(found, const [], foundQuads: quads, revealFound: false),
      );
      await tester.pump(const Duration(seconds: 2));
      final unit = OcrBox(
        box: found[1],
        sourceBoxes: [found[1]],
        lineHeight: 24 / height,
        src: 'middle line',
        tgt: 'Mittlere Zeile',
        quads: [quads[1]],
      );
      await tester.pumpWidget(
        layer(found, [unit], foundQuads: quads, revealFound: false),
      );
      var onOthers = 0, onOwn = 0;
      final along = <double>[];
      for (var step = 0; step < 13; step++) {
        await tester.pump(const Duration(milliseconds: 50));
        final bytes = await alpha(tester);
        var own = 0;
        double? far;
        for (var y = 0; y < height; y++) {
          for (var x = 0; x < width; x++) {
            if (!lit(bytes, x, y)) continue;
            final px = x + 0.5, py = y + 0.5;
            // Inside a neighbour's line, clear of its outline's stroke.
            if (inside(quads[0], px, py, pad: -3) ||
                inside(quads[2], px, py, pad: -3)) {
              onOthers++;
            } else if (inside(quads[1], px, py, pad: -3)) {
              own++;
              far = math.max(far ?? 0, px);
            }
          }
        }
        onOwn = math.max(onOwn, own);
        if (far != null) along.add(far);
      }
      expect(onOthers, 0);
      expect(onOwn, greaterThan(200));
      // It moves along the line, left to right.
      expect(along.last, greaterThan(along.first + 150));
    });
  });

  testWidgets("a level line's edge still sweeps its whole box", (tester) async {
    const line = [0.1, 0.4, 0.6, 0.1];
    await tester.pumpWidget(layer(const [line], const []));
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpWidget(
      layer(
        const [line],
        const [
          OcrBox(box: line, sourceBoxes: [line], src: 's', tgt: 't'),
        ],
      ),
    );
    await tester.pump(scanRevealEdge * 0.5);
    final bytes = await alpha(tester);
    // Lit across the box's height at the edge's place, top to bottom.
    final xs = [
      for (var x = 60; x < 420; x++)
        if (lit(bytes, x, 135)) x,
    ];
    expect(xs, isNotEmpty);
    final x = xs.last - 2;
    for (var y = 122; y < 149; y += 3) {
      expect(lit(bytes, x, y), isTrue, reason: 'at $x, $y');
    }
  });

  group('a layer built again mid-run', () {
    final found = [
      for (final y in [40.0, 100.0, 160.0])
        [100 / width, y / height, 400 / width, 24 / height],
    ];
    final boxes = [
      for (final (i, r) in found.indexed)
        OcrBox(
          box: r,
          sourceBoxes: [r],
          lineHeight: 24 / height,
          src: 'line $i',
          tgt: 'Zeile $i',
        ),
    ];

    /// The most pixels lit inside [lines] (clear of their outlines) in one
    /// frame over [frames] frames 60 ms apart.
    Future<int> mostLit(
      WidgetTester tester,
      List<List<double>> lines, {
      int frames = 6,
    }) async {
      var most = 0;
      for (var step = 0; step < frames; step++) {
        await tester.pump(const Duration(milliseconds: 60));
        final bytes = await alpha(tester);
        var n = 0;
        for (final r in lines) {
          for (
            var y = (r[1] * height + 4).toInt();
            y < (r[1] + r[3]) * height - 4;
            y++
          ) {
            for (
              var x = (r[0] * width + 4).toInt();
              x < (r[0] + r[2]) * width - 4;
              x++
            ) {
              if (lit(bytes, x, y)) n++;
            }
          }
        }
        most = math.max(most, n);
      }
      return most;
    }

    testWidgets('passes no edge over the translations it is built with; one '
        'arriving later still gets its edge', (tester) async {
      await tester.pumpWidget(layer(found, boxes));
      expect(await mostLit(tester, found), 0);
      const later = [100 / width, 220 / height, 400 / width, 24 / height];
      await tester.pumpWidget(
        layer(
          [...found, later],
          [
            ...boxes,
            const OcrBox(
              box: later,
              sourceBoxes: [later],
              lineHeight: 24 / height,
              src: 'line 3',
              tgt: 'Zeile 3',
            ),
          ],
        ),
      );
      expect(await mostLit(tester, const [later]), greaterThan(200));
      expect(await mostLit(tester, found), 0);
      await tester.pumpWidget(const SizedBox());
    });

    Future<TranslateScanLayer> cardScan(
      WidgetTester tester,
      ProviderContainer container,
      ImageEntry entry,
    ) async {
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          Scaffold(
            body: SingleChildScrollView(
              child: TranslateImageCard(
                reorderIndex: 0,
                canReorder: false,
                entry: entry,
              ),
            ),
          ),
        ),
      );
      await tester.runAsync(() async {
        for (
          var attempt = 0;
          attempt < 100 && find.byType(TranslateScanLayer).evaluate().isEmpty;
          attempt++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
        }
      });
      return tester.widget<TranslateScanLayer>(find.byType(TranslateScanLayer));
    }

    testWidgets('a card made after OCR found its lines outlines them at '
        "once; one made before brings them in, also once they're found", (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          attachmentStoreProvider.overrideWithValue(_Store(db)),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await tester.runAsync(db.close);
      });
      const reading = ImageEntry(
        id: 'reading',
        attachmentId: 'image',
        phase: TranslatePhase.working,
      );
      expect((await cardScan(tester, container, reading)).revealFound, isTrue);
      // The same card once OCR found its lines.
      final withLines = ImageEntry(
        id: 'reading',
        attachmentId: 'image',
        phase: TranslatePhase.working,
        found: [found.first],
      );
      expect(
        (await cardScan(tester, container, withLines)).revealFound,
        isTrue,
      );
      // Made again (scrolled back into view), its lines found.
      await tester.pumpWidget(const SizedBox());
      expect(
        (await cardScan(tester, container, withLines)).revealFound,
        isFalse,
      );
      await tester.pumpWidget(const SizedBox());
    });
  });
}
