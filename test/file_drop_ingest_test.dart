import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/llm/llm_stream_event.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/widgets/file_drop_target.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart' as flutter_test;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/ocr_tool_state.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

final _png = Uint8List.fromList(
  image.encodePng(image.Image(width: 2, height: 2)),
);

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState(modelRef: 'p/m');

  void reply() => state = const ChatState(modelRef: 'p/m', sending: true);

  void clearModel() => state = const ChatState();
}

/// Starts a reply and never finishes it, so the Workshop stays mid-reply with
/// partial text showing.
class _ReplyingLlm implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    final events = StreamController<LlmStreamEvent>()
      ..add(const TextDelta('Partial reply'));
    return events.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Ocr extends OcrToolController {
  @override
  OcrToolState build() => const OcrToolState();
  @override
  Future<void> recognize(Uint8List bytes, {String? mime}) async {
    state = ocrToolStateOf(imageBytes: bytes, phase: OcrPhase.done);
  }
}

class _Translate extends TranslateController {
  @override
  TranslateState build() => const TranslateState(imageEntries: []);
  // Exercise the real setImage + reference ownership without network/OCR work.
  @override
  Future<void> translateImage(String entryId) async {}

  void seedHistory() {
    state = state.copyWith(
      entries: [
        for (var i = 0; i < 10; i++)
          TranslationEntry(
            id: 'history-$i',
            source: 'Previous card $i',
            order: i.toDouble(),
          ),
        const TranslationEntry(id: 'blank'),
      ],
    );
  }
}

class _Draw extends DrawController {
  @override
  DrawState build() => const DrawState(
    draft: DrawDraft(modelRef: 'p/m'),
    capabilities: ImageCapabilities(maxReferences: 2),
  );

  void removeReferenceCapability() => state = state.copyWith(
    capabilities: const ImageCapabilities(maxReferences: 0),
  );
}

class _LargeFile extends DropItemFile {
  _LargeFile(super.name, this.size);
  final int size;
  @override
  Future<int> length() async => size;
  @override
  Future<Uint8List> readAsBytes() =>
      throw StateError('Must reject before reading');
}

class _PhotoPicker extends FileSelectorPlatform {
  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => [_LargeFile('photo.png', 50 * 1024 * 1024)];
}

class _Picker extends FileSelectorPlatform {
  _Picker(this.files);
  final List<XFile> files;
  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => files;
}

/// A picker that fails, as with no file portal on Linux.
class _FailingPicker extends FileSelectorPlatform {
  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => throw PlatformException(code: 'no_portal');
}

class _UnreadableFile extends DropItemFile {
  _UnreadableFile([super.path = 'unreadable.png']);
  @override
  Future<Uint8List> readAsBytes() async =>
      throw const FileSystemException('Cannot read dropped image');
}

Finder get _input => find.byWidgetPredicate(
  (widget) => widget is FileDropTarget && widget.enabled,
);

