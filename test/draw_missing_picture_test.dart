import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/features/chat/chat_controller.dart'
    show ChatController, ChatState, chatControllerProvider;
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_history_drawer.dart';
import 'package:buddy/features/draw/draw_lightbox.dart';
import 'package:buddy/features/draw/draw_missing_picture.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// `here` has a picture; `gone` is a drawing whose file is missing;
/// `broken` has bytes that are no picture.
class _Store extends AttachmentStore {
  _Store(super.db);

  @override
  Future<Uint8List?> bytesOf(String id) async => switch (id) {
    'here' => Uint8List.fromList(
      img.encodePng(img.Image(width: 40, height: 40)),
    ),
    'broken' => Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]),
    _ => null,
  };
}

class _EmptyChat extends ChatController {
  @override
  ChatState build() => const ChatState();
}

const _attempt = DrawAttempt(
  id: 'attempt',
  request: ImageRequest(modelRef: 'p/m', prompt: 'Hills', n: 2),
  candidates: [
    DrawCandidate(fileId: 'gone', mime: 'image/png', index: 0),
    DrawCandidate(fileId: 'here', mime: 'image/png', index: 1),
  ],
);

class _Draw extends DrawController {
  @override
  DrawState build() => const DrawState(
    draft: DrawDraft(modelRef: 'p/m'),
    capabilities: ImageCapabilities(maxReferences: 4),
    attempts: [_attempt],
  );
}

final _missing = AppLocalizationsEn().translateImageMissing;

/// A drawing whose picture is gone says so, in Translate's words, where it
/// showed a grey square in the results, an endless spinner in the viewer
/// and a grey tile in the history (owner, 2026-11-24).
void main() {
  Future<ProviderContainer> host(WidgetTester tester, Widget home) async {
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
    await tester.pumpWidget(l10nProviderHost(container, home));
    // Let the reads finish and the picture decode.
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    return container;
  }

  testWidgets('a result whose picture is gone shows it is no longer '
      'available, and its Save and Use as reference are off', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await host(tester, const DrawScreen());

    final tile = find.byType(DrawMissingPicture);
    expect(tile, findsOneWidget);
    expect(find.descendant(of: tile, matching: find.text(_missing)), findsOne);
    expect(
      find.descendant(
        of: tile,
        matching: find.byIcon(Icons.broken_image_outlined),
      ),
      findsOneWidget,
    );
    final l10n = AppLocalizationsEn();
    IconButton button(String tooltip) => tester.widget<IconButton>(
      find.ancestor(
        of: findTooltip(tooltip),
        matching: find.byType(IconButton),
      ),
    );
    expect(button(l10n.drawSaveImageNumbered(1)).onPressed, isNull);
    expect(button(l10n.drawUseImageAsReferenceNumbered(1)).onPressed, isNull);
    expect(button(l10n.drawSaveImageNumbered(2)).onPressed, isNotNull);
    expect(
      button(l10n.drawUseImageAsReferenceNumbered(2)).onPressed,
      isNotNull,
    );
    // The picture that is here still opens the viewer.
    expect(find.bySemanticsLabel('Open image viewer'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // A phone shows two results to a row (owner, 2026-11-30, DRAW-50.3 A):
  // its tile, about 175 px at 390 px, has room for the whole sentence.
  testWidgets('a result tile on a phone says so in the whole sentence', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await host(tester, const DrawScreen());

    final tile = find.byType(DrawMissingPicture);
    expect(
      tester.getSize(tile).width,
      greaterThanOrEqualTo(DrawMissingPicture.sentenceFrom),
    );
    expect(find.descendant(of: tile, matching: find.text(_missing)), findsOne);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a smaller tile says so in fewer words', (tester) async {
    await tester.pumpWidget(
      l10nHost(const Center(child: DrawMissingPicture(size: 80))),
    );
    final tile = find.byType(DrawMissingPicture);
    expect(
      find.descendant(
        of: tile,
        matching: find.text(AppLocalizationsEn().drawImageMissing),
      ),
      findsOneWidget,
    );
    // A screen reader still hears the whole sentence.
    expect(find.bySemanticsLabel(_missing), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the viewer says a picture is gone rather than load forever', (
    tester,
  ) async {
    await host(tester, const DrawLightbox(attempt: _attempt, initialIndex: 0));
    expect(find.text(_missing), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  // DRAW-40: as on the grid's tile, Save and Use as reference are off for a
  // picture the viewer shows as no longer available.
  testWidgets('the viewer turns Save and Use as reference off for a picture '
      'it shows as gone or unreadable', (tester) async {
    const attempt = DrawAttempt(
      id: 'three',
      request: ImageRequest(modelRef: 'p/m', prompt: 'Hills', n: 3),
      candidates: [
        DrawCandidate(fileId: 'here', mime: 'image/png', index: 0),
        DrawCandidate(fileId: 'gone', mime: 'image/png', index: 1),
        DrawCandidate(fileId: 'broken', mime: 'image/png', index: 2),
      ],
    );
    await host(tester, const DrawLightbox(attempt: attempt, initialIndex: 0));
    final l10n = AppLocalizationsEn();
    VoidCallback? action(String tooltip) => tester
        .widget<IconButton>(
          find.ancestor(
            of: findTooltip(tooltip),
            matching: find.byType(IconButton),
          ),
        )
        .onPressed;
    Future<void> next() async {
      await tester.tap(findTooltip(l10n.actionNext));
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    expect(action(l10n.drawSaveToDevice), isNotNull);
    expect(action(l10n.drawUseAsReference), isNotNull);
    await next();
    expect(find.text('2 / 3'), findsOneWidget);
    expect(find.text(_missing), findsOneWidget);
    expect(action(l10n.drawSaveToDevice), isNull);
    expect(action(l10n.drawUseAsReference), isNull);
    await next();
    expect(find.text('3 / 3'), findsOneWidget);
    expect(find.text(_missing), findsWidgets);
    expect(action(l10n.drawSaveToDevice), isNull);
    expect(action(l10n.drawUseAsReference), isNull);
    // Back on the picture that is here: both on again.
    await tester.tap(findTooltip(l10n.actionPrevious));
    await tester.pumpAndSettle();
    await tester.tap(findTooltip(l10n.actionPrevious));
    await tester.pumpAndSettle();
    expect(find.text('1 / 3'), findsOneWidget);
    expect(action(l10n.drawSaveToDevice), isNotNull);
    expect(action(l10n.drawUseAsReference), isNotNull);
  });

  testWidgets('a history thumbnail whose picture is gone shows a broken '
      'picture; one with no picture on show stays blank', (tester) async {
    await host(
      tester,
      const Row(
        children: [
          DrawSessionThumb(fileId: 'gone'),
          DrawSessionThumb(fileId: ''),
          DrawSessionThumb(fileId: 'here'),
        ],
      ),
    );
    expect(find.byType(DrawMissingPicture), findsOneWidget);
    expect(find.bySemanticsLabel(_missing), findsOneWidget);
  });
}
