import 'dart:async';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_lightbox.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// Stand-in pictures: `s<i>` square, `w<i>` 21:9 (the widest Draw asks for).
class _Store extends Fake implements AttachmentStore {
  _Store(this.pictures);

  final Map<String, Uint8List> pictures;

  @override
  Future<Uint8List?> bytesOf(String id) async => pictures[id];
}

final _en = lookupAppLocalizations(const Locale('en'));

/// XC-46.1 (owner, 2026-11-12, recommended option A): Draw's picture viewer
/// keeps clear of a system bar or cutout at the side of a phone on its side,
/// as the pages of XC-46 do: Next ends 16 px before the bar and the picture
/// centres under the "2 / 3" counter. The viewer opens in the Draw tab beside
/// the side rail, which takes a bar on the left, so that side is unchanged.
///
/// The real app and shell in an 844×390 window with a 24 px status bar and a
/// 48 px bar (or a 32 px cutout) at a side; the fonts a phone draws with
/// (support/real_fonts.dart).
void main() {
  late Map<String, Uint8List> pictures;

  setUpAll(() async {
    await loadRealFonts();
    Uint8List png(int width, int height) => Uint8List.fromList(
      img.encodePng(img.Image(width: width, height: height)),
    );
    pictures = {
      for (var i = 0; i < 3; i++) ...{
        's$i': png(600, 600),
        'w$i': png(2100, 900),
      },
    };
  });

  const size = Size(844, 390);
  const bar = 48.0;
  const cutout = 32.0;

  /// Opens the viewer from the Draw tab on a three-picture result at
  /// picture 2, so both arrows show.
  Future<void> openViewer(
    WidgetTester tester,
    FakeViewPadding padding, {
    bool wide = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = padding;
    tester.view.viewPadding = padding;
    addTearDown(tester.view.reset);
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(_Store(pictures)),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    container.read(routerProvider).go('/draw');
    await tester.pumpAndSettle();
    final attempt = DrawAttempt(
      id: 'a1',
      request: const ImageRequest(modelRef: 'p1/m2', prompt: 'Hills', n: 3),
      candidates: [
        for (var i = 0; i < 3; i++)
          DrawCandidate(
            fileId: '${wide ? 'w' : 's'}$i',
            mime: 'image/png',
            index: i,
          ),
      ],
    );
    // As the result's thumbnail opens it: on the Draw tab's navigator.
    unawaited(
      Navigator.of(tester.element(find.byType(DrawScreen))).push(
        MaterialPageRoute<void>(
          builder: (_) => DrawLightbox(attempt: attempt, initialIndex: 1),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // Let the pictures decode.
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  Rect arrow(WidgetTester tester, String label) => tester.getRect(
    find.descendant(
      of: find.byType(DrawLightbox),
      matching: findTooltip(label),
    ),
  );

  Rect picture(WidgetTester tester) => tester.getRect(
    find.descendant(
      of: find.byType(DrawLightbox),
      matching: find.byType(Image),
    ),
  );

  double counterCentre(WidgetTester tester) =>
      tester.getCenter(find.text('2 / 3')).dx;

  testWidgets('XC-46.1: with a bar on the right, Next ends 16 px before it '
      'and the picture centres under the counter', (tester) async {
    await openViewer(tester, const FakeViewPadding(top: 24, right: bar));
    final next = arrow(tester, _en.actionNext);
    expect(next.left, moreOrLessEquals(724));
    expect(next.right, moreOrLessEquals(size.width - bar - 16));
    final counter = counterCentre(tester);
    expect(counter, moreOrLessEquals(436.5));
    final pic = picture(tester);
    expect(pic.center.dx, moreOrLessEquals(counter));
    final previous = arrow(tester, _en.actionPrevious);
    expect(
      pic.center.dx - previous.center.dx,
      moreOrLessEquals(next.center.dx - pic.center.dx),
      reason: 'the picture centres between the arrows',
    );
  });

  testWidgets('XC-46.1: a 21:9 picture ends at the bar on the right', (
    tester,
  ) async {
    await openViewer(
      tester,
      const FakeViewPadding(top: 24, right: bar),
      wide: true,
    );
    final pic = picture(tester);
    expect(pic.right, moreOrLessEquals(size.width - bar));
    expect(pic.width, moreOrLessEquals(719));
    expect(pic.center.dx, moreOrLessEquals(counterCentre(tester)));
  });

  testWidgets('XC-46.1: beside a cutout on the right (the bar on the left), '
      'Next ends 16 px before the cutout', (tester) async {
    await openViewer(
      tester,
      const FakeViewPadding(top: 24, left: bar, right: cutout),
    );
    final next = arrow(tester, _en.actionNext);
    expect(next.left, moreOrLessEquals(740));
    expect(next.right, moreOrLessEquals(size.width - cutout - 16));
    expect(picture(tester).center.dx, moreOrLessEquals(counterCentre(tester)));
  });

  testWidgets('XC-46.1: with a bar on the left the side rail takes it and the '
      'viewer is as before', (tester) async {
    await openViewer(tester, const FakeViewPadding(top: 24, left: bar));
    // The viewer's page starts where the rail, padded by the bar, ends.
    final page = tester.getRect(find.byType(DrawLightbox));
    expect(page.left, moreOrLessEquals(125));
    final previous = arrow(tester, _en.actionPrevious);
    // 16 px from the rail, not the bar's width again.
    expect(previous.left, moreOrLessEquals(page.left + 16));
    final next = arrow(tester, _en.actionNext);
    expect(next.right, moreOrLessEquals(size.width - 16));
    expect(
      picture(tester).center.dx,
      moreOrLessEquals((page.left + size.width) / 2),
    );
  });
}
