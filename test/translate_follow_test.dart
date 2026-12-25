import 'dart:async';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/attachments/image_dimensions.dart';
import 'package:buddy/data/db/database.dart' hide Agent;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_image_card.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

Uint8List _png(int width, int height) => Uint8List.fromList(
  img.encodePng(
    img.Image(width: width, height: height)..clear(img.ColorRgb8(40, 90, 160)),
  ),
);

/// Attachments held in memory.
class _Store extends AttachmentStore {
  _Store(super.db);
  final images = <String, Uint8List>{};
  var _saves = 0;

  @override
  Future<String> save({
    required Uint8List bytes,
    required String mime,
    int? width,
    int? height,
  }) async {
    final id = 'image-${_saves++}';
    images[id] = bytes;
    return id;
  }

  @override
  Future<void> discardIfUnreferenced(String id) async => images.remove(id);

  @override
  Future<Uint8List?> bytesOf(String id) => SynchronousFuture(images[id]);

  @override
  Future<ImageSize?> dimensionsOf(String id) {
    final bytes = images[id];
    return SynchronousFuture(bytes == null ? null : imageDimensions(bytes));
  }

  @override
  Future<Attachment?> metadata(String id) => SynchronousFuture(
    images[id] == null
        ? null
        : Attachment(
            id: id,
            path: '',
            mime: 'image/png',
            bytes: images[id]!.length,
            refCount: 1,
            createdAt: 0,
          ),
  );
}

/// Each picture translated until its own [finish], as a slow model would;
/// [grow] makes a card taller while it is translated.
class _Stepped extends TranslateController {
  final finishes = <String, Completer<void>>{};

  @override
  TranslateState build() => TranslateState(
    entries: [
      for (var i = 0; i < 12; i++)
        TranslationEntry(id: 'text-$i', source: 'Card $i', order: i * 10.0),
    ],
    imageEntries: const [],
  );

  void _change(String id, ImageEntry Function(ImageEntry entry) change) =>
      state = state.copyWith(
        imageEntries: [
          for (final entry in state.imageEntries)
            entry.id == id ? change(entry) : entry,
        ],
      );

  @override
  Future<void> setImage(String entryId, String attachmentId) async {
    _change(
      entryId,
      (e) =>
          e.copyWith(attachmentId: attachmentId, phase: TranslatePhase.working),
    );
    await (finishes[entryId] = Completer<void>()).future;
    _change(entryId, (e) => e.copyWith(phase: TranslatePhase.done));
  }

  void finish(int index) => finishes[state.imageEntries[index].id]!.complete();

  void grow(int index) => _change(
    state.imageEntries[index].id,
    (e) => e.copyWith(
      error: List.filled(5, 'A line of warning over the picture').join('\n'),
    ),
  );
}

/// Translates a text card at once.
class _Llm implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    yield const TextDelta('Hola desde OCR');
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState(modelRef: 'p/m');
}

class _Files extends FileSelectorPlatform {
  _Files(this.picked);
  final List<Uint8List> picked;
  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => [
    for (final (index, bytes) in picked.indexed)
      XFile.fromData(bytes, name: 'picked-$index.png'),
  ];
}

