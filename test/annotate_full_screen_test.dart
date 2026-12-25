import 'dart:ui' show PointerDeviceKind;

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_controller.dart'
    show ChatController, ChatState, chatControllerProvider;
import 'package:buddy/features/draw/annotation_editor.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// A wide picture, so it fills the editor's width from x 0.
final _picture = Uint8List.fromList(
  img.encodePng(img.Image(width: 1600, height: 400)),
);

class _Store extends AttachmentStore {
  _Store(super.db);

  @override
  Future<Uint8List?> bytesOf(String id) async => _picture;
}

class _ReferenceDraw extends DrawController {
  @override
  DrawState build() => const DrawState(
    draft: DrawDraft(modelRef: 'p/m'),
    capabilities: ImageCapabilities(maxReferences: 4, supportsMask: true),
  );
}

class _EmptyChat extends ChatController {
  @override
  ChatState build() => const ChatState();
}

/// Chat's message box (shared with the Workshop) with one pending photo.
Widget _chat(AppDatabase db) => ProviderScope(
  overrides: [
    appDatabaseProvider.overrideWithValue(db),
    attachmentStoreProvider.overrideWithValue(_Store(db)),
  ],
  child: l10nHost(
    Align(
      alignment: Alignment.bottomCenter,
      child: ChatInputBar(
        controller: TextEditingController(),
        sending: false,
        canSend: true,
        onSend: () {},
        onStop: () {},
        onAttach: () {},
        onCamera: () {},
        pendingImages: const ['photo'],
        onRemoveImage: (_) {},
        onReplaceImage: (_, _) {},
        canAttach: true,
        onAttachDoc: () {},
        pendingDocs: const [],
        onRemoveDoc: (_) {},
        canAttachDoc: true,
      ),
    ),
    theme: AppTheme.light(),
    scaffold: true,
  ),
);

/// Draw with one reference picture.
Widget _draw(ProviderContainer container) =>
    l10nProviderHost(container, const DrawScreen(), theme: AppTheme.light());

/// Waits for the editor to decode its picture (a real isolate).
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// DRAW-43 A (owner, 2026-11-27): Annotate, from Chat's or the Workshop's
/// photo and from Draw's reference, opens as a full-screen dialog. On an
/// iPhone or iPad a page's back swipe took a stroke that started in the
/// screen's left 20 px and closed the editor with every mark lost; on a Mac
/// a mouse stroke there drew nothing. A full-screen dialog has no edge
/// swipe, so every stroke reaches the canvas.
void main() {
  for (final caller in ['Chat', 'Draw']) {
    for (final (platform, kind, size) in [
      (TargetPlatform.iOS, PointerDeviceKind.touch, const Size(390, 844)),
      (TargetPlatform.macOS, PointerDeviceKind.mouse, const Size(1280, 800)),
    ]) {
      testWidgets('$caller: a stroke from the left edge draws on '
          '${platform.name}', (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final db = AppDatabase(NativeDatabase.memory());
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            attachmentStoreProvider.overrideWithValue(_Store(db)),
            drawControllerProvider.overrideWith(_ReferenceDraw.new),
            chatControllerProvider.overrideWith(_EmptyChat.new),
          ],
        );
        try {
          if (caller == 'Chat') {
            await tester.pumpWidget(_chat(db));
          } else {
            container
                .read(drawControllerProvider.notifier)
                .addReference(
                  ReferenceImage(bytes: _picture, mime: 'image/png'),
                );
            await tester.pumpWidget(_draw(container));
          }
          await tester.pump();
          await tester.tap(
            findTooltip(AppLocalizationsEn().annotateImageNumbered(1)),
          );
          await _settle(tester);
          final editor = find.byType(AnnotationEditor);
          expect(editor, findsOneWidget);
          final route = ModalRoute.of(tester.element(editor))!;
          expect(route, isA<PageRoute<AnnotationResult>>());
          expect((route as PageRoute).fullscreenDialog, isTrue);

          // A stroke from x 6 across past the middle of the screen.
          final y = tester
              .getCenter(
                find
                    .descendant(of: editor, matching: find.byType(CustomPaint))
                    .first,
              )
              .dy;
          final stroke = await tester.startGesture(Offset(6, y), kind: kind);
          for (var x = 16.0; x <= size.width * 0.75; x += 10) {
            await stroke.moveTo(Offset(x, y));
            await tester.pump(const Duration(milliseconds: 16));
          }
          await stroke.up();
          await _settle(tester);

          expect(find.byType(AnnotationEditor), findsOneWidget);
          final undo = tester.widget<IconButton>(
            find
                .ancestor(
                  of: find.descendant(
                    of: editor,
                    matching: findTooltip(AppLocalizationsEn().annotateUndo),
                  ),
                  matching: find.byType(IconButton),
                )
                .first,
          );
          expect(undo.onPressed, isNotNull, reason: 'the stroke was drawn');
        } finally {
          await tester.pumpWidget(const SizedBox());
          container.dispose();
          await tester.runAsync(db.close);
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }
  }
}
