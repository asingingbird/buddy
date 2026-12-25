import 'dart:async';
import 'dart:convert';

import 'package:buddy/data/attachments/attachment_image.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/attachments/image_dimensions.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_image_card.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _Store extends AttachmentStore {
  _Store(super.db);
  final images = <String, Uint8List>{};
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
    final image = images[id];
    final decoded = image == null ? null : img.decodeImage(image);
    return SynchronousFuture(
      decoded == null ? null : ImageSize(decoded.width, decoded.height),
    );
  }
}

class _Files extends FileSelectorPlatform {
  _Files(this.images);
  final List<Uint8List> images;
  List<XTypeGroup>? accepted;
  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    accepted = acceptedTypeGroups;
    return [
      for (var i = 0; i < images.length; i++)
        XFile.fromData(images[i], name: '$i.png'),
    ];
  }
}

class _Translations extends TranslateController {
  @override
  TranslateState build() => const TranslateState(
    entries: [
      TranslationEntry(id: 'initial', source: 'Hello', translation: '你好'),
    ],
    imageEntries: [],
  );
  @override
  Future<void> setImage(String entryId, String attachmentId) async {
    state = state.copyWith(
      imageEntries: [
        for (final entry in state.imageEntries)
          if (entry.id == entryId)
            entry.copyWith(
              attachmentId: attachmentId,
              phase: TranslatePhase.done,
              boxes: const [
                OcrBox(
                  box: [0.1, 0.2, 0.6, 0.1],
                  src: 'Source',
                  tgt: 'Translated',
                ),
              ],
              resultText: 'Translated',
            )
          else
            entry,
      ],
    );
  }
}

