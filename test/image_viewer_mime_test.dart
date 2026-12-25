import 'dart:async';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:drift/native.dart';
// Test seam for file_selector, already resolved transitively by the app.
// ignore: depend_on_referenced_packages
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/ocr_tool_state.dart';

class _Files extends FileSelectorPlatform {
  _Files(this.data, this.destination);
  final Uint8List data;
  final String destination;
  String? savedName;

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => XFile.fromData(data, name: 'photo.jpg');

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    savedName = options.suggestedName;
    return FileSaveLocation(destination);
  }
}

class _Attachments extends AttachmentStore {
  _Attachments(super.db, this.data);
  final Uint8List data;

  @override
  Future<Uint8List?> bytesOf(String id) async => data;
}

class _MissingAttachments extends AttachmentStore {
  _MissingAttachments(super.db);
  @override
  Future<Uint8List?> bytesOf(String id) async => null;
}

class _Ocr extends OcrToolController {
  final recognized = Completer<void>();
  @override
  Future<void> recognize(Uint8List bytes, {String? mime}) async {
    state = ocrToolStateOf(
      imageBytes: bytes,
      imageMime: mime ?? state.imageMime,
      phase: OcrPhase.done,
      blocks: const [
        ['text'],
      ],
    );
    recognized.complete();
  }
}

void main() {
  for (final locale in ['en', 'zh']) {
    testWidgets('loaded image announces viewer action in $locale', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      final data = Uint8List.fromList(
        image.encodePng(image.Image(width: 40, height: 40)),
      );
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          attachmentStoreProvider.overrideWithValue(_Attachments(db, data)),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const MessageImage(fileId: 'photo'),
          locale: Locale(locale),
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
      final action = locale == 'en' ? 'Open image viewer' : '打开图像查看器';
      // A button once the picture shows: it decodes off the fake clock.
      for (
        var i = 0;
        i < 50 && find.bySemanticsLabel(action).evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      final node = tester
          .getSemantics(find.bySemanticsLabel(action))
          .getSemanticsData();
      expect(node.label, action);
      expect(node.flagsCollection.isButton, isTrue);
      expect(node.hasAction(SemanticsAction.tap), isTrue);
      semantics.dispose();
    });
  }
  testWidgets('unloaded message image is not a viewer button', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(_MissingAttachments(db)),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const MessageImage(fileId: 'missing'),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Open image viewer'), findsNothing);
    expect(
      tester.getSemantics(find.byType(MessageImage)).flagsCollection.isButton,
      isFalse,
    );
    semantics.dispose();
  });
  for (final (ocr, reopen) in [(false, false), (true, false), (true, true)]) {
    testWidgets('${ocr ? 'OCR' : 'Chat'} viewer saves JPEG with .jpg name'
        '${reopen ? ' after its page is opened again' : ''}', (tester) async {
      final semantics = tester.ensureSemantics();
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final root = Directory.systemTemp.createTempSync('buddy-viewer-mime-');
      final data = Uint8List.fromList(
        image.encodeJpg(image.Image(width: 2, height: 2)),
      );
      final destination = File('${root.path}/saved.jpg');
      final files = _Files(data, destination.path);
      final previous = FileSelectorPlatform.instance;
      FileSelectorPlatform.instance = files;
      final db = AppDatabase(NativeDatabase.memory());
      final recognition = _Ocr();
      await db
          .into(db.attachments)
          .insert(
            AttachmentsCompanion.insert(
              id: 'photo',
              path: 'photo.jpg',
              mime: 'image/jpeg',
              bytes: data.length,
              createdAt: 0,
            ),
          );
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          attachmentStoreProvider.overrideWithValue(_Attachments(db, data)),
          ocrServiceProvider.overrideWithValue(
            OcrService(resolveModel: () async => null),
          ),
          ocrToolControllerProvider.overrideWith(() => recognition),
          ocrReadinessProvider.overrideWithValue(
            const AsyncData(ModelReadinessState.ready()),
          ),
        ],
      );
      addTearDown(() async {
        FileSelectorPlatform.instance = previous;
        container.dispose();
        await db.close();
        root.deleteSync(recursive: true);
      });
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          ocr ? const OcrScreen() : const MessageImage(fileId: 'photo'),
          scaffold: !ocr,
        ),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => precacheImage(
          MemoryImage(data),
          tester.element(find.byType(Scaffold).first),
        ),
      );
      await tester.pumpAndSettle();
      if (!ocr) {
        final node = tester
            .getSemantics(find.bySemanticsLabel('Open image viewer'))
            .getSemanticsData();
        expect(node.label, 'Open image viewer');
        expect(node.flagsCollection.isButton, isTrue);
        expect(node.hasAction(SemanticsAction.tap), isTrue);
      }
      if (ocr) {
        await tester.tap(find.byIcon(AppIcons.attachPhoto).first);
        await tester.pumpAndSettle();
        expect(recognition.recognized.isCompleted, isTrue);
        if (reopen) {
          // A page pushed over Tools is disposed when left; the result stays.
          await tester.pumpWidget(const SizedBox());
          await tester.pumpWidget(
            l10nProviderHost(container, const OcrScreen()),
          );
          await tester.pumpAndSettle();
        }
      }

      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.byIcon(AppIcons.download));
        // The save writes a real file; under a loaded full-suite run one
        // event-queue drain is not always enough for that I/O to land.
        bool landed() =>
            destination.existsSync() && destination.lengthSync() == data.length;
        for (var i = 0; i < 100 && !landed(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      await tester.pumpAndSettle();

      // With the save's date and time (TR-41 line 11 B).
      expect(
        files.savedName,
        matches(
          RegExp('^${ocr ? 'buddy_ocr' : 'buddy_image'}_\\d{8}-\\d{6}\\.jpg\$'),
        ),
      );
      expect(destination.readAsBytesSync(), data);
      debugDefaultTargetPlatformOverride = null;
      semantics.dispose();
    });
  }
}
