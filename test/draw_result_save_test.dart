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
import 'package:buddy/services/notification/notification_service.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel, PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// The result's picture, there.
class _Store extends AttachmentStore {
  _Store(super.db);

  @override
  Future<Uint8List?> bytesOf(String id) async => id == 'here'
      ? Uint8List.fromList(img.encodePng(img.Image(width: 40, height: 40)))
      : null;
}

class _EmptyChat extends ChatController {
  @override
  ChatState build() => const ChatState();
}

class _Draw extends DrawController {
  @override
  DrawState build() => const DrawState(
    draft: DrawDraft(modelRef: 'p/m'),
    capabilities: ImageCapabilities(maxReferences: 4),
    attempts: [
      DrawAttempt(
        id: 'attempt',
        request: ImageRequest(modelRef: 'p/m', prompt: 'Hills'),
        candidates: [
          DrawCandidate(fileId: 'here', mime: 'image/png', index: 0),
        ],
      ),
    ],
  );
}

/// DRAW-45 line 6: the result grid's Save reports a failed save through
/// the shared save (`saveImageBytes`), as the viewer's Save does: one
/// saved notice in its words (`imageSaveFailed`), and nothing else. The
/// grid's own catch, which never ran, and its message are gone.
void main() {
  testWidgets('a result whose save fails says so once, in the shared '
      "save's words", (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    const channel = MethodChannel('gal');
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call.method);
      if (call.method == 'hasAccess') return true;
      throw PlatformException(code: 'private-storage-path');
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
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

    final l10n = AppLocalizationsEn();
    await tester.tap(findTooltip(l10n.drawSaveImageNumbered(1)));
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    debugDefaultTargetPlatformOverride = null;

    // The picture was handed to the gallery, which refused it.
    expect(calls.where((m) => m != 'hasAccess'), isNotEmpty);
    final notices = container.read(notificationServiceProvider);
    expect([for (final n in notices) n.message], [l10n.imageSaveFailed]);
    expect(notices.single.level, NotificationLevel.error);
    expect(find.textContaining('private-storage-path'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 9));
  });
}