void main() {
  // These exercise native file-path drops; mobile keeps the existing pickers.
  void testWidgets(String description, WidgetTesterCallback callback) {
    flutter_test.testWidgets(
      description,
      callback,
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );
  }

  late AppDatabase db;
  late ProviderContainer container;
  late AttachmentStore store;
  late Directory dir;
  late PathProviderPlatform originalPaths;
  late AppLocalizations en;
  late AppLocalizations zh;

  setUpAll(() async {
    en = await AppLocalizations.delegate.load(const Locale('en'));
    zh = await AppLocalizations.delegate.load(const Locale('zh'));
  });

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('buddy-file-drop');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(dir.path);
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    store = AttachmentStore(db);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(store),
        chatControllerProvider.overrideWith(_Chat.new),
        llmServiceProvider.overrideWithValue(_ReplyingLlm()),
        ocrToolControllerProvider.overrideWith(_Ocr.new),
        translateControllerProvider.overrideWith(_Translate.new),
        drawControllerProvider.overrideWith(_Draw.new),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
        ocrServiceProvider.overrideWithValue(
          OcrService(resolveModel: () async => null),
        ),
      ],
    );
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'Test',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.test',
        keyRef: 'key',
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'model',
        displayName: 'Test',
        caps: ent.ModelCapabilities(
          vision: true,
          documents: true,
          video: true,
          tools: true,
        ),
      ),
    );
    await container.read(providersControllerProvider.future);
  });

  tearDown(() async {
    container.dispose();
    await db.close();
    PathProviderPlatform.instance = originalPaths;
    dir.deleteSync(recursive: true);
  });

  Future<void> pump(
    WidgetTester tester,
    Widget screen, {
    Locale? locale,
  }) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(container, screen, locale: locale ?? const Locale('en')),
    );
    await tester.pumpAndSettle();
  }

  /// Disk reads, native codecs and overlay isolates do not advance on the
  /// widget fake clock. Yield real time between frames until previews finish:
  /// up to about 10 s of real time for a loaded machine running the full
  /// suite, but at most 5 s on the fake clock so timed notices stay visible.
  Future<void> settleIngest(
    WidgetTester tester, {
    bool Function()? until,
  }) async {
    for (var frame = 0; frame < 200; frame++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 25));
      final idle = find.byType(CircularProgressIndicator).evaluate().isEmpty;
      if (idle && (until?.call() ?? true)) break;
    }
    expect(find.byType(CircularProgressIndicator), findsNothing);
  }

  /// Pumps frames, without moving the fake clock, until [work] is done: its
  /// disk reads, codecs and isolates run on real time.
  Future<void> finish(WidgetTester tester, Future<void> work) async {
    final done = work.then((_) => true);
    while (true) {
      final finished = await tester.runAsync(
        () => Future.any([
          done,
          Future<bool>.delayed(const Duration(milliseconds: 50), () => false),
        ]),
      );
      await tester.pump();
      if (finished ?? true) return;
    }
  }

  /// Drops [files] on the input, waits for its owner's ingest to finish, then
  /// for previews to settle; a test that knows the outcome passes [until].
  Future<void> drop(
    WidgetTester tester,
    List<XFile> files, {
    bool Function()? until,
  }) async {
    final plugin = tester.widget<DropTarget>(
      find
          .descendant(of: _input.first, matching: find.byType(DropTarget))
          .first,
    );
    final target = tester.state<FileDropTargetState>(_input.first);
    await tester.runAsync(() async {
      final items = <DropItem>[];
      for (final file in files) {
        items.add(
          file is DropItem
              ? file
              : DropItemFile.fromData(
                  await file.readAsBytes(),
                  name: file.name,
                  path: file.name,
                ),
        );
      }
      plugin.onDragDone!(
        DropDoneDetails(
          files: items,
          localPosition: const Offset(1, 1),
          globalPosition: Offset.zero,
        ),
      );
    });
    // Null only when the target refused the drop (disabled or missed).
    if (target.receiving case final receiving?) {
      await finish(tester, receiving);
    }
    await settleIngest(tester, until: until);
  }

  testWidgets('Chat drops stage multiple images and documents in the draft', (
    tester,
  ) async {
    await pump(tester, const ChatScreen());
    await drop(
      tester,
      [
        XFile.fromData(_png, name: 'first.PNG', path: 'first.PNG'),
        XFile.fromData(
          Uint8List.fromList(utf8.encode('notes')),
          name: 'notes.md',
          path: 'notes.md',
        ),
        XFile.fromData(_png, name: 'second.png', path: 'second.png'),
      ],
      until: () {
        final bar = tester.widget<ChatInputBar>(find.byType(ChatInputBar));
        return bar.pendingImages.length == 2 && bar.pendingDocs.length == 1;
      },
    );
    final composer = tester.widget<ChatInputBar>(find.byType(ChatInputBar));
    expect(composer.pendingImages, hasLength(2));
    expect(composer.pendingDocs.single.name, 'notes.md');
    await tester.runAsync(() async {
      final rows = await db.select(db.attachments).get();
      expect(rows, hasLength(3));
      // Each picture as it was dropped, a PNG every model takes (owner,
      // 2026-11-27).
      expect(rows.where((row) => row.mime == 'image/png'), hasLength(2));
      for (final id in composer.pendingImages) {
        expect(await store.bytesOf(id), _png);
      }
      expect(rows.every((row) => row.refCount == 0), isTrue);
      expect(
        await store.bytesOf(composer.pendingDocs.single.fileId),
        utf8.encode('notes'),
      );
    });
  });

  testWidgets(
    'Chat rejects unsupported, oversized and malformed files with its picker message',
    (tester) async {
      await pump(tester, const ChatScreen());
      for (final file in [
        XFile.fromData(
          _png,
          name: 'not-an-image.exe',
          path: 'not-an-image.exe',
        ),
        _LargeFile('large.pdf', 21 * 1024 * 1024),
        _LargeFile('large.png', 33 * 1024 * 1024),
        XFile.fromData(
          Uint8List.fromList([1, 2, 3]),
          name: 'broken.png',
          path: 'broken.png',
        ),
      ]) {
        await drop(tester, [file]);
        expect(find.text(en.chatAttachmentLimit), findsOneWidget);
        final composer = tester.widget<ChatInputBar>(find.byType(ChatInputBar));
        expect(composer.pendingImages, isEmpty);
        expect(composer.pendingDocs, isEmpty);
      }
    },
  );

  testWidgets(
    'OCR loads the first supported image and reports excluded files',
    (tester) async {
      await pump(tester, const OcrScreen());
      await drop(tester, [
        XFile.fromData(
          Uint8List.fromList([1]),
          name: 'unsupported.txt',
          path: 'unsupported.txt',
        ),
        XFile.fromData(_png, name: 'image.png', path: 'image.png'),
        XFile.fromData(
          Uint8List.fromList([2]),
          name: 'ignored.jpg',
          path: 'ignored.jpg',
        ),
      ]);
      expect(container.read(ocrToolControllerProvider).imageBytes, _png);
      expect(find.text(en.fileDropImagesOnlyWarning), findsOneWidget);
    },
  );

  testWidgets('OCR rejects a non-image without changing its empty state', (
    tester,
  ) async {
    await pump(tester, const OcrScreen());
    await drop(tester, [
      XFile.fromData(_png, name: 'image.pdf', path: 'image.pdf'),
    ]);
    expect(container.read(ocrToolControllerProvider).imageBytes, isNull);
    expect(find.text(en.fileDropImagesOnlyWarning), findsOneWidget);
  });

  testWidgets(
    'Translate creates an entry and reuses the picker attachment store',
    (tester) async {
      await pump(tester, const TranslateScreen());
      await drop(tester, [
        XFile.fromData(_png, name: 'image.png', path: 'image.png'),
      ]);
      final entry = container
          .read(translateControllerProvider)
          .imageEntries
          .single;
      expect(entry.attachmentId, isNotNull);
      await tester.runAsync(() async {
        expect(await store.bytesOf(entry.attachmentId!), _png);
        expect((await db.select(db.attachments).get()).single.refCount, 1);
      });
      await drop(tester, [
        XFile.fromData(_png, name: 'next.png', path: 'next.png'),
      ]);
      final entries = container.read(translateControllerProvider).imageEntries;
      expect(entries, hasLength(2));
      expect(entries.first.attachmentId, entry.attachmentId);
    },
  );

  testWidgets('Translate appends a paired card and reports unsupported types', (
    tester,
  ) async {
    final ctl = container.read(translateControllerProvider.notifier);
    ctl.addImageEntry();
    final id = container
        .read(translateControllerProvider)
        .imageEntries
        .single
        .id;
    await pump(tester, const TranslateScreen());
    await drop(tester, [
      XFile.fromData(_png, name: 'image.exe', path: 'image.exe'),
    ]);
    expect(
      container
          .read(translateControllerProvider)
          .imageEntries
          .single
          .attachmentId,
      isNull,
    );
    expect(find.text(en.fileDropImagesOnlyWarning), findsOneWidget);
    await drop(
      tester,
      [
        XFile.fromData(_png, name: 'image.png', path: 'image.png'),
        XFile.fromData(_png, name: 'next.png', path: 'next.png'),
      ],
      until: () =>
          container
              .read(translateControllerProvider)
              .imageEntries
              .where((entry) => entry.attachmentId != null)
              .length ==
          2,
    );
    final entry = container
        .read(translateControllerProvider)
        .imageEntries
        .where((entry) => entry.attachmentId != null)
        .first;
    expect(entry.id, isNot(id));
    expect(entry.attachmentId, isNotNull);
    expect(
      container
          .read(translateControllerProvider)
          .imageEntries
          .where((entry) => entry.attachmentId != null),
      hasLength(2),
    );
  });

  DropTarget inputPlugin(WidgetTester tester) => tester.widget<DropTarget>(
    find.descendant(of: _input, matching: find.byType(DropTarget)).first,
  );

  Future<void> hoverInput(WidgetTester tester) async {
    final target = _input;
    final rect = tester.getRect(target);
    final plugin = inputPlugin(tester);
    plugin.onDragEntered!(
      DropEventDetails(
        localPosition: rect.size.center(Offset.zero),
        globalPosition: rect.center,
      ),
    );
    plugin.onDragUpdated!(
      DropEventDetails(
        localPosition: rect.size.center(Offset.zero),
        globalPosition: rect.center,
      ),
    );
    await tester.pump();
    final hint = find.text(tester.widget<FileDropTarget>(target).hint);
    expect(hint, findsOneWidget);
    expect(rect.contains(tester.getCenter(hint)), isTrue);
    final text = tester.widget<Text>(hint);
    expect(
      text.style!.color,
      Theme.of(tester.element(hint)).colorScheme.onSurface,
    );
    expect(tester.getRect(target), rect);
    expect(rect.height, lessThan(600));
    plugin.onDragDone!(
      DropDoneDetails(
        files: [
          DropItemFile.fromData(_png, name: 'cancel.png', path: 'cancel.png'),
        ],
        localPosition: const Offset(-1, -1),
        globalPosition: rect.topLeft - const Offset(1, 1),
      ),
    );
    await tester.pump();
    expect(hint, findsNothing);
  }

  testWidgets('Chat highlights only the composer and an outside drop cancels', (
    tester,
  ) async {
    await pump(tester, const ChatScreen());
    await hoverInput(tester);
    expect(
      tester.widget<ChatInputBar>(find.byType(ChatInputBar)).pendingImages,
      isEmpty,
    );
    await drop(tester, [
      XFile.fromData(_png, name: 'inside.png', path: 'inside.png'),
    ]);
    expect(
      tester.widget<ChatInputBar>(find.byType(ChatInputBar)).pendingImages,
      hasLength(1),
    );
  });

  testWidgets(
    'Workshop highlights only the composer and drops reuse picker storage',
    (tester) async {
      await pump(tester, const WorkshopScreen());
      await hoverInput(tester);
      expect(
        tester.widget<ChatInputBar>(find.byType(ChatInputBar)).pendingImages,
        isEmpty,
      );
      await drop(tester, [
        XFile.fromData(_png, name: 'inside.png', path: 'inside.png'),
        XFile.fromData(
          Uint8List.fromList([1]),
          name: 'notes.md',
          path: 'notes.md',
        ),
      ]);
      final composer = tester.widget<ChatInputBar>(find.byType(ChatInputBar));
      expect(composer.pendingImages, hasLength(1));
      expect(composer.pendingDocs.single.name, 'notes.md');
      // The picture as it was dropped, with its own type (owner, 2026-11-27).
      await tester.runAsync(() async {
        final id = composer.pendingImages.single;
        expect((await store.metadata(id))!.mime, 'image/png');
        expect(await store.bytesOf(id), _png);
      });
    },
  );

  testWidgets(
    'Draw highlights only input, outside cancels and reference limit is preserved',
    (tester) async {
      await pump(tester, const DrawScreen());
      await hoverInput(tester);
      expect(container.read(drawControllerProvider).draft.references, isEmpty);
      await drop(
        tester,
        [
          for (var i = 0; i < 3; i++)
            XFile.fromData(_png, name: '$i.png', path: '$i.png'),
        ],
        until: () =>
            container.read(drawControllerProvider).draft.references.length == 2,
      );
      expect(
        container.read(drawControllerProvider).draft.references,
        hasLength(2),
      );
      expect(
        tester.widget<DropTarget>(find.byType(DropTarget)).enable,
        isFalse,
      );
      expect(find.text(en.drawReferenceLimit), findsOneWidget);
    },
  );

  testWidgets('Draw model without reference support never reads a drop', (
    tester,
  ) async {
    (container.read(drawControllerProvider.notifier) as _Draw)
        .removeReferenceCapability();
    await pump(tester, const DrawScreen());
    final plugin = tester.widget<DropTarget>(find.byType(DropTarget));
    expect(plugin.enable, isFalse);
    plugin.onDragEntered!(
      DropEventDetails(
        localPosition: const Offset(1, 1),
        globalPosition: Offset.zero,
      ),
    );
    plugin.onDragDone!(
      DropDoneDetails(
        files: [_UnreadableFile()],
        localPosition: const Offset(1, 1),
        globalPosition: Offset.zero,
      ),
    );
    await tester.pump();
    expect(container.read(drawControllerProvider).draft.references, isEmpty);
    expect(container.read(notificationServiceProvider), isEmpty);
    expect(find.text(en.fileDropImageHint), findsNothing);
  });

  group('REG-196.15 one warning for a pick or drop refused twice', () {
    final gif = Uint8List.fromList(utf8.encode('GIF89a'));

    testWidgets('a drop joins the left-out, format and limit refusals and '
        'stops reading once the set is full', (tester) async {
      await pump(tester, const DrawScreen());
      var warnings = 0;
      final subscription = container.listen(
        notificationToastSignalProvider,
        (_, _) => warnings++,
      );
      await drop(
        tester,
        [
          DropItemFile.fromData(_png, name: 'notes.txt', path: 'notes.txt'),
          DropItemFile.fromData(gif, name: 'anim.gif', path: 'anim.gif'),
          DropItemFile.fromData(_png, name: 'a.png', path: 'a.png'),
          DropItemFile.fromData(_png, name: 'b.png', path: 'b.png'),
          // Read, it would fail as a saved error.
          _LargeFile('c.png', 1),
        ],
        until: () =>
            container.read(drawControllerProvider).draft.references.length == 2,
      );
      subscription.close();
      expect(warnings, 1);
      expect(container.read(notificationServiceProvider), isEmpty);
      expect(find.text(en.drawReferenceFormatAndLimit), findsOneWidget);
    });

    testWidgets('a pick joins the format and limit refusals', (tester) async {
      final original = FileSelectorPlatform.instance;
      FileSelectorPlatform.instance = _Picker([
        XFile.fromData(gif, name: 'anim.gif', path: 'anim.gif'),
        for (final name in ['a.jpg', 'b.jpg', 'c.jpg'])
          XFile.fromData(_png, name: name, path: name),
      ]);
      addTearDown(() => FileSelectorPlatform.instance = original);
      await pump(tester, const DrawScreen());
      var warnings = 0;
      final subscription = container.listen(
        notificationToastSignalProvider,
        (_, _) => warnings++,
      );
      await tester.tap(findTooltip(en.drawAddReference));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(findTooltip(en.chatAttachPhoto));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      subscription.close();
      expect(
        container.read(drawControllerProvider).draft.references,
        hasLength(2),
      );
      expect(warnings, 1);
      expect(find.text(en.drawReferenceFormatAndLimit), findsOneWidget);
    });
  });

  testWidgets(
    'OCR highlights only image input and outside drops leave it empty',
    (tester) async {
      await pump(tester, const OcrScreen());
      await hoverInput(tester);
      expect(container.read(ocrToolControllerProvider).imageBytes, isNull);
      await drop(tester, [
        XFile.fromData(_png, name: 'inside.png', path: 'inside.png'),
      ]);
      expect(container.read(ocrToolControllerProvider).imageBytes, _png);
      // The selected image is also an image input; text/results are not targets.
      await hoverInput(tester);
    },
  );

  testWidgets(
    'Translate screen drag reveals only blank input; outside cancels; inside appends',
    (tester) async {
      final ctl = container.read(translateControllerProvider.notifier);
      (ctl as _Translate).seedHistory();
      await pump(tester, const TranslateScreen());
      final observer = tester.widget<DropTarget>(find.byType(DropTarget).first);
      observer.onDragEntered!(
        DropEventDetails(
          localPosition: const Offset(20, 20),
          globalPosition: const Offset(20, 20),
        ),
      );
      await tester.pumpAndSettle();
      final blank = container.read(translateControllerProvider).entries.last;
      expect(isBlankCard(blank), isTrue);
      final rect = tester.getRect(_input);
      expect(rect.top, greaterThanOrEqualTo(100));
      expect(rect.bottom, lessThanOrEqualTo(800));
      expect(find.text(en.fileDropImageHint), findsOneWidget);
      expect(
        rect.contains(tester.getCenter(find.text(en.fileDropImageHint))),
        isTrue,
      );
      observer.onDragDone!(
        DropDoneDetails(
          files: [DropItemFile.fromData(_png, name: 'outside.png')],
          localPosition: const Offset(20, 20),
          globalPosition: const Offset(20, 150),
        ),
      );
      await tester.pump();
      expect(container.read(translateControllerProvider).imageEntries, isEmpty);
      await hoverInput(tester);
      await drop(tester, [
        XFile.fromData(_png, name: 'inside.png', path: 'inside.png'),
      ]);
      final st = container.read(translateControllerProvider);
      expect(st.imageEntries, hasLength(1));
      expect(
        cardOrderOf(st.imageEntries.single),
        greaterThan(cardOrderOf(st.entries[9])),
      );
      expect(isBlankCard(st.entries.last), isTrue);
      expect(find.byKey(ValueKey(st.imageEntries.single.id)), findsOneWidget);
    },
  );

  for (final screen in [
    const OcrScreen(),
    const TranslateScreen(),
    const DrawScreen(),
  ]) {
    testWidgets(
      '${screen.runtimeType} mixed drop gives one unsaved warning and ingests supported images',
      (tester) async {
        await pump(tester, screen);
        var warnings = 0;
        final subscription = container.listen(
          notificationToastSignalProvider,
          (_, _) => warnings++,
        );
        await drop(tester, [
          DropItemDirectory('/folder', []),
          DropItemFile.fromData(_png, name: 'a.pdf', path: 'a.pdf'),
          DropItemFile.fromData(_png, name: 'b.txt', path: 'b.txt'),
          DropItemFile.fromData(_png, name: 'inside.png', path: 'inside.png'),
        ]);
        subscription.close();
        expect(warnings, 1);
        expect(container.read(notificationServiceProvider), isEmpty);
        expect(find.text(en.fileDropImagesOnlyWarning), findsOneWidget);
        if (screen is OcrScreen) {
          expect(container.read(ocrToolControllerProvider).imageBytes, _png);
        }
        if (screen is TranslateScreen) {
          expect(
            container
                .read(translateControllerProvider)
                .imageEntries
                .single
                .attachmentId,
            isNotNull,
          );
        }
        if (screen is DrawScreen) {
          expect(
            container.read(drawControllerProvider).draft.references,
            hasLength(1),
          );
        }
      },
    );
  }

  for (final screen in <Widget>[const ChatScreen(), const WorkshopScreen()]) {
    testWidgets(
      'REG194 ${screen.runtimeType} warns about a dropped folder without saving',
      (tester) async {
        await pump(tester, screen);
        // macOS delivers a dragged Finder folder as a directory item.
        await drop(tester, [DropItemDirectory('/Users/me/Holiday photos', [])]);
        expect(container.read(notificationServiceProvider), isEmpty);
        expect(find.text(en.chatAttachmentLimit), findsOneWidget);
      },
    );
  }

  /// Neither vision nor documents; tools keep it the Workshop's helper.
  Future<void> useTextOnlyModel(WidgetTester tester) =>
      tester.runAsync(() async {
        await ProviderRepo(db).upsertModel(
          const ent.Model(
            id: 'm',
            providerId: 'p',
            apiName: 'model',
            displayName: 'Text only',
            caps: ent.ModelCapabilities(tools: true),
          ),
        );
        container.invalidate(providersControllerProvider);
        await container.read(providersControllerProvider.future);
      });

  for (final locale in const [Locale('en'), Locale('zh')]) {
    for (final screen in <Widget>[const ChatScreen(), const WorkshopScreen()]) {
      testWidgets(
        'CHAT-27.1 ${screen.runtimeType} names the missing capability before '
        'size for a dropped photo and document ($locale)',
        (tester) async {
          final l10n = locale.languageCode == 'zh' ? zh : en;
          await useTextOnlyModel(tester);
          await pump(tester, screen, locale: locale);
          // Both are over their size limits and throw if read: the missing
          // capability is reported first, as one catalog sentence.
          await drop(tester, [_LargeFile('oversized.png', 50 * 1024 * 1024)]);
          expect(find.text(l10n.chatNoVisionSupportRemedy), findsOneWidget);
          await drop(tester, [_LargeFile('oversized.pdf', 21 * 1024 * 1024)]);
          expect(find.text(l10n.chatNoDocumentSupportRemedy), findsOneWidget);
          expect(find.text(l10n.chatAttachmentLimit), findsNothing);
          expect(find.byType(PendingAttachmentThumb), findsNothing);
          expect(find.text('oversized.pdf'), findsNothing);
          expect(container.read(notificationServiceProvider), isEmpty);
        },
      );
    }
  }

  /// Documents but no video; tools keep it the Workshop's helper.
  Future<void> useDocumentsOnlyModel(WidgetTester tester) =>
      tester.runAsync(() async {
        await ProviderRepo(db).upsertModel(
          const ent.Model(
            id: 'm',
            providerId: 'p',
            apiName: 'model',
            displayName: 'Documents only',
            caps: ent.ModelCapabilities(documents: true, tools: true),
          ),
        );
        container.invalidate(providersControllerProvider);
        await container.read(providersControllerProvider.future);
      });

  for (final locale in const [Locale('en'), Locale('zh')]) {
    for (final screen in <Widget>[const ChatScreen(), const WorkshopScreen()]) {
      testWidgets(
        'CHAT-27.1 ${screen.runtimeType} names missing video support for a '
        'dropped video on a documents-only model ($locale)',
        (tester) async {
          final l10n = locale.languageCode == 'zh' ? zh : en;
          await useDocumentsOnlyModel(tester);
          await pump(tester, screen, locale: locale);
          // Within the size limit and throws if read: only the missing video
          // support refuses it, as one catalog sentence.
          await drop(tester, [_LargeFile('clip.mp4', 1024)]);
          expect(find.text(l10n.chatNoVideoSupportRemedy), findsOneWidget);
          expect(find.text(l10n.chatAttachmentLimit), findsNothing);
          expect(find.text('clip.mp4'), findsNothing);
          expect(container.read(notificationServiceProvider), isEmpty);
        },
      );
    }
  }

  for (final screen in <Widget>[const ChatScreen(), const WorkshopScreen()]) {
    testWidgets(
      'CHAT-27.1 ${screen.runtimeType} names missing video support for a '
      'picked video on a documents-only model',
      (tester) async {
        final original = FileSelectorPlatform.instance;
        FileSelectorPlatform.instance = _Picker([_LargeFile('clip.mp4', 1024)]);
        addTearDown(() => FileSelectorPlatform.instance = original);
        await useDocumentsOnlyModel(tester);
        await pump(tester, screen);
        // Chat and the Workshop keep File behind +.
        await tester.tap(findTooltip(en.chatAddAttachment));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.runAsync(() async {
          await tester.tap(findTooltip(en.chatAttachFile));
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        await settleIngest(
          tester,
          until: () =>
              find.text(en.chatNoVideoSupportRemedy).evaluate().isNotEmpty,
        );
        expect(find.text(en.chatNoVideoSupportRemedy), findsOneWidget);
        expect(find.text(en.chatAttachmentLimit), findsNothing);
        expect(find.text('clip.mp4'), findsNothing);
        expect(container.read(notificationServiceProvider), isEmpty);
      },
    );
  }

  XFile textFile(String name, String text) => XFile.fromData(
    Uint8List.fromList(utf8.encode(text)),
    name: name,
    path: name,
  );

  // REG-233.2: text files go to every model as text, so only PDFs and video
  // need document support.
  for (final screen in <Widget>[const ChatScreen(), const WorkshopScreen()]) {
    testWidgets(
      'REG-233.2 ${screen.runtimeType} stages dropped text files on a model '
      'without document support and refuses only the PDF',
      (tester) async {
        await useTextOnlyModel(tester);
        await pump(tester, screen);
        await drop(tester, [
          textFile('notes.md', 'notes'),
          _LargeFile('report.pdf', 1024),
          textFile('data.json', '{}'),
        ], until: () => find.text('data.json').evaluate().isNotEmpty);
        expect(find.text('notes.md'), findsOneWidget);
        expect(find.text('data.json'), findsOneWidget);
        expect(find.text('report.pdf'), findsNothing);
        expect(find.text(en.chatNoDocumentSupportRemedy), findsOneWidget);
        expect(container.read(notificationServiceProvider), isEmpty);
      },
    );

    testWidgets(
      'REG-233.2 ${screen.runtimeType} offers File on a model without '
      'document support and stages a picked text file',
      (tester) async {
        final original = FileSelectorPlatform.instance;
        FileSelectorPlatform.instance = _Picker([
          textFile('notes.txt', 'notes'),
        ]);
        addTearDown(() => FileSelectorPlatform.instance = original);
        await useTextOnlyModel(tester);
        await pump(tester, screen);
        await tester.tap(findTooltip(en.chatAddAttachment));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.runAsync(() async {
          await tester.tap(findTooltip(en.chatAttachFile));
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        await settleIngest(
          tester,
          until: () => find.text('notes.txt').evaluate().isNotEmpty,
        );
        expect(find.text('notes.txt'), findsOneWidget);
        expect(container.read(notificationServiceProvider), isEmpty);
      },
    );
  }

  // CHAT-56 line 1: Annotate's marked-up copy is saved a moment after Apply
  // (a JPEG made in an isolate), and the photo is on screen meanwhile, with
  // its remove button and Send.
  for (final screen in <Widget>[const ChatScreen(), const WorkshopScreen()]) {
    testWidgets(
      'CHAT-56.1 ${screen.runtimeType}: a photo removed, or the screen '
      'closed, before its marked-up copy is saved stays out of the box, '
      'and the copy is discarded',
      (tester) async {
        await pump(tester, screen);
        ChatInputBar bar() =>
            tester.widget<ChatInputBar>(find.byType(ChatInputBar));
        Future<String> stage() async {
          await drop(tester, [
            XFile.fromData(_png, name: 'a.png', path: 'a.png'),
          ], until: () => bar().pendingImages.length == 1);
          return bar().pendingImages.single;
        }

        final replace = bar().onReplaceImage;

        /// What the thumbnail calls once the copy of [old] is saved.
        Future<String> markedUp(String old) async {
          final copy = (await tester.runAsync(
            () => store.save(bytes: _png, mime: 'image/png'),
          ))!;
          await tester.runAsync(() async {
            final Object? done = (replace as Function)(old, copy);
            if (done is Future) await done;
          });
          await tester.pump();
          return copy;
        }

        final photo = await stage();
        await tester.tap(findTooltip(en.removeImageNumbered(1)));
        await tester.pump();
        final removed = await markedUp(photo);
        expect(find.byType(PendingAttachmentThumb), findsNothing);
        expect(await tester.runAsync(() => store.metadata(removed)), isNull);

        // Still in the box when the screen closes.
        final pending = await stage();
        await tester.pumpWidget(const SizedBox());
        final closed = await markedUp(pending);
        expect(tester.takeException(), isNull);
        expect(await tester.runAsync(() => store.metadata(closed)), isNull);
      },
    );
  }

  /// Puts [screen] mid-reply: Chat through its state, the Workshop through a
  /// send whose reply never finishes.
  Future<void> startReply(WidgetTester tester, Widget screen) async {
    if (screen is ChatScreen) {
      (container.read(chatControllerProvider.notifier) as _Chat).reply();
    } else {
      await tester.enterText(find.byType(TextField), 'Question');
      await tester.pump();
      await tester.runAsync(() async {
        await tester.tap(findTooltip(en.actionSend));
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (findTooltip(en.actionSend).evaluate().isNotEmpty &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
        }
      });
    }
    // The Stop glyph spins while replying, so the screen never settles.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(findTooltip(en.actionSend), findsNothing);
  }

  for (final screen in <Widget>[const ChatScreen(), const WorkshopScreen()]) {
    testWidgets(
      'CHAT-28.1 ${screen.runtimeType} attaches and takes drops during a reply',
      (tester) async {
        final original = FileSelectorPlatform.instance;
        FileSelectorPlatform.instance = _Picker([
          XFile.fromData(
            Uint8List.fromList(utf8.encode('notes')),
            name: 'notes.md',
            path: 'notes.md',
          ),
        ]);
        addTearDown(() => FileSelectorPlatform.instance = original);
        await pump(tester, screen);
        await startReply(tester, screen);
        // Chat and the Workshop keep File behind +.
        await tester.tap(findTooltip(en.chatAddAttachment));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.runAsync(() async {
          await tester.tap(findTooltip(en.chatAttachFile));
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        await settleIngest(
          tester,
          until: () => find.text('notes.md').evaluate().isNotEmpty,
        );
        expect(find.text('notes.md'), findsOneWidget);
        await drop(
          tester,
          [XFile.fromData(_png, name: 'photo.png', path: 'photo.png')],
          until: () =>
              find.byType(PendingAttachmentThumb).evaluate().isNotEmpty,
        );
        expect(find.byType(PendingAttachmentThumb), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
      },
    );
  }

  // AGT-31.1: a picker that fails or a picked file that can't be read is
  // reported as an error, as Chat reports it, wherever it was picked.
  for (final screen in <Widget>[const ChatScreen(), const WorkshopScreen()]) {
    for (final option in ['Photo', 'File']) {
      for (final picker in [true, false]) {
        testWidgets(
          'AGT-31.1 ${screen.runtimeType} reports a $option pick whose '
          '${picker ? 'picker fails' : 'file cannot be read'}',
          (tester) async {
            final original = FileSelectorPlatform.instance;
            FileSelectorPlatform.instance = picker
                ? _FailingPicker()
                : _Picker([
                    _UnreadableFile(
                      option == 'Photo' ? 'unreadable.png' : 'unreadable.pdf',
                    ),
                  ]);
            addTearDown(() => FileSelectorPlatform.instance = original);
            await pump(tester, screen);
            // Chat and the Workshop keep the options behind +.
            await tester.tap(findTooltip(en.chatAddAttachment));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 300));
            await tester.runAsync(() async {
              await tester.tap(
                findTooltip(
                  option == 'Photo' ? en.chatAttachPhoto : en.chatAttachFile,
                ),
              );
              await Future<void>.delayed(const Duration(milliseconds: 100));
            });
            await settleIngest(
              tester,
              until: () =>
                  container.read(notificationServiceProvider).isNotEmpty,
            );
            expect(
              container.read(notificationServiceProvider).single.level,
              NotificationLevel.error,
            );
          },
        );
      }
    }
  }

  /// Answers the image picker's channel with [answer], opens [screen] in
  /// [locale] and taps its Camera option (behind + in Chat and the Workshop).
  Future<void> useCamera(
    WidgetTester tester,
    Widget screen,
    Future<Object?> Function() answer, {
    Locale locale = const Locale('en'),
  }) async {
    const channel = MethodChannel('plugins.flutter.io/image_picker');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) => answer());
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final l10n = locale.languageCode == 'zh' ? zh : en;
    await pump(tester, screen, locale: locale);
    await tester.tap(findTooltip(l10n.chatAddAttachment));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.runAsync(() async {
      await tester.tap(findTooltip(l10n.chatAttachCamera));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
  }

  // CHAT-31.2: the Camera option (phones only) reports a failed capture or a
  // photo that can't be read as Chat's other options and the Workshop's
  // Camera do.
  for (final screen in <Widget>[const ChatScreen(), const WorkshopScreen()]) {
    for (final picker in [true, false]) {
      flutter_test.testWidgets(
        'CHAT-31.2 ${screen.runtimeType} reports a Camera capture whose '
        '${picker ? 'camera fails' : 'photo cannot be read'}',
        (tester) async {
          await useCamera(tester, screen, () async {
            if (picker) throw PlatformException(code: 'no_available_camera');
            return '${dir.path}/missing.jpg';
          });
          await settleIngest(
            tester,
            until: () => container.read(notificationServiceProvider).isNotEmpty,
          );
          expect(
            container.read(notificationServiceProvider).single.level,
            NotificationLevel.error,
          );
        },
        variant: TargetPlatformVariant.only(TargetPlatform.android),
      );
    }

    // XC-45.8: a camera the system refused says how to allow it, as OCR's
    // and Translate's do, as a warning that isn't saved.
    for (final locale in const [Locale('en'), Locale('zh')]) {
      flutter_test.testWidgets(
        'XC-45.8 ${screen.runtimeType} says how to allow a refused camera '
        '($locale)',
        (tester) async {
          final denied = (locale.languageCode == 'zh' ? zh : en)
              .translateImagePermissionDenied;
          await useCamera(
            tester,
            screen,
            () async => throw PlatformException(code: 'camera_access_denied'),
            locale: locale,
          );
          await settleIngest(
            tester,
            until: () => find.text(denied).evaluate().isNotEmpty,
          );
          expect(find.text(denied), findsOneWidget);
          expect(container.read(notificationServiceProvider), isEmpty);
        },
        variant: TargetPlatformVariant.only(TargetPlatform.android),
      );
    }
  }

  testWidgets('CHAT-28.1 Chat without a model takes no drop', (tester) async {
    await tester.runAsync(() async {
      await ProviderRepo(db).deleteModel('m');
      container.invalidate(providersControllerProvider);
      await container.read(providersControllerProvider.future);
    });
    (container.read(chatControllerProvider.notifier) as _Chat).clearModel();
    await pump(tester, const ChatScreen());
    expect(container.read(chatControllerProvider).modelRef, isNull);
    final target = find.byType(FileDropTarget);
    expect(tester.widget<FileDropTarget>(target).enabled, isFalse);
    final plugin = tester.widget<DropTarget>(
      find.descendant(of: target, matching: find.byType(DropTarget)),
    );
    expect(plugin.enable, isFalse);
    final rect = tester.getRect(target);
    plugin.onDragEntered!(
      DropEventDetails(
        localPosition: rect.size.center(Offset.zero),
        globalPosition: rect.center,
      ),
    );
    await tester.pump();
    expect(find.text(en.fileDropAttachmentsHint), findsNothing);
    plugin.onDragDone!(
      DropDoneDetails(
        files: [DropItemFile.fromData(_png, name: 'a.png', path: 'a.png')],
        localPosition: rect.size.center(Offset.zero),
        globalPosition: rect.center,
      ),
    );
    await settleIngest(tester);
    final composer = tester.widget<ChatInputBar>(find.byType(ChatInputBar));
    expect(composer.pendingImages, isEmpty);
    expect(find.text(en.chatNoVisionSupportRemedy), findsNothing);
    expect(find.text(en.chatAttachmentLimit), findsNothing);
  });

  testWidgets(
    'attached photo on text-only Chat also names vision before reading',
    (tester) async {
      final original = FileSelectorPlatform.instance;
      FileSelectorPlatform.instance = _PhotoPicker();
      addTearDown(() => FileSelectorPlatform.instance = original);
      await tester.runAsync(() async {
        await ProviderRepo(db).upsertModel(
          const ent.Model(
            id: 'm',
            providerId: 'p',
            apiName: 'model',
            displayName: 'Text only',
          ),
        );
        container.invalidate(providersControllerProvider);
        await container.read(providersControllerProvider.future);
      });
      await pump(tester, const ChatScreen());
      await tester.runAsync(() async {
        tester.widget<ChatInputBar>(find.byType(ChatInputBar)).onAttach();
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      expect(find.text(en.chatNoVisionSupportRemedy), findsOneWidget);
      expect(find.text(en.chatAttachmentLimit), findsNothing);
      expect(
        tester.widget<ChatInputBar>(find.byType(ChatInputBar)).pendingImages,
        isEmpty,
      );
    },
  );

  for (final screen in [
    const OcrScreen(),
    const TranslateScreen(),
    const DrawScreen(),
  ]) {
    testWidgets(
      '${screen.runtimeType} keeps genuine drop read failures as saved errors',
      (tester) async {
        await pump(tester, screen);
        await drop(tester, [_UnreadableFile()]);
        expect(
          container.read(notificationServiceProvider).single.level,
          NotificationLevel.error,
        );
        expect(find.text(en.fileDropImagesOnlyWarning), findsNothing);
      },
    );
  }

  testWidgets('Chinese image-only drop warning is localized and unsaved', (
    tester,
  ) async {
    await pump(tester, const OcrScreen());
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const OcrScreen(),
        locale: const Locale('zh'),
      ),
    );
    await tester.pumpAndSettle();
    await drop(tester, [
      DropItemDirectory('/folder', []),
      DropItemFile.fromData(_png, name: 'a.pdf', path: 'a.pdf'),
    ]);
    expect(find.text('只能拖入图片。已忽略不支持的文件和文件夹。'), findsOneWidget);
    expect(container.read(notificationServiceProvider), isEmpty);
  });

  testWidgets(
    'plugin seam delivers XFiles and hover never changes target size',
    (tester) async {
      final received = Completer<List<XFile>>();
      await pump(
        tester,
        Scaffold(
          body: SizedBox(
            width: 300,
            height: 150,
            child: FileDropTarget(
              hint: en.fileDropImageHint,
              onFiles: (files) async => received.complete(files),
              onError: (error, _) => fail('$error'),
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );
      final size = tester.getSize(find.byType(FileDropTarget));
      final plugin = tester.widget<DropTarget>(find.byType(DropTarget));
      plugin.onDragEntered!(
        DropEventDetails(
          localPosition: Offset.zero,
          globalPosition: Offset.zero,
        ),
      );
      await tester.pump();
      expect(find.text(en.fileDropImageHint), findsOneWidget);
      expect(tester.getSize(find.byType(FileDropTarget)), size);
      plugin.onDragDone!(
        DropDoneDetails(
          files: [
            DropItemFile.fromData(_png, name: 'drop.png', path: 'drop.png'),
          ],
          localPosition: Offset.zero,
          globalPosition: Offset.zero,
        ),
      );
      expect((await received.future).single.name, 'drop.png');
      await tester.pump();
      expect(find.text(en.fileDropImageHint), findsNothing);
      expect(tester.getSize(find.byType(FileDropTarget)), size);
    },
  );

  testWidgets('macOS security scope is released after attachment import', (
    tester,
  ) async {
    final calls = <String>[];
    final done = Completer<void>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('desktop_drop'), (
          call,
        ) async {
          calls.add(call.method);
          if (call.method == 'stopAccessingSecurityScopedResource') {
            done.complete();
          }
          return true;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('desktop_drop'), null),
    );
    await pump(
      tester,
      Scaffold(
        body: FileDropTarget(
          hint: en.fileDropImageHint,
          onFiles: (_) async => calls.add('import'),
          onError: (error, _) => fail('$error'),
          child: const SizedBox.expand(),
        ),
      ),
    );
    tester.widget<DropTarget>(find.byType(DropTarget)).onDragDone!(
      DropDoneDetails(
        files: [
          DropItemFile(
            '/image.png',
            extraAppleBookmark: Uint8List.fromList([1]),
          ),
        ],
        localPosition: Offset.zero,
        globalPosition: Offset.zero,
      ),
    );
    await done.future;
    expect(calls, [
      'startAccessingSecurityScopedResource',
      'import',
      'stopAccessingSecurityScopedResource',
    ]);
    await tester.pump();
  });

  testWidgets('unready image pickers disable OS drops', (tester) async {
    container.updateOverrides([
      appDatabaseProvider.overrideWithValue(db),
      attachmentStoreProvider.overrideWithValue(store),
      chatControllerProvider.overrideWith(_Chat.new),
      llmServiceProvider.overrideWithValue(_ReplyingLlm()),
      ocrToolControllerProvider.overrideWith(_Ocr.new),
      translateControllerProvider.overrideWith(_Translate.new),
      drawControllerProvider.overrideWith(_Draw.new),
      ocrReadinessProvider.overrideWithValue(
        const AsyncData(ModelReadinessState.missing()),
      ),
      ocrServiceProvider.overrideWithValue(
        OcrService(resolveModel: () async => null),
      ),
    ]);
    await pump(tester, const OcrScreen());
    expect(tester.widget<DropTarget>(find.byType(DropTarget)).enable, isFalse);
    await pump(tester, const TranslateScreen());
    expect(
      tester
          .widgetList<DropTarget>(find.byType(DropTarget))
          .every((target) => !target.enable),
      isTrue,
    );
  });

  testWidgets('a route covering a target disables drop delivery', (
    tester,
  ) async {
    var imports = 0;
    await pump(
      tester,
      Scaffold(
        body: FileDropTarget(
          hint: en.fileDropImageHint,
          onFiles: (_) async => imports++,
          onError: (error, _) => fail('$error'),
          child: const SizedBox.expand(),
        ),
      ),
    );
    final context = tester.element(find.byType(FileDropTarget));
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Covering route')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final plugin = tester.widget<DropTarget>(
      find.byType(DropTarget, skipOffstage: false),
    );
    expect(plugin.enable, isFalse);
    plugin.onDragDone!(
      DropDoneDetails(
        files: [DropItemFile.fromData(_png, path: 'hidden.png')],
        localPosition: Offset.zero,
        globalPosition: Offset.zero,
      ),
    );
    await tester.pump();
    expect(imports, 0);
  });

  // XC-50.16: Draw's Camera and Photo say how to allow a refused camera or
  // photo library, as Chat's and the Workshop's do (XC-45.8),
  // as a warning that isn't saved; another failed capture stays an error.
  Future<void> useDrawPicker(
    WidgetTester tester,
    String option,
    Future<Object?> Function() answer,
    Locale locale,
  ) async {
    const channel = MethodChannel('plugins.flutter.io/image_picker');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) => answer());
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final l10n = locale.languageCode == 'zh' ? zh : en;
    await pump(tester, const DrawScreen(), locale: locale);
    await tester.tap(findTooltip(l10n.drawAddReference));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.runAsync(() async {
      await tester.tap(
        findTooltip(
          option == 'camera' ? l10n.chatAttachCamera : l10n.chatAttachPhoto,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
  }

  // On an iPhone, Draw's Photo is the runner's own picker, which needs no
  // photo library access, as Chat's (owner, 2026-11-27, DRAW-PHONE-ORIG A);
  // image_picker's refusals reach Draw's Photo where it still asks
  // image_picker, on Android, and OCR's and Translate's everywhere. The
  // photo cases run there; the camera's on an iPhone.
  TargetPlatformVariant phoneFor(String option) => TargetPlatformVariant.only(
    option == 'photo' ? TargetPlatform.android : TargetPlatform.iOS,
  );

  // On iOS, Screen Time or device management can restrict the camera or the
  // photo library: image_picker then sends *_access_restricted. Buddy says
  // what blocks it in a sentence of its own, not how to allow it (no
  // setting of Buddy's lifts it) and not "Something went wrong." (owner,
  // 2026-11-26, "Camera blocked wording" B).
  for (final (option, code) in const [
    ('camera', 'camera_access_denied'),
    ('photo', 'photo_access_denied'),
  ]) {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      flutter_test.testWidgets(
        'XC-50.16 DrawScreen says how to allow a refused $option ($locale)',
        (tester) async {
          final denied = (locale.languageCode == 'zh' ? zh : en)
              .translateImagePermissionDenied;
          await useDrawPicker(
            tester,
            option,
            () async => throw PlatformException(code: code),
            locale,
          );
          await settleIngest(
            tester,
            until: () =>
                find.text(denied).evaluate().isNotEmpty ||
                container.read(notificationServiceProvider).isNotEmpty,
          );
          expect(find.text(denied), findsOneWidget);
          expect(container.read(notificationServiceProvider), isEmpty);
        },
        variant: phoneFor(option),
      );
    }
  }

  for (final (option, code, english, chinese) in const [
    (
      'camera',
      'camera_access_restricted',
      'The camera is blocked on this device by Screen Time or device '
          'management.',
      '此设备的相机已被屏幕使用时间或设备管理限制。',
    ),
    (
      'photo',
      'photo_access_restricted',
      'The photo library is blocked on this device by Screen Time or device '
          'management.',
      '此设备的照片图库已被屏幕使用时间或设备管理限制。',
    ),
  ]) {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      flutter_test.testWidgets(
        'DrawScreen says Screen Time or device management blocks the $option '
        '($locale)',
        (tester) async {
          final zhLocale = locale.languageCode == 'zh';
          final blocked = zhLocale ? chinese : english;
          await useDrawPicker(
            tester,
            option,
            () async => throw PlatformException(code: code),
            locale,
          );
          await settleIngest(
            tester,
            until: () =>
                find.text(blocked).evaluate().isNotEmpty ||
                container.read(notificationServiceProvider).isNotEmpty,
          );
          expect(find.text(blocked), findsOneWidget);
          expect(
            find.text((zhLocale ? zh : en).translateImagePermissionDenied),
            findsNothing,
          );
          // A passing warning, not a saved error, and nothing to tap.
          expect(container.read(notificationServiceProvider), isEmpty);
          expect(
            find.descendant(
              of: find
                  .ancestor(
                    of: find.text(blocked),
                    matching: find.byType(Material),
                  )
                  .first,
              matching: find.byType(FilledButton),
            ),
            findsNothing,
          );
        },
        variant: phoneFor(option),
      );
    }
  }

  flutter_test.testWidgets(
    'XC-50.16 DrawScreen keeps a failed camera capture a saved error',
    (tester) async {
      await useDrawPicker(
        tester,
        'camera',
        () async => throw PlatformException(code: 'no_available_camera'),
        const Locale('en'),
      );
      await settleIngest(
        tester,
        until: () => container.read(notificationServiceProvider).isNotEmpty,
      );
      expect(
        container.read(notificationServiceProvider).single.level,
        NotificationLevel.error,
      );
      expect(find.text(en.translateImagePermissionDenied), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );
}