Uint8List _png(int width, int height) =>
    Uint8List.fromList(img.encodePng(img.Image(width: width, height: height)));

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
        translateControllerProvider.overrideWith(_Translations.new),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
        ocrServiceProvider.overrideWithValue(
          OcrService(resolveModel: () async => null),
        ),
      ],
    );
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> settleImages(WidgetTester tester) async {
    await tester.pump();
    for (var frame = 0; frame < 50; frame++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
    }
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(CircularProgressIndicator), findsNothing);
  }

  /// Taps Choose image, opening the source pane's folded actions first on a
  /// narrow card (its + comes before the translation pane's).
  Future<void> chooseImage(WidgetTester tester) async {
    if (findTooltip('Choose image').hitTestable().evaluate().isEmpty) {
      await tester.tap(findTooltip('More actions').first);
      await tester.pumpAndSettle();
    }
    await tester.tap(findTooltip('Choose image'));
  }

  for (final tall in [true, false]) {
    testWidgets(
      'card preview decodes at drawn size and survives resize $tall',
      (tester) async {
        tester.view.devicePixelRatio = 2;
        tester.view.physicalSize = const Size(2400, 3600);
        addTearDown(tester.view.reset);
        final bytes = _png(tall ? 1080 : 2000, tall ? 8000 : 1000);
        store.images['preview'] = bytes;
        container
            .read(translateControllerProvider.notifier)
            .state = const TranslateState(
          imageEntries: [
            ImageEntry(id: 'preview-card', attachmentId: 'preview'),
          ],
        );
        await tester.pumpWidget(
          l10nProviderHost(container, const TranslateScreen()),
        );
        final source = find.descendant(
          of: find.byKey(const ValueKey('translate.source.preview-card')),
          matching: find.byType(RawImage),
        );
        final overlay = find.byType(TranslateImageOverlay);
        final deadline = DateTime.now().add(const Duration(seconds: 8));
        while (DateTime.now().isBefore(deadline)) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
          if (source.evaluate().isNotEmpty &&
              tester.widget<RawImage>(source).image != null &&
              overlay.evaluate().isNotEmpty &&
              find
                  .descendant(of: overlay, matching: find.byType(RawImage))
                  .evaluate()
                  .isNotEmpty) {
            break;
          }
        }
        final decoded = tester.widget<RawImage>(source).image;
        expect(decoded, isNotNull);
        final overlayImage = tester
            .widget<RawImage>(
              find.descendant(of: overlay, matching: find.byType(RawImage)),
            )
            .image;
        expect(overlayImage, isNotNull);
        if (tall) {
          expect(decoded!.width, lessThanOrEqualTo(130));
          expect(overlayImage!.width, lessThanOrEqualTo(130));
        }
        tester.view.physicalSize = const Size(2402, 3600);
        await tester.pump();
        expect(tester.widget<RawImage>(source).image, isNotNull);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final platform in [TargetPlatform.linux, TargetPlatform.android]) {
    testWidgets('image sources sit in the card toolbar on $platform', (
      tester,
    ) async {
      await tester.pumpWidget(
        l10nProviderHost(container, const TranslateScreen()),
      );
      await tester.pumpAndSettle();
      expect(find.byType(TabBar), findsNothing);
      expect(find.byType(TabBarView), findsNothing);
      expect(find.text('Hello'), findsOneWidget);
      expect(findTooltip('Choose image'), findsOneWidget);
      expect(
        findTooltip('Take photo'),
        platform == TargetPlatform.android ? findsOneWidget : findsNothing,
      );
      expect(findTooltip('More actions'), findsNothing);
      expect(find.byIcon(AppIcons.attachFile), findsNothing);
    }, variant: TargetPlatformVariant.only(platform));
  }

  testWidgets('toolbar gaps shrink before its actions fold into one +', (
    tester,
  ) async {
    Rect slot(String tooltip) => tester.getRect(
      find
          .ancestor(
            of: findTooltip(tooltip),
            matching: find.byWidgetPredicate(
              (w) => w is SizedBox && w.width == 48 && w.height == 48,
            ),
          )
          .first,
    );
    Future<void> pumpAt(double width) async {
      await tester.binding.setSurfaceSize(Size(width, 900));
      await tester.pumpWidget(
        l10nProviderHost(container, const TranslateScreen()),
      );
      await tester.pumpAndSettle();
    }

    addTearDown(() => tester.binding.setSurfaceSize(null));
    await pumpAt(1200);
    // Room to spare: the widest 16 px gaps.
    expect(slot('Take photo').left - slot('Choose image').right, 16);

    // Narrower: every action still shows, closer together but not touching.
    var width = 1200.0;
    double gap = 16;
    while (gap >= 16 && width > 400) {
      width -= 10;
      await pumpAt(width);
      if (findTooltip('More actions').evaluate().isNotEmpty) break;
      gap = slot('Take photo').left - slot('Choose image').right;
    }
    expect(gap, inExclusiveRange(4 - 0.001, 16));
    expect(findTooltip('More actions'), findsNothing);

    // Too narrow even at the minimum gap: one + per pane holds its actions.
    // The translation pane keeps Read out of its +, so its Stop stays in view.
    await pumpAt(390);
    expect(findTooltip('More actions'), findsNWidgets(2));
    for (final tooltip in ['Choose image', 'Take photo', 'Copy']) {
      expect(findTooltip(tooltip), findsNothing);
    }
    expect(findTooltip('Read'), findsOneWidget);
    await tester.tap(findTooltip('More actions').first);
    await tester.pumpAndSettle();
    for (final tooltip in ['Choose image', 'Take photo']) {
      expect(findTooltip(tooltip).hitTestable(), findsOneWidget);
    }
    expect(findTooltip('Fewer actions'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  for (final width in [390.0, 1200.0]) {
    testWidgets(
      'multi-image selection pairs images in order and fits width $width',
      (tester) async {
        await tester.binding.setSurfaceSize(Size(width, 1800));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final images = [_png(40, 400), _png(400, 40)];
        final files = _Files(images);
        final oldFiles = FileSelectorPlatform.instance;
        FileSelectorPlatform.instance = files;
        addTearDown(() => FileSelectorPlatform.instance = oldFiles);
        await tester.pumpWidget(
          l10nProviderHost(container, const TranslateScreen()),
        );
        await tester.pumpAndSettle();
        await chooseImage(tester);
        await settleImages(tester);
        expect(files.accepted, hasLength(1));
        expect(files.accepted!.single.extensions, isNot(contains('pdf')));
        expect(files.accepted!.single.extensions, isNot(contains('txt')));
        final entries = container
            .read(translateControllerProvider)
            .imageEntries;
        expect(entries, hasLength(2));
        expect(entries.map((entry) => entry.attachmentId), [
          'image-0',
          'image-1',
        ]);
        expect(entries.map((entry) => entry.id).toSet(), hasLength(2));
        expect(find.byType(TranslateImageCard), findsNWidgets(2));
        expect(find.text('你好'), findsOneWidget);
        for (var i = 0; i < entries.length; i++) {
          final source = find.byKey(
            ValueKey('translate.source.${entries[i].id}'),
          );
          final target = find.byKey(
            ValueKey('translate.target.${entries[i].id}'),
          );
          expect(
            tester.getTopLeft(source).dx,
            lessThan(tester.getTopLeft(target).dx),
          );
          expect(tester.getSize(source).height, lessThanOrEqualTo(480));
          expect(tester.getSize(source), tester.getSize(target));
          final image = tester.widget<Image>(
            find.descendant(of: source, matching: find.byType(Image)),
          );
          expect(image.fit, BoxFit.contain);
          // Drawn from the card's own attachment (CHAT-52).
          final picture = image.image as AttachmentImage;
          expect(picture.fileId, entries[i].attachmentId);
          expect(
            await tester.runAsync(() => picture.store.bytesOf(picture.fileId)),
            images[i],
          );
          final overlay = tester.widget<TranslateImageOverlay>(
            find.descendant(
              of: target,
              matching: find.byType(TranslateImageOverlay),
            ),
          );
          expect(overlay.bytes, images[i]);
          expect(overlay.boxes.single.tgt, 'Translated');
        }
        expect(
          tester.getTopLeft(find.byKey(ValueKey(entries.first.id))).dy,
          lessThan(tester.getTopLeft(find.byKey(ValueKey(entries.last.id))).dy),
        );
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );
  }

  testWidgets(
    'missing OCR explains itself from Choose image without blocking text',
    (tester) async {
      container.dispose();
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          attachmentStoreProvider.overrideWithValue(store),
          translateControllerProvider.overrideWith(_Translations.new),
          ocrReadinessProvider.overrideWithValue(
            const AsyncData(ModelReadinessState.missing()),
          ),
        ],
      );
      await tester.pumpWidget(
        l10nProviderHost(container, const TranslateScreen()),
      );
      await tester.pumpAndSettle();
      final translate = tester.widget<IconButton>(
        find.byWidgetPredicate(
          (widget) => widget is IconButton && widget.tooltip == 'Translate',
        ),
      );
      expect(translate.onPressed, isNotNull);
      // Choose image stays tappable and explains the missing model.
      await tester.tap(findTooltip('Choose image'));
      await tester.pumpAndSettle();
      expect(find.text('Download PP-OCRv6 model'), findsOneWidget);
    },
  );

  testWidgets('legacy Image history opens with text in the shared list', (
    tester,
  ) async {
    store.images['legacy-image'] = _png(40, 40);
    container.dispose();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(store),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
      ],
    );
    await tester.runAsync(() async {
      final settings = container.read(settingsRepoProvider);
      await settings.setString(
        'translate.history',
        jsonEncode([
          {'id': '1700000000000', 'src': 'Hello', 'tgt': '你好'},
        ]),
      );
      await settings.setString(
        'translate.imageHistory',
        jsonEncode([
          {
            'id': 'img-1700000000001',
            'att': 'legacy-image',
            'boxes': [
              {
                'b': [0.1, 0.2, 0.6, 0.1],
                's': 'Source',
                't': 'Translated',
              },
            ],
            'txt': 'Translated',
          },
        ]),
      );
      final restored = Completer<void>();
      final subscription = container.listen(translateControllerProvider, (
        _,
        state,
      ) {
        if (state.imageEntries.any(
              (entry) => entry.attachmentId == 'legacy-image',
            ) &&
            !restored.isCompleted) {
          restored.complete();
        }
      });
      await restored.future;
      subscription.close();
    });
    await tester.pumpWidget(
      l10nProviderHost(container, const TranslateScreen()),
    );
    await settleImages(tester);
    expect(find.text('你好'), findsOneWidget);
    expect(find.byKey(const ValueKey('img-1700000000001')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('translate.source.img-1700000000001')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('translate.target.img-1700000000001')),
      findsOneWidget,
    );
    expect(find.byType(TabBar), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
