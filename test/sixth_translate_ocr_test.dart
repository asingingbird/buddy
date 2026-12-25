import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/attachments/image_dimensions.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/models/ocr_readiness_notice.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/translate/picture_text_sheet.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

final _readiness =
    NotifierProvider<_Readiness, AsyncValue<ModelReadinessState>>(
      _Readiness.new,
    );

class _Readiness extends Notifier<AsyncValue<ModelReadinessState>> {
  @override
  AsyncValue<ModelReadinessState> build() => const AsyncLoading();
  void complete(AsyncValue<ModelReadinessState> value) => state = value;
}

class _Ocr extends OcrService {
  _Ocr() : super(resolveModel: () async => null);
  @override
  Future<void> prewarm() async {}
}

class _Picker extends ImagePickerPlatform {
  final sources = <ImageSource>[];

  /// The width each pick asked the picker for.
  final widths = <double?>[];
  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    sources.add(source);
    widths.add(options.maxWidth);
    return null;
  }

  @override
  Future<List<XFile>> getMultiImageWithOptions({
    MultiImagePickerOptions options = const MultiImagePickerOptions(),
  }) async {
    sources.add(ImageSource.gallery);
    widths.add(options.imageOptions.maxWidth);
    return [];
  }
}

const _missing = ImageEntry(
  id: 'missing',
  attachmentId: 'gone',
  phase: TranslatePhase.done,
  resultText: 'Hello → 你好',
  boxes: [
    OcrBox(box: [0, 0, 1, 1], src: 'Hello', tgt: '你好'),
  ],
);

class _Translate extends TranslateController {
  @override
  TranslateState build() =>
      const TranslateState(entries: [TranslationEntry(id: 'blank')]);
}

class _MissingTranslate extends TranslateController {
  @override
  TranslateState build() => const TranslateState(
    entries: [TranslationEntry(id: 'blank')],
    imageEntries: [_missing],
  );
}

class _MissingStore extends AttachmentStore {
  _MissingStore(super.db);
  @override
  Future<Uint8List?> bytesOf(String id) => SynchronousFuture(null);
  @override
  Future<ImageSize?> dimensionsOf(String id) => SynchronousFuture(null);
  @override
  Future<void> discardIfUnreferenced(String id) async {}
}

void main() {
  for (final ocr in [false, true]) {
    for (final camera in [false, true]) {
      for (final outcome in [
        'ready',
        'missing',
        'corrupt',
        'unsupported',
        'error',
      ]) {
        testWidgets(
          '${ocr ? 'OCR' : 'Translate'} ${camera ? 'camera' : 'gallery'} checking → $outcome',
          (tester) async {
            final db = AppDatabase(NativeDatabase.memory());
            final container = ProviderContainer(
              overrides: [
                appDatabaseProvider.overrideWithValue(db),
                ocrReadinessProvider.overrideWith(
                  (ref) => ref.watch(_readiness),
                ),
                ocrServiceProvider.overrideWithValue(_Ocr()),
                translateControllerProvider.overrideWith(_Translate.new),
              ],
            );
            final previous = ImagePickerPlatform.instance;
            final picker = _Picker();
            ImagePickerPlatform.instance = picker;
            debugDefaultTargetPlatformOverride = TargetPlatform.android;
            addTearDown(() async {
              container.dispose();
              await db.close();
              ImagePickerPlatform.instance = previous;
            });
            try {
              tester.view.physicalSize = const Size(1200, 800);
              tester.view.devicePixelRatio = 1;
              addTearDown(tester.view.reset);
              await tester.pumpWidget(
                l10nProviderHost(
                  container,
                  ocr ? const OcrScreen() : const TranslateScreen(),
                ),
              );
              await tester.pumpAndSettle();
              final l10n = AppLocalizationsEn();
              final label = camera
                  ? l10n.ocrActionTakePhoto
                  : l10n.ocrActionChooseImage;
              await tester.tap(ocr ? find.text(label) : findTooltip(label));
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 250));
              expect(find.text(l10n.ocrChecking), findsOneWidget);
              expect(find.byType(CircularProgressIndicator), findsOneWidget);
              expect(picker.sources, isEmpty);
              expect(tester.getCenter(find.text(l10n.ocrChecking)).dx, 600);
              final result = switch (outcome) {
                'ready' => const AsyncData(ModelReadinessState.ready()),
                'missing' => const AsyncData(ModelReadinessState.missing()),
                'corrupt' => const AsyncData(ModelReadinessState.corrupt()),
                'unsupported' => const AsyncData(
                  ModelReadinessState.unsupported(),
                ),
                _ => AsyncError<ModelReadinessState>(
                  StateError('disk check failed'),
                  StackTrace.current,
                ),
              };
              container.read(_readiness.notifier).complete(result);
              await tester.pumpAndSettle();
              expect(find.text(l10n.ocrChecking), findsNothing);
              if (outcome == 'ready') {
                expect(picker.sources, [
                  camera ? ImageSource.camera : ImageSource.gallery,
                ]);
                // OCR and Translate keep the picker's copy of at most
                // 4096 px wide; only Draw, Chat and the Workshop take the
                // photo's own file (DRAW-PHONE-ORIG A).
                expect(picker.widths, [4096]);
                expect(find.byType(Dialog), findsNothing);
              } else {
                expect(picker.sources, isEmpty);
                if (outcome == 'error') {
                  expect(find.text(l10n.errorGeneral), findsOneWidget);
                } else {
                  expect(find.byType(OcrReadinessNotice), findsWidgets);
                  if (outcome == 'missing') {
                    expect(
                      find.text(l10n.ocrErrorOcrUnavailable),
                      findsWidgets,
                    );
                    expect(
                      find.text(l10n.ocrActionDownloadModel),
                      findsWidgets,
                    );
                  }
                  if (outcome == 'corrupt') {
                    expect(find.text(l10n.modelActionRedownload), findsWidgets);
                  }
                }
              }
            } finally {
              debugDefaultTargetPlatformOverride = null;
            }
          },
        );
      }
    }
  }

  testWidgets(
    'missing image disables unavailable slots but keeps stored text and Delete',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          attachmentStoreProvider.overrideWithValue(_MissingStore(db)),
          translateControllerProvider.overrideWith(_MissingTranslate.new),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      await tester.pumpWidget(
        l10nProviderHost(container, const TranslateScreen()),
      );
      await tester.pumpAndSettle();
      final l10n = AppLocalizationsEn();
      for (final label in [
        l10n.translateActionViewImage,
        l10n.drawSaveToDevice,
        l10n.actionRetry,
      ]) {
        expect(
          tester
              .widget<IconButton>(
                find.byWidgetPredicate(
                  (widget) => widget is IconButton && widget.tooltip == label,
                ),
              )
              .onPressed,
          isNull,
        );
      }
      await tester.tap(findTooltip(l10n.translateTitleText));
      await tester.pumpAndSettle();
      expect(find.text(_missing.resultText), findsOneWidget);
      // The picture text sheet the OCR tool shares (XC-71.14 A).
      expect(find.byType(PictureTextSheet), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(findTooltip(l10n.actionDelete).first);
      await tester.pumpAndSettle();
      expect(
        container
            .read(translateControllerProvider)
            .imageEntries
            .where((entry) => entry.id == _missing.id),
        isEmpty,
      );
      expect(find.text(l10n.translateImageMissing), findsNothing);
    },
  );
}
