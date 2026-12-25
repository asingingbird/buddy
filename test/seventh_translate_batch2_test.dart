import 'dart:async';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/attachments/image_dimensions.dart';
import 'package:buddy/data/db/database.dart' hide Agent;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/draw/draw_thumbnail.dart';
import 'package:buddy/features/draw/image_viewer_page.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/translate/translate_card_bars.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_image_viewer.dart';
import 'package:buddy/features/translate/translate_missing_image_notice.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/widgets/app_text_area.dart';
import 'package:buddy/ui/widgets/image_viewer_button.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/list_search.dart';
import 'support/ocr_tool_state.dart';
import 'support/tooltip_finder.dart';

Uint8List _png(int width, int height) => Uint8List.fromList(
  img.encodePng(
    img.Image(width: width, height: height)..clear(img.ColorRgb8(40, 90, 160)),
  ),
);

/// Attachments held in memory. [shapes] false stands in for rows saved
/// without dimensions whose header can't be read: the card never learns the
/// image's shape.
class _Store extends AttachmentStore {
  _Store(super.db);
  final images = <String, Uint8List>{};
  bool shapes = true;

  @override
  Future<String> save({
    required Uint8List bytes,
    required String mime,
    int? width,
    int? height,
  }) async {
    final id = 'image-${images.length}';
    images[id] = bytes;
    return id;
  }

  @override
  Future<Uint8List?> bytesOf(String id) => SynchronousFuture(images[id]);

