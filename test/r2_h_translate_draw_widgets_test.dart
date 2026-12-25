import 'dart:async';

import 'package:buddy/data/attachments/attachment_image.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/attachments/image_dimensions.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/features/draw/draw_attachment_image.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_history_controller.dart';
import 'package:buddy/features/draw/draw_history_drawer.dart';
import 'package:buddy/features/draw/draw_lightbox.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_image_card.dart';
import 'package:buddy/features/translate/translate_image_viewer.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

final _bytes = Uint8List.fromList(
  img.encodeJpg(img.Image(width: 320, height: 180)),
);

class _Store extends AttachmentStore {
  _Store(super.db);
  final reads = <String>[];
  @override
  Future<Uint8List?> bytesOf(String id) async {
    reads.add(id);
    return _bytes;
  }

  @override
  Future<ImageSize?> dimensionsOf(String id) async => const ImageSize(320, 180);
}

class _Draw extends DrawController {
  @override
  DrawState build() => DrawState(
    draft: DrawDraft(
      references: [ReferenceImage(bytes: _bytes, mime: 'image/jpeg')],
      mask: _bytes,
    ),
    attempts: [
      DrawAttempt(
        id: 'card',
        request: ImageRequest(
          modelRef: 'p/m',
          prompt: 'cat',
          references: [ReferenceImage(bytes: _bytes, mime: 'image/jpeg')],
        ),
        candidates: const [
          DrawCandidate(fileId: 'a', mime: 'image/jpeg', index: 0),
        ],
      ),
    ],
  );
  void file(String id) => state = state.copyWith(
    attempts: [
      state.attempts.single.copyWith(
        candidates: [DrawCandidate(fileId: id, mime: 'image/jpeg', index: 0)],
      ),
    ],
  );
}

class _History extends DrawHistoryController {
  @override
  Future<List<DrawSessionEntry>> build() async => const [
    DrawSessionEntry(
      sessionId: 's',
      title: 'cat',
      imageCount: 1,
      updatedAt: 1,
      thumbnailId: 'a',
    ),
  ];
}

class _ManyImages extends ImagePickerPlatform {
  @override
  Future<List<XFile>> getMultiImageWithOptions({
    MultiImagePickerOptions options = const MultiImagePickerOptions(),
  }) async => [
    for (var i = 0; i < 4; i++)
      XFile.fromData(_bytes, mimeType: 'image/jpeg', name: 'picked$i.jpg'),
  ];
}