/// Owner, 2026-11-24: a picture added to Translate has the list scrolled to
/// its card, kept there while it is translated (its height changing as
/// results arrive), until the user scrolls the list; the next picture is
/// followed again. Several added at once are followed in turn.
void main() {
  late AppDatabase db;
  late _Store store;
  late ProviderContainer container;
  late AppLocalizations en;

  setUpAll(() async {
    en = await AppLocalizations.delegate.load(const Locale('en'));
  });

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    store = _Store(db);
    final picker = FileSelectorPlatform.instance;
    addTearDown(() => FileSelectorPlatform.instance = picker);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(store),
        translateControllerProvider.overrideWith(_Stepped.new),
        chatControllerProvider.overrideWith(_Chat.new),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
        ocrServiceProvider.overrideWithValue(
          OcrService(resolveModel: () async => null),
        ),
        llmServiceProvider.overrideWithValue(_Llm()),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  _Stepped controller() =>
      container.read(translateControllerProvider.notifier) as _Stepped;

  Future<void> pump(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(container, const TranslateScreen()),
    );
    await tester.pump();
  }

  /// Frames, with real time for the pictures to save and decode.
  Future<void> frames(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> pick(WidgetTester tester, List<Uint8List> pictures) async {
    FileSelectorPlatform.instance = _Files(pictures);
    final choose = findTooltip(en.ocrActionChooseImage).hitTestable();
    await tester.tap(choose.first);
    await frames(tester);
  }

  ScrollPosition position(WidgetTester tester) => tester
      .state<ScrollableState>(
        find
            .descendant(
              of: find.byType(ReorderableListView),
              matching: find.byType(Scrollable),
            )
            .first,
      )
      .position;

  Rect cardRect(WidgetTester tester, int index) {
    final id = controller().state.imageEntries[index].id;
    return tester.getRect(
      find.byWidgetPredicate(
        (widget) => widget is TranslateImageCard && widget.entry.id == id,
      ),
    );
  }

  void expectWhole(WidgetTester tester, int index) {
    final card = cardRect(tester, index);
    final list = tester.getRect(find.byType(ReorderableListView));
    expect(card.top, greaterThanOrEqualTo(list.top - 0.5), reason: '$index');
    expect(card.bottom, lessThanOrEqualTo(list.bottom + 0.5), reason: '$index');
  }

  Future<void> unmount(WidgetTester tester) async {
    for (final done in controller().finishes.values) {
      if (!done.isCompleted) done.complete();
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  testWidgets(
    'a picture added is kept whole in view while it is translated, as its '
    'card grows',
    (tester) async {
      await pump(tester, const Size(1200, 800));
      await pick(tester, [_png(400, 300)]);
      expectWhole(tester, 0);
      final before = position(tester).pixels;

      controller().grow(0);
      await frames(tester);
      // Taller, it is kept whole: the list moved with it.
      expectWhole(tester, 0);
      expect(position(tester).pixels, greaterThan(before));

      controller().finish(0);
      await frames(tester);
      expectWhole(tester, 0);
      await unmount(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'a scroll by the user ends the follow; the next picture is followed '
    'again',
    (tester) async {
      await pump(tester, const Size(1200, 800));
      await pick(tester, [_png(400, 300)]);
      expectWhole(tester, 0);

      final mouse = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(
        mouse.hover(tester.getCenter(find.byType(ReorderableListView))),
      );
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, -500)));
      await tester.pump();
      final left = position(tester).pixels;
      controller().grow(0);
      await frames(tester);
      expect(position(tester).pixels, left);
      controller().finish(0);
      await frames(tester);
      expect(position(tester).pixels, left);

      await pick(tester, [_png(400, 300)]);
      expect(controller().state.imageEntries, hasLength(2));
      expectWhole(tester, 1);
      await unmount(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'several pictures added at once: the first still being translated is '
    'followed, then the next',
    (tester) async {
      // Each card about the list's height: one in view at a time.
      await pump(tester, const Size(1000, 600));
      await pick(tester, [_png(400, 200), _png(400, 200), _png(400, 200)]);
      expect(controller().state.imageEntries, hasLength(3));
      expectWhole(tester, 0);

      controller().finish(0);
      await frames(tester);
      expectWhole(tester, 1);

      controller().finish(1);
      await frames(tester);
      expectWhole(tester, 2);

      // All done: the follow ends where it is.
      controller().finish(2);
      await frames(tester);
      expectWhole(tester, 2);
      await unmount(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );
  // TR-41 line 1: a Stop leaves a picture with no earlier translation idle,
  // as a new card waits idle for its run; the follow stayed on it.
  testWidgets(
    'Stop on the picture followed: the follow goes on to the next one being '
    'translated',
    (tester) async {
      await pump(tester, const Size(1000, 600));
      await pick(tester, [_png(400, 200), _png(400, 200), _png(400, 200)]);
      expect(controller().state.imageEntries, hasLength(3));
      expectWhole(tester, 0);

      final first = controller().state.imageEntries[0].id;
      await tester.tap(
        find.descendant(
          of: find.byWidgetPredicate(
            (widget) =>
                widget is TranslateImageCard && widget.entry.id == first,
          ),
          matching: find.byType(CircleStopButton),
        ),
      );
      await frames(tester);
      expect(controller().state.imageEntries[0].phase, TranslatePhase.idle);
      expectWhole(tester, 1);
      await unmount(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );
}
