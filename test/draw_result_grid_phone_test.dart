import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/features/chat/chat_controller.dart'
    show ChatController, ChatState, chatControllerProvider;
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// Every result's picture, there.
class _Store extends AttachmentStore {
  _Store(super.db);

  @override
  Future<Uint8List?> bytesOf(String id) async =>
      Uint8List.fromList(img.encodePng(img.Image(width: 40, height: 40)));
}

class _EmptyChat extends ChatController {
  @override
  ChatState build() => const ChatState();
}

/// One card with four variations.
class _Draw extends DrawController {
  @override
  DrawState build() => const DrawState(
    draft: DrawDraft(modelRef: 'p/m'),
    capabilities: ImageCapabilities(maxReferences: 4),
    attempts: [
      DrawAttempt(
        id: 'attempt',
        request: ImageRequest(modelRef: 'p/m', prompt: 'Hills', n: 4),
        candidates: [
          DrawCandidate(fileId: 'p0', mime: 'image/png', index: 0),
          DrawCandidate(fileId: 'p1', mime: 'image/png', index: 1),
          DrawCandidate(fileId: 'p2', mime: 'image/png', index: 2),
          DrawCandidate(fileId: 'p3', mime: 'image/png', index: 3),
        ],
      ),
    ],
  );
}

/// DRAW-50.3 A (owner, 2026-11-30): where four pictures to a row would be
/// narrower than two touch targets (96 px), as on a phone, Draw shows two to
/// a row, each picture's Save and Use as reference side by side under it,
/// and four variations a 2 × 2 grid; wider windows keep four to a row.
void main() {
  final l10n = AppLocalizationsEn();

  Future<void> pumpDraw(
    WidgetTester tester,
    double width,
    TargetPlatform platform,
  ) async {
    tester.view.physicalSize = Size(width, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    debugDefaultTargetPlatformOverride = platform;
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        drawControllerProvider.overrideWith(_Draw.new),
        chatControllerProvider.overrideWith(_EmptyChat.new),
        attachmentStoreProvider.overrideWithValue(_Store(db)),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await tester.runAsync(db.close);
    });
    await tester.pumpWidget(l10nProviderHost(container, const DrawScreen()));
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
  }

  Offset save(WidgetTester tester, int n) =>
      tester.getCenter(findTooltip(l10n.drawSaveImageNumbered(n)));
  Offset reference(WidgetTester tester, int n) =>
      tester.getCenter(findTooltip(l10n.drawUseImageAsReferenceNumbered(n)));

  for (final (width, picture) in [
    (360.0, 160.0),
    (390.0, 175.0),
    (412.0, 186.0),
  ]) {
    testWidgets('a ${width.round()} px phone shows two pictures to a row, '
        'their two buttons side by side', (tester) async {
      await pumpDraw(tester, width, TargetPlatform.android);
      for (var n = 1; n <= 4; n++) {
        expect(
          reference(tester, n).dy,
          save(tester, n).dy,
          reason: "picture $n's Save and Use as reference share a row",
        );
        expect(reference(tester, n).dx, greaterThan(save(tester, n).dx));
      }
      // A 2 × 2 grid: 1 and 2 on the first row, 3 and 4 under them.
      expect(save(tester, 2).dy, save(tester, 1).dy);
      expect(save(tester, 4).dy, save(tester, 3).dy);
      expect(save(tester, 3).dy, greaterThan(save(tester, 1).dy));
      expect(save(tester, 3).dx, save(tester, 1).dx);
      expect(save(tester, 4).dx, save(tester, 2).dx);
      // About twice as big as four to a row: two pictures and one gap
      // fill the card.
      expect(save(tester, 2).dx - save(tester, 1).dx, closeTo(picture + 8, 1));
      debugDefaultTargetPlatformOverride = null;
      expect(tester.takeException(), isNull);
    });
  }

  for (final (width, platform) in [
    (700.0, TargetPlatform.linux),
    (1100.0, TargetPlatform.linux),
    (700.0, TargetPlatform.android),
  ]) {
    testWidgets('a ${width.round()} px ${platform.name} window keeps four '
        'pictures to a row', (tester) async {
      await pumpDraw(tester, width, platform);
      for (var n = 2; n <= 4; n++) {
        expect(save(tester, n).dy, save(tester, 1).dy);
        expect(save(tester, n).dx, greaterThan(save(tester, n - 1).dx));
      }
      for (var n = 1; n <= 4; n++) {
        expect(reference(tester, n).dy, save(tester, n).dy);
      }
      debugDefaultTargetPlatformOverride = null;
      expect(tester.takeException(), isNull);
    });
  }
}