void main() {
  late AppDatabase db;
  late _Store store;
  late ProviderContainer container;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    store = _Store(db);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(store),
        drawControllerProvider.overrideWith(_Draw.new),
        drawHistoryProvider.overrideWith(_History.new),
      ],
    );
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets(
      'Draw grid and lightbox limits are transient in ${locale.languageCode}',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1000, 1600));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final ctl = container.read(drawControllerProvider.notifier);
        ctl.state = ctl.state.copyWith(
          capabilities: const ImageCapabilities(maxReferences: 4),
          draft: ctl.state.draft.copyWith(
            references: [
              for (var i = 0; i < 4; i++)
                ReferenceImage(bytes: _bytes, mime: 'image/jpeg'),
            ],
          ),
        );
        await tester.pumpWidget(
          l10nProviderHost(container, const DrawScreen(), locale: locale),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          findTooltip(
            lookupAppLocalizations(locale).drawUseImageAsReferenceNumbered(1),
          ),
        );
        final l10n = lookupAppLocalizations(locale);
        await tester.tap(findTooltip(l10n.drawUseImageAsReferenceNumbered(1)));
        await tester.pumpAndSettle();
        expect(container.read(notificationServiceProvider), isEmpty);
        expect(find.text(l10n.drawReferenceLimit), findsOneWidget);
        container.read(notificationServiceProvider.notifier).hideToast();
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            DrawLightbox(attempt: ctl.state.attempts.single, initialIndex: 0),
            locale: locale,
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(findTooltip(l10n.drawUseAsReference));
        await tester.pumpAndSettle();
        expect(container.read(notificationServiceProvider), isEmpty);
        expect(find.byType(DrawLightbox), findsOneWidget);
        expect(find.text(l10n.drawReferenceLimit), findsOneWidget);
      },
    );
  }

  testWidgets('Draw multi-pick overflow shows one transient warning', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final previous = ImagePickerPlatform.instance;
    ImagePickerPlatform.instance = _ManyImages();
    addTearDown(() {
      ImagePickerPlatform.instance = previous;
      debugDefaultTargetPlatformOverride = null;
    });
    final ctl = container.read(drawControllerProvider.notifier);
    ctl.state = ctl.state.copyWith(
      capabilities: const ImageCapabilities(maxReferences: 4),
      draft: ctl.state.draft.copyWith(
        references: [
          for (var i = 0; i < 3; i++)
            ReferenceImage(bytes: _bytes, mime: 'image/jpeg'),
        ],
      ),
    );
    await tester.pumpWidget(l10nProviderHost(container, const DrawScreen()));
    await tester.pumpAndSettle();
    final l10n = lookupAppLocalizations(const Locale('en'));
    await tester.tap(findTooltip(l10n.drawAddReference));
    await tester.pumpAndSettle();
    await tester.tap(findTooltip(l10n.chatAttachPhoto));
    // On a phone each photo is read as Chat reads it, in an isolate
    // (DRAW-PHONE-ORIG A).
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pumpAndSettle();
    expect(ctl.state.draft.references, hasLength(4));
    expect(container.read(notificationServiceProvider), isEmpty);
    expect(find.text(l10n.drawReferenceLimit), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });
  testWidgets('viewer Save locks export and toggle until the save completes', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final gate = Completer<void>();
    var saves = 0;
    const channel = MethodChannel('gal');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'hasAccess') return true;
      if (call.method == 'putImageBytes') {
        saves++;
        await gate.future;
      }
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        TranslateImageViewer(
          bytes: _bytes,
          boxes: const [
            OcrBox(box: [0.1, 0.2, 0.3, 0.2], src: 'source', tgt: 'translated'),
          ],
          obstacles: const [],
          initialShowOriginal: false,
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(AppIcons.download));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsWidgets);
    final toggle = tester.widget<IconButton>(
      find.widgetWithIcon(IconButton, AppIcons.viewOriginal),
    );
    expect(toggle.onPressed, isNull);
    final save = tester
        .widgetList<IconButton>(find.byType(IconButton))
        .where((button) => button.icon is SizedBox)
        .single;
    expect(save.onPressed, isNull);
    for (var i = 0; i < 50 && saves == 0; i++) {
      await tester.runAsync(() => pumpEventQueue(times: 100));
      await tester.pump();
    }
    expect(saves, 1);
    gate.complete();
    await tester.runAsync(() => pumpEventQueue());
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<IconButton>(
            find.widgetWithIcon(IconButton, AppIcons.download),
          )
          .onPressed,
      isNotNull,
    );
    expect(saves, 1);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'landscape Draw thumbnails decode by height on canvas and history',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      for (final widget in [
        const DrawScreen(),
        const Scaffold(body: DrawHistoryDrawer()),
      ]) {
        await tester.pumpWidget(l10nProviderHost(container, widget));
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          final deadline = DateTime.now().add(const Duration(seconds: 5));
          while (tester.widgetList<Image>(find.byType(Image)).any((image) {
                final raw = find.descendant(
                  of: find.byWidget(image),
                  matching: find.byType(RawImage),
                );
                return raw.evaluate().isEmpty ||
                    tester.widget<RawImage>(raw).image == null;
              }) &&
              DateTime.now().isBefore(deadline)) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
            await tester.pump();
          }
        });
        // Counted first, so a screen that drops a picture can't pass on an
        // empty loop: the canvas's candidate and references, History's one
        // session thumbnail.
        final images = tester.widgetList<Image>(find.byType(Image)).toList();
        if (widget is DrawScreen) {
          expect(
            images.where((i) => i.image is DrawAttachmentImage),
            hasLength(1),
            reason: 'the candidate',
          );
          expect(
            images.where((i) => i.image is ResizeImage),
            isNotEmpty,
            reason: 'the references',
          );
        } else {
          expect(
            images.where((i) => i.image is AttachmentImage),
            hasLength(1),
            reason: 'the session thumbnail',
          );
        }
        for (final image in images) {
          final provider = image.image;
          final pixels = (image.height! * tester.view.devicePixelRatio).round();
          if (provider is DrawAttachmentImage) {
            // Rounded up to 64 physical pixels (REG-303 line 20).
            expect(
              provider.pixels,
              (image.height! * tester.view.devicePixelRatio / 64).ceil() * 64,
            );
          } else if (provider is AttachmentImage) {
            // History's session thumbnails: the shorter side's bound
            // (DRAW-41 line 3).
            expect(provider.width, pixels);
            expect(provider.height, isNull);
          } else {
            expect(provider, isA<ResizeImage>());
            final resized = provider as ResizeImage;
            expect(resized.width, isNull);
            expect(resized.height, pixels);
          }
          final raw = tester.widget<RawImage>(
            find.descendant(
              of: find.byWidget(image),
              matching: find.byType(RawImage),
            ),
          );
          expect(raw.image, isNotNull);
          expect(raw.image!.height, pixels < 180 ? pixels : 180);
          expect(
            raw.image!.width / raw.image!.height,
            closeTo(320 / 180, 0.03),
          );
        }
      }
    },
  );

  testWidgets(
    'candidate keys follow the selected file and reuse decoded cache',
    (tester) async {
      await tester.pumpWidget(l10nProviderHost(container, const DrawScreen()));
      await tester.pumpAndSettle();
      DrawAttachmentImage candidateProvider() => tester
          .widgetList<Image>(find.byType(Image))
          .map((image) => image.image)
          .whereType<DrawAttachmentImage>()
          .single;
      expect(candidateProvider().fileId, 'a');
      for (final id in ['b', 'a']) {
        final ctl = container.read(drawControllerProvider.notifier);
        if (ctl is _Draw) ctl.file(id);
        await tester.pumpAndSettle();
        expect(candidateProvider().fileId, id);
      }
      expect(store.reads.where((id) => id == 'a'), hasLength(1));
      expect(store.reads.where((id) => id == 'b'), hasLength(1));
    },
  );

  testWidgets('Mask chip removes the mask without removing its reference', (
    tester,
  ) async {
    await tester.pumpWidget(l10nProviderHost(container, const DrawScreen()));
    await tester.pumpAndSettle();
    final chip = find.byType(InputChip);
    expect(find.text('Mask'), findsOneWidget);

    await tester.tap(
      find.descendant(of: chip, matching: find.byIcon(AppIcons.close)),
    );
    await tester.pumpAndSettle();

    expect(container.read(drawControllerProvider).draft.mask, isNull);
    expect(
      container.read(drawControllerProvider).draft.references,
      hasLength(1),
    );
    expect(find.text('Mask'), findsNothing);
  });

  testWidgets(
    'card Save waits for render and exports native translated pixels',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final saved = <Uint8List>[];
      final saveGate = Completer<void>();
      const channel = MethodChannel('gal');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'hasAccess') return true;
        if (call.method == 'putImageBytes') {
          final args = call.arguments;
          if (args is Map) {
            final bytes = args['bytes'];
            if (bytes is Uint8List) saved.add(bytes);
          }
          await saveGate.future;
        }
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          Scaffold(
            body: TranslateImageCard(
              reorderIndex: 0,
              canReorder: false,
              entry: ImageEntry(
                id: 'i',
                attachmentId: 'a',
                phase: TranslatePhase.done,
                boxes: const [
                  OcrBox(
                    box: [0.1, 0.2, 0.3, 0.2],
                    src: 'source',
                    tgt: 'translated',
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byIcon(AppIcons.download));
      await tester.pump();
      // While saving, Save's own icon is the spinner (TR-30.4): the button
      // is found by its name.
      final save = findTooltip(
        lookupAppLocalizations(const Locale('en')).drawSaveToDevice,
      );
      expect(
        tester
            .widget<IconButton>(
              find.ancestor(of: save, matching: find.byType(IconButton)),
            )
            .onPressed,
        isNull,
      );
      expect(
        find.descendant(
          of: save,
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );
      expect(find.byIcon(AppIcons.download), findsNothing);
      expect(
        tester
            .widget<IconButton>(
              find.ancestor(
                of: find.byIcon(Icons.fullscreen),
                matching: find.byType(IconButton),
              ),
            )
            .onPressed,
        isNull,
      );
      for (var frame = 0; frame < 100 && saved.isEmpty; frame++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(saved, hasLength(1));
      saveGate.complete();
      await tester.pumpAndSettle();
      final bytes = saved.single;
      final decoded = img.decodeImage(bytes);
      expect((decoded?.width, decoded?.height), (320, 180));
      expect(bytes, isNot(equals(_bytes)));
      expect(translationImageMime(bytes), 'image/png');
      expect(decoded?.where((pixel) => pixel.r > 0).length, greaterThan(0));
      debugDefaultTargetPlatformOverride = null;
    },
  );
}
