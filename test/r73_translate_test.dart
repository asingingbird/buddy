import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/attachments/image_dimensions.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_image_card.dart';
import 'package:buddy/features/translate/translate_image_viewer.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Store extends AttachmentStore {
  _Store(super.db, this.width, this.height)
    : bytes = Uint8List.fromList(
        img.encodePng(img.Image(width: width, height: height)),
      );
  final int width;
  final int height;
  final Uint8List bytes;
  @override
  Future<Uint8List?> bytesOf(String id) async => bytes;
  @override
  Future<ImageSize?> dimensionsOf(String id) async => ImageSize(width, height);
}

/// A working image card at 390 px with a [width]×[height] picture, its
/// pictures decoded and sized, with reduced motion: its stage is shown over
/// the dimmed picture, not the scan (IMG-13 A).
Future<void> _pumpWorking(
  WidgetTester tester,
  int width,
  int height, {
  ThemeData? theme,
  double window = 390,
}) async {
  tester.platformDispatcher.accessibilityFeaturesTestValue =
      const FakeAccessibilityFeatures(disableAnimations: true);
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
  tester.view.physicalSize = Size(window, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final db = AppDatabase(NativeDatabase.memory());
  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      attachmentStoreProvider.overrideWithValue(_Store(db, width, height)),
    ],
  );
  addTearDown(() async {
    container.dispose();
    await db.close();
  });
  await tester.pumpWidget(
    l10nProviderHost(
      container,
      const Scaffold(
        body: SingleChildScrollView(
          child: TranslateImageCard(
            reorderIndex: 0,
            canReorder: false,
            entry: ImageEntry(
              id: 'working',
              attachmentId: 'image',
              phase: TranslatePhase.working,
            ),
          ),
        ),
      ),
      theme: theme,
    ),
  );
  await tester.pump();
  await tester.runAsync(() async {
    for (
      var attempt = 0;
      attempt < 100 && find.byType(RawImage).evaluate().length < 2;
      attempt++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await tester.pump();
    }
    // The pictures' sizes, which set the clip.
    await Future<void>.delayed(const Duration(milliseconds: 50));
  });
  await tester.pump();
}

/// The stage: the label over the dimmed pane.
final _stage = find.byKey(const ValueKey('translate-working-stage'));

/// [_stage]'s rect in window coordinates.
Rect _stageRect(WidgetTester tester) {
  expect(_stage, findsOneWidget);
  final box = tester.renderObject<RenderBox>(_stage);
  return box.localToGlobal(Offset.zero) & box.size;
}

/// The translated picture's rect: the scrim's rounded clip.
Rect _pictureRect(WidgetTester tester) {
  final scrim = tester.renderObject<RenderBox>(
    find.byKey(const ValueKey('translate-working-scrim')),
  );
  for (RenderObject? o = scrim; o != null; o = o.parent) {
    if (o is RenderClipRRect && o.clipper != null) {
      return o.clipper!
          .getClip(o.size)
          .outerRect
          .shift(o.localToGlobal(Offset.zero));
    }
  }
  fail('the scrim stays on the picture');
}

/// REG-267 line 5 (coordinator ruling: FIX, the spinner as drawn before R8):
/// Translate's working indicator is drawn whole over the translated pane,
/// outside the picture's rounded clip (R8), on a picture lower or narrower
/// than it; the scrim stays on the picture, a tap on it still opens the
/// viewer, and the focus outline runs under it. Since IMG-13 A it is the
/// stage shown with reduced motion.
void main() {
  for (final (name, width, height) in const [
    ('wide 1600×150', 1600, 150),
    ('tall 200×1600', 200, 1600),
  ]) {
    testWidgets('$name picture at 390 px: the whole stage is painted', (
      tester,
    ) async {
      await _pumpWorking(tester, width, height);
      final discRect = _stageRect(tester);

      // The picture is smaller than the stage on one side.
      final picture = _pictureRect(tester);
      expect(
        picture.height < discRect.height || picture.width < discRect.width,
        isTrue,
        reason: 'picture $picture, stage $discRect',
      );

      // No clip between the stage and the page cuts it.
      final discBox = tester.renderObject<RenderBox>(_stage);
      for (RenderObject? o = discBox; o != null; o = o.parent) {
        if (o is RenderClipRRect && o.clipper != null) {
          final r = o.clipper!
              .getClip(o.size)
              .outerRect
              .shift(o.localToGlobal(Offset.zero));
          expect(
            r.intersect(discRect),
            discRect,
            reason: 'the stage $discRect is clipped to $r',
          );
        }
      }

      await tester.tapAt(discRect.center);
      // The route's transition, then the viewer.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(TranslateImageViewer), findsOneWidget);
      // It follows the card while the picture is translated (owner,
      // 2026-11-23).
      expect(
        tester
            .widget<TranslateImageViewer>(find.byType(TranslateImageViewer))
            .entryId,
        'working',
      );
    });

    for (final dark in [false, true]) {
      testWidgets('$name picture, keyboard focus (dark=$dark): the outline '
          'runs under the stage', (tester) async {
        final theme = dark ? AppTheme.dark() : AppTheme.light();
        // 520 px: the test font's square glyphs make the stage as wide as a
        // 390 px window's pane, leaving no edge beside it to look at.
        await _pumpWorking(tester, width, height, theme: theme, window: 520);
        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.alwaysTraditional;
        addTearDown(
          () => FocusManager.instance.highlightStrategy =
              FocusHighlightStrategy.automatic,
        );
        final target = find.byKey(const ValueKey('translate.target.working'));
        Focus.of(
          tester.element(
            find
                .descendant(of: target, matching: find.byType(GestureDetector))
                .first,
          ),
        ).requestFocus();
        await tester.pump();

        final disc = _stageRect(tester);
        final picture = _pictureRect(tester);
        // Where the 2 px outline's edge crosses the stage, in its padding
        // clear of the text: the top edge on a low picture, the left edge on
        // a narrow one.
        final low = picture.height < disc.height;
        final crossing = low
            ? Offset(disc.left + 8, picture.top + 1)
            : Offset(picture.left + 1, disc.top + 3);
        expect(disc.contains(crossing), isTrue);
        // Beyond the stage the outline still shows on the picture's edge.
        final beside = low
            ? Offset(disc.left - 10, picture.top + 1)
            : Offset(picture.left + 1, disc.top - 10);
        expect(disc.contains(beside), isFalse);
        expect(picture.contains(beside), isTrue, reason: 'picture $picture');

        final view = tester.binding.renderViews.first;
        final layer = view.debugLayer! as OffsetLayer;
        final bytes = await tester.runAsync(() async {
          final image = await layer.toImage(Offset.zero & view.size);
          final data = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          image.dispose();
          return data!;
        });
        final stride = view.size.width.toInt();
        int at(Offset p) =>
            bytes!.getUint32((p.dy.toInt() * stride + p.dx.toInt()) * 4);
        int rgba(Color c) =>
            ((c.r * 255).round() << 24) |
            ((c.g * 255).round() << 16) |
            ((c.b * 255).round() << 8) |
            (c.a * 255).round();
        final scheme = theme.colorScheme;
        expect(at(beside), rgba(scheme.primary), reason: 'outline beside');
        expect(at(crossing), rgba(scheme.surface), reason: 'stage is clean');
      });
    }
  }
}