  @override
  Future<ImageSize?> dimensionsOf(String id) {
    final bytes = images[id];
    return SynchronousFuture(
      shapes && bytes != null ? imageDimensions(bytes) : null,
    );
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

class _Translate extends TranslateController {
  @override
  TranslateState build() => const TranslateState(imageEntries: []);

  @override
  Future<void> translateImage(String entryId) async {}
}

/// Holds an image's translation until [finish], as a slow model would.
class _HeldTranslation extends TranslateController {
  final finish = Completer<void>();

  @override
  TranslateState build() => TranslateState(
    entries: [
      for (var i = 0; i < 12; i++)
        TranslationEntry(id: 'text-$i', source: 'Card $i', order: i * 10.0),
    ],
    imageEntries: const [ImageEntry(id: 'new-image')],
  );

  @override
  Future<void> setImage(String entryId, String attachmentId) async {
    void update(TranslatePhase phase, int done) {
      state = state.copyWith(
        imageEntries: [
          for (final entry in state.imageEntries)
            if (entry.id == entryId)
              entry.copyWith(
                attachmentId: attachmentId,
                phase: phase,
                batchesDone: done,
                batchesTotal: 2,
              )
            else
              entry,
        ],
      );
    }

    update(TranslatePhase.working, 0);
    await finish.future;
    update(TranslatePhase.working, 1);
  }
}

class _Ocr extends OcrToolController {
  _Ocr(this.initial);
  final OcrToolState initial;
  @override
  OcrToolState build() => initial;
}

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState(modelRef: 'p/m');
}

class _Draw extends DrawController {
  _Draw(this.reference);
  final Uint8List reference;
  @override
  DrawState build() => DrawState(
    draft: DrawDraft(
      modelRef: 'p/m',
      references: [ReferenceImage(bytes: reference, mime: 'image/png')],
    ),
    capabilities: const ImageCapabilities(maxReferences: 2),
  );
}

class _Files extends FileSelectorPlatform {
  _Files(this.bytes);
  final Uint8List bytes;
  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => [XFile.fromData(bytes, name: 'picked.png')];
}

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
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  ProviderContainer containerWith({
    TranslateController Function()? translate,
    OcrToolState? ocr,
    Uint8List? drawReference,
  }) => container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      attachmentStoreProvider.overrideWithValue(store),
      translateControllerProvider.overrideWith(translate ?? _Translate.new),
      chatControllerProvider.overrideWith(_Chat.new),
      if (ocr != null) ocrToolControllerProvider.overrideWith(() => _Ocr(ocr)),
      if (drawReference != null)
        drawControllerProvider.overrideWith(() => _Draw(drawReference)),
      ocrReadinessProvider.overrideWithValue(
        const AsyncData(ModelReadinessState.ready()),
      ),
      ocrServiceProvider.overrideWithValue(
        OcrService(resolveModel: () async => null),
      ),
    ],
  );

  Future<void> pump(
    WidgetTester tester,
    Widget screen, {
    Size size = const Size(1200, 800),
    double dpr = 1,
  }) async {
    tester.view.physicalSize = size * dpr;
    tester.view.devicePixelRatio = dpr;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(l10nProviderHost(container, screen));
    await tester.pump();
  }

  /// Lets image bytes decode: codecs run outside the widget fake clock.
  Future<void> settleImages(
    WidgetTester tester, {
    bool Function()? until,
  }) async {
    for (var frame = 0; frame < 100; frame++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      if ((until?.call() ?? true) &&
          find.byType(CircularProgressIndicator).evaluate().isEmpty) {
        break;
      }
    }
  }

  ScrollPosition listPosition(WidgetTester tester) => tester
      .state<ScrollableState>(
        find
            .descendant(
              of: find.byType(ReorderableListView),
              matching: find.byType(Scrollable),
            )
            .first,
      )
      .position;

  /// Sends the desktop_drop plugin's own channel message, as a native drag
  /// over the window at [at] does.
  Future<void> nativeDrag(
    WidgetTester tester,
    String method, [
    Offset at = Offset.zero,
  ]) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'desktop_drop',
      const StandardMethodCodec().encodeMethodCall(
        MethodCall(method, [at.dx, at.dy]),
      ),
      (_) {},
    );
    await tester.pump();
  }

  /// Unmounts the screen while its controller is alive: leaving Translate
  /// settles its cards a microtask later.
  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  /// Runs a second of frames, so scroll animations play out.
  Future<void> frames(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  void seedTextCards() {
    final ctl = container.read(translateControllerProvider.notifier);
    ctl.state = ctl.state.copyWith(
      entries: [
        for (var i = 0; i < 10; i++)
          TranslationEntry(
            id: 'card-$i',
            source: 'Previous card $i',
            translation: '之前的卡片 $i',
            order: i.toDouble(),
          ),
        const TranslationEntry(id: 'blank'),
      ],
    );
  }

  Finder searchField() => find.descendant(
    of: find.byKey(const ValueKey('translate.search')),
    matching: find.byType(EditableText),
  );

  /// Types [text] into Search, opening it first from the top bar.
  Future<void> typeSearch(WidgetTester tester, String text) async {
    await openListSearch(tester);
    await tester.enterText(searchField(), text);
  }

  /// Search's text: empty when it is closed (a drop that clears it closes it).
  String searchText(WidgetTester tester) => searchField().evaluate().isEmpty
      ? ''
      : tester.widget<EditableText>(searchField()).controller.text;

  group('REG-188 + APP-15: a file drag over Translate', () {
    for (final searching in [false, true]) {
      testWidgets(
        'scrolls to the blank card and ${searching ? "keeps Search" : "highlights it"}',
        (tester) async {
          containerWith();
          seedTextCards();
          await pump(tester, const TranslateScreen());
          if (searching) {
            await typeSearch(tester, 'card 3');
            await tester.pump();
          }
          final position = listPosition(tester);
          expect(position.pixels, 0);
          final list = tester.getCenter(find.byType(ReorderableListView));
          await nativeDrag(tester, 'entered', list);
          await frames(tester);
          await nativeDrag(tester, 'updated', list);
          if (searching) {
            // Search stays as the user left it, with only its results above
            // the blank card (the TR-25.2 group drops on it).
            expect(searchText(tester), 'card 3');
            expect(find.text('Previous card 3'), findsOneWidget);
            expect(find.text('Previous card 4'), findsNothing);
          } else {
            expect(position.pixels, position.maxScrollExtent);
            expect(position.maxScrollExtent, greaterThan(0));
            final hint = find.text(en.fileDropImageHint);
            expect(hint, findsOneWidget);
            expect(
              tester
                  .getRect(find.byKey(const ValueKey('blank')))
                  .contains(tester.getCenter(hint)),
              isTrue,
            );
          }
          // No card was added, replaced or cleared.
          expect(
            container
                .read(translateControllerProvider)
                .entries
                .map((entry) => entry.id),
            [for (var i = 0; i < 10; i++) 'card-$i', 'blank'],
          );
          await nativeDrag(tester, 'exited', list);
          expect(find.text(en.fileDropImageHint), findsNothing);
          await unmount(tester);
        },
        variant: TargetPlatformVariant.only(TargetPlatform.linux),
      );
    }

    testWidgets('does nothing while a language menu covers Translate', (
      tester,
    ) async {
      containerWith();
      seedTextCards();
      await pump(tester, const TranslateScreen());
      await typeSearch(tester, 'card');
      await tester.pump();
      final position = listPosition(tester);
      await tester.tap(find.text(en.translateLangAuto).first);
      await tester.pumpAndSettle();
      final list = tester.getCenter(find.byType(ReorderableListView));
      await nativeDrag(tester, 'entered', list);
      await frames(tester);
      expect(position.pixels, 0);
      expect(searchText(tester), 'card');
      expect(find.text(en.fileDropImageHint), findsNothing);
      await nativeDrag(tester, 'exited', list);
      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('does nothing on Android, which offers no drops', (
      tester,
    ) async {
      containerWith();
      seedTextCards();
      await pump(tester, const TranslateScreen());
      await typeSearch(tester, 'card');
      await tester.pump();
      final position = listPosition(tester);
      final list = tester.getCenter(find.byType(ReorderableListView));
      // Any DropTarget left on the screen would take the plugin's events.
      await nativeDrag(tester, 'entered', list);
      await frames(tester);
      expect(position.pixels, 0);
      expect(searchText(tester), 'card');
      await nativeDrag(tester, 'exited', list);
      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  });

  group('TR-25.2: a file drag while Search has text', () {
    /// Drops [file] at [at] in GTK's order: the drag's leave comes first,
    /// and the drop follows frames later, once the source sent the file list.
    Future<void> linuxDrop(WidgetTester tester, File file, Offset at) async {
      await nativeDrag(tester, 'exited');
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'desktop_drop',
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('performOperation_linux', [
            file.uri.toString(),
            [at.dx, at.dy],
          ]),
        ),
        (_) {},
      );
      await tester.pump();
    }

    File photo() {
      final dir = Directory.systemTemp.createTempSync('tr25_2');
      addTearDown(() => dir.deleteSync(recursive: true));
      return File('${dir.path}/photo.png')..writeAsBytesSync(_png(64, 48));
    }

    Finder card(String id) => find.byKey(ValueKey(id));

    String search(WidgetTester tester) => searchText(tester);

    List<String> textCards() => [
      for (final entry in container.read(translateControllerProvider).entries)
        entry.id,
    ];

    testWidgets(
      'the drag lists the blank card under the results as the drop zone; a '
      'drop on it attaches the image and clears Search',
      (tester) async {
        containerWith();
        seedTextCards();
        await pump(tester, const TranslateScreen());
        await typeSearch(tester, 'card 3');
        await tester.pump();
        final file = photo();
        final list = tester.getCenter(find.byType(ReorderableListView));
        await nativeDrag(tester, 'entered', list);
        await frames(tester);
        expect(search(tester), 'card 3');
        expect(find.text('Previous card 4'), findsNothing);
        expect(card('blank'), findsOneWidget);
        expect(
          tester.getRect(card('blank')).top,
          greaterThanOrEqualTo(tester.getRect(card('card-3')).bottom),
        );
        final hint = find.text(en.fileDropImageHint);
        expect(hint, findsOneWidget);
        expect(
          tester.getRect(card('blank')).contains(tester.getCenter(hint)),
          isTrue,
        );
        final blank = tester.getCenter(card('blank'));
        await nativeDrag(tester, 'updated', blank);
        await linuxDrop(tester, file, blank);
        // The drop cleared Search, so every card is back.
        expect(search(tester), isEmpty);
        expect(find.text('Previous card 0'), findsOneWidget);
        await settleImages(
          tester,
          until: () => container
              .read(translateControllerProvider)
              .imageEntries
              .any((entry) => entry.attachmentId != null),
        );
        final st = container.read(translateControllerProvider);
        expect(st.imageEntries.single.attachmentId, 'image-0');
        expect(store.images['image-0'], file.readAsBytesSync());
        // The list followed the new card to the bottom.
        expect(card(st.imageEntries.single.id), findsOneWidget);
        // A new card: no text card was replaced or filled.
        expect(textCards(), [for (var i = 0; i < 10; i++) 'card-$i', 'blank']);
        expect(isBlankCard(st.entries.last), isTrue);
        await unmount(tester);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    /// Sends a native drop without waiting for the plugin to handle it, as
    /// the test holds that handling.
    void sendDrop(WidgetTester tester, String method, Object arguments) {
      unawaited(
        tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          'desktop_drop',
          const StandardMethodCodec().encodeMethodCall(
            MethodCall(method, arguments),
          ),
          (_) {},
        ),
      );
    }

    /// With Search on 'card 3', drags a file over the list and onto the
    /// blank card it lists, and returns where the card is.
    Future<Offset> hoverBlankCard(WidgetTester tester) async {
      containerWith();
      seedTextCards();
      await pump(tester, const TranslateScreen());
      await typeSearch(tester, 'card 3');
      await tester.pump();
      final list = tester.getCenter(find.byType(ReorderableListView));
      await nativeDrag(tester, 'entered', list);
      await frames(tester);
      final blank = tester.getCenter(card('blank'));
      await nativeDrag(tester, 'updated', blank);
      return blank;
    }

    /// The drop arrived after the hold's second: the card stayed, and the
    /// image is in.
    Future<void> expectDelivered(WidgetTester tester, File file) async {
      expect(search(tester), isEmpty);
      await settleImages(
        tester,
        until: () => container
            .read(translateControllerProvider)
            .imageEntries
            .any((entry) => entry.attachmentId != null),
      );
      final st = container.read(translateControllerProvider);
      expect(st.imageEntries.single.attachmentId, 'image-0');
      expect(store.images['image-0'], file.readAsBytesSync());
      expect(textCards(), [for (var i = 0; i < 10; i++) 'card-$i', 'blank']);
    }

    testWidgets(
      'a drop whose portal files resolve after the hold still attaches the '
      'image and clears Search',
      (tester) async {
        final resolve = DesktopDrop.instance.resolvePortalFiles;
        addTearDown(() => DesktopDrop.instance.resolvePortalFiles = resolve);
        final resolved = Completer<List<String>>();
        DesktopDrop.instance.resolvePortalFiles = (_) => resolved.future;
        final file = photo();
        final blank = await hoverBlankCard(tester);
        // GTK's leave, then the drop: a FileTransfer portal key (a Flatpak
        // source) that takes longer than the hold to resolve.
        await nativeDrag(tester, 'exited');
        sendDrop(tester, 'performOperation_portal', [
          'transfer-key',
          [blank.dx, blank.dy],
        ]);
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        expect(card('blank'), findsOneWidget);
        expect(search(tester), 'card 3');
        resolved.complete([file.path]);
        await tester.pump();
        await expectDelivered(tester, file);
        await unmount(tester);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWidgets(
      'a drop whose file access opens after the hold still attaches the '
      'image and clears Search',
      (tester) async {
        const channel = MethodChannel('desktop_drop');
        final access = Completer<bool>();
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(
          channel,
          (call) async => call.method == 'startAccessingSecurityScopedResource'
              ? access.future
              : true,
        );
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final file = photo();
        await hoverBlankCard(tester);
        // AppKit's drop of a file from outside the sandbox: the card opens
        // its security-scoped access before it reads the file.
        sendDrop(tester, 'performOperation_macos', [
          {
            'path': file.path,
            'apple-bookmark': Uint8List.fromList([1]),
            'isDirectory': false,
            'fromPromise': false,
          },
        ]);
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        expect(card('blank'), findsOneWidget);
        access.complete(true);
        await tester.pump();
        await expectDelivered(tester, file);
        await unmount(tester);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      'without a drag Search lists only its results, also after a drop on a '
      'result and after a drag that leaves',
      (tester) async {
        containerWith();
        seedTextCards();
        await pump(tester, const TranslateScreen());
        await typeSearch(tester, 'card 3');
        await tester.pump();
        void expectResultsOnly() {
          expect(search(tester), 'card 3');
          expect(card('card-3'), findsOneWidget);
          expect(card('blank'), findsNothing);
          expect(find.text(en.fileDropImageHint), findsNothing);
        }

        expectResultsOnly();
        final file = photo();
        final list = tester.getCenter(find.byType(ReorderableListView));
        // The result takes no drop, so Search stays and nothing is added.
        await nativeDrag(tester, 'entered', list);
        await frames(tester);
        expect(card('blank'), findsOneWidget);
        final result = tester.getCenter(card('card-3'));
        await nativeDrag(tester, 'updated', result);
        await linuxDrop(tester, file, result);
        await settleImages(tester);
        expect(
          container.read(translateControllerProvider).imageEntries,
          isEmpty,
        );
        // Once a drop could no longer arrive, the list is as it was.
        await tester.pump(const Duration(seconds: 1));
        await tester.pump();
        expectResultsOnly();
        await nativeDrag(tester, 'entered', list);
        await frames(tester);
        expect(card('blank'), findsOneWidget);
        await nativeDrag(tester, 'exited');
        await tester.pump(const Duration(seconds: 1));
        await tester.pump();
        expectResultsOnly();
        expect(textCards(), [for (var i = 0; i < 10; i++) 'card-$i', 'blank']);
        await unmount(tester);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );
  });

  void seedImageCard(String attachmentId, {String id = 'picture'}) {
    final ctl = container.read(translateControllerProvider.notifier);
    ctl.state = ctl.state.copyWith(
      entries: const [
        TranslationEntry(id: 'a', source: 'Alpha', order: 1000),
        TranslationEntry(id: 'blank'),
      ],
      imageEntries: [
        ImageEntry(
          id: id,
          attachmentId: attachmentId,
          order: 2000,
          phase: TranslatePhase.done,
          boxes: const [
            OcrBox(box: [0.1, 0.2, 0.6, 0.1], src: 'Source', tgt: 'Translated'),
          ],
        ),
      ],
    );
  }

  Finder inCard(String id, Finder finder) =>
      find.descendant(of: find.byKey(ValueKey(id)), matching: finder);

  group('REG-196.10: an image card always shows both panes', () {
    testWidgets(
      'a card whose file is gone keeps both panes, with a grip that moves it',
      (tester) async {
        containerWith();
        seedImageCard('gone');
        await pump(tester, const TranslateScreen());
        await settleImages(tester);
        final panes = inCard('picture', find.text(en.translateImageMissing));
        expect(panes, findsNWidgets(2));
        expect(
          inCard('picture', find.text(en.translateImageMissingDesc)),
          findsOneWidget,
        );
        final handle = inCard('picture', find.byType(TranslateDragHandle));
        expect(handle, findsOneWidget);
        final left = tester.getCenter(panes.first);
        final right = tester.getCenter(panes.last);
        final grip = tester.getCenter(handle);
        expect(left.dx, lessThan(grip.dx));
        expect(grip.dx, lessThan(right.dx));
        expect(left.dy, right.dy);

        // The grip lifts the card above the text card.
        final rise =
            tester.getCenter(find.byKey(const ValueKey('picture'))).dy -
            tester.getCenter(find.byKey(const ValueKey('a'))).dy;
        final gesture = await tester.startGesture(
          grip,
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump(const Duration(milliseconds: 30));
        for (var i = 1; i <= 12; i++) {
          await gesture.moveTo(grip - Offset(0, (rise + 40) * i / 12));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await gesture.up();
        await tester.pumpAndSettle();
        final st = container.read(translateControllerProvider);
        expect(
          cardOrderOf(st.imageEntries.single),
          lessThan(cardOrderOf(st.entries.first)),
        );
        await unmount(tester);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWidgets('an image no pane can decode says so in both panes', (
      tester,
    ) async {
      containerWith();
      store.images['broken'] = Uint8List.fromList(List.filled(64, 7));
      seedImageCard('broken');
      await pump(tester, const TranslateScreen());
      await settleImages(tester);
      await tester.pump();
      expect(
        inCard('picture', find.text(en.translateImageMissing)),
        findsNWidgets(2),
      );
      expect(inCard('picture', find.byType(TranslateDragHandle)), findsOne);
      // A pane that shows no image opens no viewer.
      expect(find.bySemanticsLabel(en.openOriginalImage), findsNothing);
      expect(find.bySemanticsLabel(en.openTranslatedImage), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await unmount(tester);
    });

    testWidgets('a pane that cannot show its image leaves the other showing', (
      tester,
    ) async {
      containerWith();
      store.images['photo'] = _png(120, 90);
      seedImageCard('photo');
      await pump(tester, const TranslateScreen());
      final overlayImage = find.descendant(
        of: find.byType(TranslateImageOverlay),
        matching: find.byType(RawImage),
      );
      await settleImages(
        tester,
        until: () => overlayImage.evaluate().isNotEmpty,
      );
      final source = tester.widget<Image>(
        inCard('picture', find.byType(Image)).first,
      );
      // The engine reports the source pane's decode error to its Image.
      source.errorBuilder!(
        tester.element(inCard('picture', find.byType(Image)).first),
        Exception('decode failed'),
        null,
      );
      await tester.pump();
      await tester.pump();
      expect(
        inCard('picture', find.text(en.translateImageMissing)),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel(en.openOriginalImage), findsNothing);
      expect(find.bySemanticsLabel(en.openTranslatedImage), findsOneWidget);
      expect(tester.widget<RawImage>(overlayImage).image, isNotNull);
      expect(
        tester
            .getCenter(inCard('picture', find.text(en.translateImageMissing)))
            .dx,
        lessThan(tester.getCenter(overlayImage).dx),
      );
      await unmount(tester);
    });

    /// The bottom edge of each "no longer available" line in the card, and
    /// the top of the card's delete row below the panes.
    void expectNoticesAboveDelete(WidgetTester tester) {
      final delete = tester.getRect(
        inCard('picture', find.byType(TranslateCardBottomBar)),
      );
      final texts = inCard('picture', find.text(en.translateImageMissing));
      expect(texts, findsWidgets);
      for (final text in texts.evaluate()) {
        expect(
          tester.getRect(find.byElementPredicate((e) => e == text)).bottom,
          lessThanOrEqualTo(delete.top),
        );
      }
    }

    for (final scale in [1.0, 2.0]) {
      testWidgets('REG-227: on a phone at text ×$scale, an image no pane can '
          'decode grows its card to the notices', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        containerWith();
        store.images['broken'] = Uint8List.fromList(List.filled(64, 7));
        seedImageCard('broken');
        await pump(tester, const TranslateScreen(), size: const Size(360, 640));
        await settleImages(tester);
        await tester.pump();
        expect(tester.takeException(), isNull);
        final panes = inCard('picture', find.byType(TranslateMissingImagePane));
        expect(panes, findsNWidgets(2));
        final left = tester.getRect(panes.first);
        final right = tester.getRect(panes.last);
        // As tall as the notice, past the 120 px image box, and both the same.
        expect(left.height, greaterThan(120));
        expect(right.top, left.top);
        expect(right.height, left.height);
        expect(inCard('picture', find.byType(TranslateDragHandle)), findsOne);
        expectNoticesAboveDelete(tester);
        await unmount(tester);
      });
    }

    testWidgets('REG-227: on a phone, a pane that cannot show its image grows '
        'the card while the other keeps its image box', (tester) async {
      containerWith();
      store.images['photo'] = _png(120, 90);
      seedImageCard('photo');
      await pump(tester, const TranslateScreen(), size: const Size(360, 640));
      final overlay = find.byType(TranslateImageOverlay);
      final overlayImage = find.descendant(
        of: overlay,
        matching: find.byType(RawImage),
      );
      await settleImages(
        tester,
        until: () => overlayImage.evaluate().isNotEmpty,
      );
      final imageBox = tester.getSize(overlay);
      final sourceImage = inCard('picture', find.byType(Image)).first;
      // The engine reports the source pane's decode error to its Image.
      tester.widget<Image>(sourceImage).errorBuilder!(
        tester.element(sourceImage),
        Exception('decode failed'),
        null,
      );
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      final notice = inCard('picture', find.byType(TranslateMissingImagePane));
      expect(notice, findsOneWidget);
      expect(tester.widget<RawImage>(overlayImage).image, isNotNull);
      expect(tester.getSize(overlay), imageBox);
      expect(tester.getSize(notice).height, greaterThan(imageBox.height));
      expect(
        tester.getCenter(overlay).dy,
        moreOrLessEquals(tester.getCenter(notice).dy),
      );
      expectNoticesAboveDelete(tester);
      await unmount(tester);
    });
  });

  group('REG-196.11: every Move a screen reader lists moves the card', () {
    /// The framework's Move container around card [id]: the card's own node,
    /// or the node just around it.
    SemanticsNode reorderNode(WidgetTester tester, String id) {
      final node = tester.getSemantics(find.byKey(ValueKey(id)));
      return node.getSemanticsData().hasAction(SemanticsAction.customAction)
          ? node
          : node.parent!;
    }

    Set<String?> moves(WidgetTester tester, String id) => {
      for (final action
          in reorderNode(
                tester,
                id,
              ).getSemanticsData().customSemanticsActionIds ??
              const <int>[])
        CustomSemanticsAction.getAction(action)?.label,
    };

    testWidgets('the card above the blank card offers only upward Moves', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      containerWith();
      final ctl = container.read(translateControllerProvider.notifier);
      ctl.state = ctl.state.copyWith(
        entries: const [
          TranslationEntry(id: 'a', source: 'Alpha', order: 1000),
          TranslationEntry(id: 'b', source: 'Beta', order: 2000),
          TranslationEntry(id: 'c', source: 'Gamma', order: 3000),
          TranslationEntry(id: 'blank'),
        ],
      );
      await pump(tester, const TranslateScreen(), size: const Size(1200, 1800));
      const all = {
        'Move to the start',
        'Move up',
        'Move down',
        'Move to the end',
      };
      expect(moves(tester, 'a'), {'Move down', 'Move to the end'});
      expect(moves(tester, 'b'), all);
      // The blank card stays last and offers no Moves at all.
      expect(moves(tester, 'blank'), isEmpty);
      expect(moves(tester, 'c'), {'Move to the start', 'Move up'});

      tester.semantics.customAction(
        find.semantics.byPredicate(
          (node) => node.id == reorderNode(tester, 'c').id,
        ),
        const CustomSemanticsAction(label: 'Move up'),
      );
      await tester.pump();
      List<String> listed() =>
          (ctl.state.entries.toList()
                ..sort((x, y) => cardOrderOf(x).compareTo(cardOrderOf(y))))
              .map((e) => e.id)
              .toList();
      expect(listed(), ['a', 'c', 'b', 'blank']);
      expect(moves(tester, 'c'), all);
      expect(moves(tester, 'b'), {'Move to the start', 'Move up'});

      // Rebuilding the list keeps the rule.
      await tester.enterText(
        find.descendant(
          of: find.byKey(const ValueKey('a')),
          matching: find.byType(EditableText),
        ),
        'Alpha!',
      );
      await tester.pump();
      expect(moves(tester, 'b'), {'Move to the start', 'Move up'});

      // A lone placed card has nowhere to go.
      ctl.state = ctl.state.copyWith(
        entries: const [
          TranslationEntry(id: 'a', source: 'Alpha', order: 1000),
          TranslationEntry(id: 'blank'),
        ],
      );
      await tester.pump();
      expect(moves(tester, 'a'), isEmpty);
      await unmount(tester);
      semantics.dispose();
    });
  });

  testWidgets(
    'REG-196.13: an image of unknown shape decodes within its pane box',
    (tester) async {
      containerWith();
      store
        ..shapes = false
        ..images['notice'] = _png(1080, 1920);
      seedImageCard('notice');
      await pump(tester, const TranslateScreen(), dpr: 2);
      final source = find.descendant(
        of: find.byKey(const ValueKey('translate.source.picture')),
        matching: find.byType(RawImage),
      );
      final overlay = find.descendant(
        of: find.byType(TranslateImageOverlay),
        matching: find.byType(RawImage),
      );
      await settleImages(
        tester,
        until: () =>
            source.evaluate().isNotEmpty &&
            tester.widget<RawImage>(source).image != null &&
            overlay.evaluate().isNotEmpty,
      );
      final box =
          tester.getSize(
            find.byKey(const ValueKey('translate.source.picture')),
          ) *
          2;
      for (final decoded in [
        tester.widget<RawImage>(source).image!,
        tester.widget<RawImage>(overlay).image!,
      ]) {
        expect(decoded.width, lessThanOrEqualTo(box.width));
        expect(decoded.height, lessThanOrEqualTo(box.height));
        // Fitted, not cropped or stretched: the notice keeps its shape.
        expect(decoded.width / decoded.height, closeTo(1080 / 1920, 0.01));
      }
      await unmount(tester);
    },
  );

  testWidgets(
    'TR-26: a keyboard scroll away from the bottom ends the image follow',
    (tester) async {
      final picker = FileSelectorPlatform.instance;
      FileSelectorPlatform.instance = _Files(_png(400, 300));
      addTearDown(() => FileSelectorPlatform.instance = picker);
      containerWith(translate: _HeldTranslation.new);
      final held =
          container.read(translateControllerProvider.notifier)
              as _HeldTranslation;
      await pump(tester, const TranslateScreen());
      final position = listPosition(tester);
      await tester.tap(findTooltip(en.ocrActionChooseImage).last);
      await frames(tester);
      await settleImages(tester);
      // Let the follow's settle window pass, as a user reading the card would.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1300)),
      );
      await frames(tester);
      expect(position.extentAfter, lessThan(1));

      // Page Up from a control in the list, through Flutter's ScrollAction.
      Focus.of(
        tester.element(
          find
              .descendant(
                of: findTooltip(en.actionDelete).last,
                matching: find.byType(Icon),
              )
              .first,
        ),
      ).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
      await frames(tester);
      expect(position.extentAfter, greaterThan(50));
      final browsing = position.pixels;

      held.finish.complete();
      await tester.pump();
      await frames(tester);
      expect(position.pixels, browsing);
      await unmount(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'TR-26: a wheel scroll during the image follow ends it where the wheel '
    'left the list',
    (tester) async {
      final picker = FileSelectorPlatform.instance;
      FileSelectorPlatform.instance = _Files(_png(400, 300));
      addTearDown(() => FileSelectorPlatform.instance = picker);
      containerWith(translate: _HeldTranslation.new);
      final held =
          container.read(translateControllerProvider.notifier)
              as _HeldTranslation;
      await pump(tester, const TranslateScreen());
      final position = listPosition(tester);
      expect(position.pixels, 0);
      await tester.tap(findTooltip(en.ocrActionChooseImage).last);
      // Partway through the follow's 250 ms scroll to the new card.
      for (var i = 0; i < 60 && position.pixels == 0; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pump(const Duration(milliseconds: 32));
      expect(position.isScrollingNotifier.value, isTrue);
      expect(position.extentAfter, greaterThan(250));

      final mouse = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(
        mouse.hover(tester.getCenter(find.byType(ReorderableListView))),
      );
      final wheeled = position.pixels - 200;
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, -200)));
      await tester.pump();
      expect(position.pixels, wheeled);

      // The follow's settle window passes.
      await frames(tester);
      await settleImages(tester);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1300)),
      );
      await frames(tester);
      expect(position.pixels, wheeled);

      // A later batch does not follow either.
      held.finish.complete();
      await tester.pump();
      await frames(tester);
      expect(position.pixels, wheeled);
      await unmount(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  group('TR-27.4: OCR cards fit a short window', () {
    // The OCR tool keeps its pictures as cards (owner, 2026-11-23): a card's
    // picture takes its shape at the card's width, 120 to 640 px tall, its
    // lines drawn on it and its text behind a button (owner, 2026-11-24).
    // TR-25.1's 40 % rule was the single result the cards replaced; nothing
    // cut, the page scrolled as one, still holds.
    final top = find.byType(AppBar);

    for (final phase in [OcrPhase.done, OcrPhase.stopped]) {
      testWidgets('${phase.name}: a short wide window shows the picture '
          'across the card, with no text beside it', (tester) async {
        containerWith(
          ocr: ocrToolStateOf(
            imageBytes: _png(800, 600),
            phase: phase,
            blocks: const [
              ['PLATFORM 4'],
              ['Trains to the airport'],
            ],
          ),
        );
        await pump(tester, const OcrScreen(), size: const Size(800, 360));
        await settleImages(tester);
        expect(tester.takeException(), isNull);
        final image = tester.getRect(find.byType(Image));
        // At its shape: 4:3, within the card's 120 to 640 px, across it.
        expect(
          image.width / image.height,
          moreOrLessEquals(4 / 3, epsilon: 0.02),
        );
        expect(image.height, inInclusiveRange(120, 640));
        expect(find.byType(AppTextArea, skipOffstage: false), findsNothing);
        final runAgain = findTooltip(en.ocrRunAgain, skipOffstage: false);
        await tester.ensureVisible(runAgain);
        await tester.pump();
        expect(runAgain.hitTestable(), findsOneWidget);
        expect(
          tester.getRect(runAgain).top,
          greaterThanOrEqualTo(tester.getRect(top).bottom),
        );
        if (phase == OcrPhase.stopped) {
          expect(find.text(en.ocrStopped, skipOffstage: false), findsOneWidget);
        }
      });
    }

    // What a 568×320 landscape phone leaves OCR in the app, between its status
    // bar and the bottom bar: about 161 px below the app bar at the default
    // text, 111 px at the largest, where the bar's labels grow.
    for (final (scale, window) in [(1.0, 217.0), (2.0, 167.0)]) {
      for (final phase in [OcrPhase.done, OcrPhase.stopped]) {
        testWidgets('TR-27.4: ${phase.name} at text ×$scale on a landscape '
            'phone scrolls as one page and cuts nothing', (tester) async {
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          const lines = [
            'PLATFORM 4',
            'Trains to the airport',
            'every 15 minutes',
          ];
          containerWith(
            ocr: ocrToolStateOf(
              imageBytes: _png(800, 600),
              phase: phase,
              blocks: [
                for (final line in lines) [line],
              ],
            ),
          );
          await pump(tester, const OcrScreen(), size: Size(568, window));
          await settleImages(tester);
          expect(tester.takeException(), isNull);
          final barBottom = tester.getRect(top).bottom;
          final bottom = tester.getRect(find.byType(Scaffold)).bottom;
          // Nothing pinned above the cards: the list takes the whole
          // height.
          expect(
            tester.getRect(find.byType(ListView)).top,
            moreOrLessEquals(barBottom),
          );
          Future<void> reachable(Finder target, String reason) async {
            await tester.ensureVisible(target);
            await tester.pump();
            final rect = tester.getRect(target);
            expect(
              rect.top,
              greaterThanOrEqualTo(barBottom - 0.01),
              reason: reason,
            );
            expect(
              rect.bottom,
              lessThanOrEqualTo(bottom + 0.01),
              reason: reason,
            );
            expect(target.hitTestable(), findsOneWidget, reason: reason);
          }

          await reachable(
            findTooltip(en.ocrRunAgain, skipOffstage: false),
            'Run again',
          );
          await reachable(
            findTooltip(en.actionDelete, skipOffstage: false),
            'Delete',
          );
          // Lines and Paragraphs head the list, above the oldest card.
          // The text, behind its button in the bar (owner, 2026-11-24).
          await reachable(
            findTooltip(en.ocrDetectedText, skipOffstage: false),
            'Detected text',
          );
          expect(tester.takeException(), isNull);
        });
      }
    }

    testWidgets('a tall window shows the whole card, its picture at its '
        'shape', (tester) async {
      containerWith(
        ocr: ocrToolStateOf(
          imageBytes: _png(800, 600),
          phase: OcrPhase.done,
          blocks: const [
            ['PLATFORM 4'],
          ],
        ),
      );
      await pump(tester, const OcrScreen(), size: const Size(800, 1200));
      await settleImages(
        tester,
        until: () =>
            tester.widget<RawImage>(find.byType(RawImage).first).image != null,
      );
      final image = tester.getRect(find.byType(Image));
      expect(
        image.width / image.height,
        moreOrLessEquals(4 / 3, epsilon: 0.02),
      );
      for (final control in [
        en.ocrDetectedText,
        en.ocrActionCopyAll,
        en.ocrRunAgain,
        en.actionDelete,
      ]) {
        expect(
          findTooltip(control).hitTestable(),
          findsOneWidget,
          reason: control,
        );
      }
    });
  });

  group('XC-36.5 + XC-30.1: tappable images open from the keyboard', () {
    /// The 2 px primary outline painted over [image] while it has focus: a
    /// box's border, or, where the button knows the picture it rounds (OCR,
    /// Translate: owner, 2026-11-15, R8), drawn on the picture's rect.
    Finder outline(Finder image) => find.ancestor(
      of: image,
      matching: find.byWidgetPredicate(
        (widget) =>
            (widget is DecoratedBox &&
                widget.position == DecorationPosition.foreground &&
                (widget.decoration as BoxDecoration).border is Border &&
                ((widget.decoration as BoxDecoration).border! as Border)
                        .top
                        .width ==
                    2) ||
            (widget is CustomPaint &&
                widget.foregroundPainter is PictureOutline &&
                (widget.foregroundPainter! as PictureOutline).color != null),
      ),
    );

    /// The colour [outline] draws in.
    Color? outlineColor(WidgetTester tester, Finder image) =>
        switch (tester.widget(outline(image))) {
          DecoratedBox(:final decoration) =>
            ((decoration as BoxDecoration).border! as Border).top.color,
          CustomPaint(:final foregroundPainter) =>
            (foregroundPainter! as PictureOutline).color,
          _ => null,
        };

    /// Focuses the control around [image]; the focus change lands after a
    /// microtask, and the outline on the frame after that.
    Future<void> focusOn(WidgetTester tester, Finder image) async {
      Focus.of(tester.element(image)).requestFocus();
      await tester.pump();
      await tester.pump();
    }

    testWidgets(
      'OCR: Tab reaches the image, named Open image viewer; Enter and Space '
      'open the viewer',
      (tester) async {
        final semantics = tester.ensureSemantics();
        containerWith(
          ocr: ocrToolStateOf(
            imageBytes: _png(800, 600),
            phase: OcrPhase.done,
            blocks: const [
              ['PLATFORM 4'],
            ],
          ),
        );
        await pump(tester, const OcrScreen());
        await settleImages(tester);
        final image = find.byType(Image);
        expect(
          tester.getSemantics(image),
          isSemantics(
            label: en.openImageViewer,
            isButton: true,
            isFocusable: true,
            hasTapAction: true,
          ),
        );
        expect(outline(image), findsNothing);
        final rect = tester.getRect(image);
        bool onImage() {
          final focused = FocusManager.instance.primaryFocus?.rect;
          return focused != null &&
              (focused.center - rect.center).distance < 1 &&
              (focused.size - rect.size as Offset).distance < 1;
        }

        var tabs = 0;
        while (tabs < 12 && !onImage()) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          tabs++;
        }
        expect(tabs, lessThan(12));
        await tester.pump();
        expect(outline(image), findsOneWidget);
        expect(
          outlineColor(tester, image),
          Theme.of(tester.element(image)).colorScheme.primary,
        );
        for (final key in [
          LogicalKeyboardKey.enter,
          LogicalKeyboardKey.space,
        ]) {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
          expect(find.byType(ImageViewerPage), findsOneWidget);
          Navigator.of(tester.element(find.byType(ImageViewerPage))).pop();
          await tester.pumpAndSettle();
        }
        semantics.dispose();
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWidgets('Translate: Space on the original pane opens its viewer', (
      tester,
    ) async {
      containerWith();
      store.images['photo'] = _png(120, 90);
      seedImageCard('photo');
      await pump(tester, const TranslateScreen());
      await settleImages(tester);
      final pane = find.descendant(
        of: find.byKey(const ValueKey('translate.source.picture')),
        matching: find.byType(RawImage),
      );
      await focusOn(tester, pane);
      expect(outline(pane), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await frames(tester);
      expect(find.byType(TranslateImageViewer), findsOneWidget);
      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('Chat: Enter on a message image opens the viewer', (
      tester,
    ) async {
      containerWith();
      store.images['image-0'] = _png(120, 90);
      await pump(
        tester,
        const Scaffold(
          body: Center(child: MessageImage(fileId: 'image-0')),
        ),
      );
      await settleImages(tester);
      final image = find.byType(RawImage);
      await focusOn(tester, image);
      expect(outline(image), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(ImageViewerPage), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('Draw: Enter on a reference image opens the viewer', (
      tester,
    ) async {
      containerWith(drawReference: _png(64, 64));
      await tester.runAsync(() async {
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
            kind: ModelKind.image,
          ),
        );
        await container.read(providersControllerProvider.future);
      });
      await pump(tester, const DrawScreen());
      await settleImages(tester);
      final thumbnail = find.byType(DrawThumbnail).first;
      await focusOn(tester, thumbnail);
      expect(outline(thumbnail), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(ImageViewerPage), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
  });
}
