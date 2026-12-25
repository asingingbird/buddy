import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_settings.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _Ocr extends OcrService {
  _Ocr() : super(resolveModel: () async => null);
  var warms = 0;
  @override
  Future<void> prewarm() async {
    warms++;
  }
}

class _DeniedPicker extends ImagePickerPlatform {
  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    throw PlatformException(
      code: source == ImageSource.camera
          ? 'camera_access_denied'
          : 'photo_access_denied',
      message: 'private native details',
    );
  }

  @override
  Future<List<XFile>> getMultiImageWithOptions({
    MultiImagePickerOptions options = const MultiImagePickerOptions(),
  }) async {
    throw PlatformException(
      code: 'photo_access_denied',
      message: 'private native details',
    );
  }
}

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late _Ocr ocr;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    ocr = _Ocr();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ocrServiceProvider.overrideWithValue(ocr),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
      ],
    );
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  testWidgets('saved Vision engine does not prewarm local OCR on first visit', (
    tester,
  ) async {
    await container
        .read(settingsRepoProvider)
        .setString('ocr.engine', 'vision');
    await tester.pumpWidget(l10nProviderHost(container, const OcrScreen()));
    await tester.pumpAndSettle();
    expect(container.read(ocrEngineProvider), OcrEngineKind.vision);
    expect(ocr.warms, 0);
    expect(find.text(AppLocalizationsEn().modelSelect), findsOneWidget);
  });

  testWidgets(
    'Translate gallery denial displays localized permission remedy not raw OCR failure',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final previous = ImagePickerPlatform.instance;
      ImagePickerPlatform.instance = _DeniedPicker();
      addTearDown(() {
        ImagePickerPlatform.instance = previous;
        debugDefaultTargetPlatformOverride = null;
      });
      container.read(translateControllerProvider);
      await tester.pumpWidget(
        l10nProviderHost(container, const TranslateScreen()),
      );
      await tester.pumpAndSettle();
      await tester.tap(findTooltip(AppLocalizationsEn().ocrActionChooseImage));
      await tester.pumpAndSettle();
      final expected = AppLocalizationsEn().translateImagePermissionDenied;
      expect(find.text(expected), findsOneWidget);
      expect(find.textContaining('OCR failed:'), findsNothing);
      expect(find.textContaining('private native details'), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  for (final locale in [const Locale('en'), const Locale('zh')]) {
    for (final source in ['gallery', 'camera']) {
      testWidgets(
        'OCR $source denial shows transient remedy in ${locale.languageCode}',
        (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.android;
          final previous = ImagePickerPlatform.instance;
          ImagePickerPlatform.instance = _DeniedPicker();
          addTearDown(() {
            ImagePickerPlatform.instance = previous;
            debugDefaultTargetPlatformOverride = null;
          });
          try {
            await tester.pumpWidget(
              l10nProviderHost(container, const OcrScreen(), locale: locale),
            );
            await tester.pumpAndSettle();
            final l10n = lookupAppLocalizations(locale);
            await tester.tap(
              find.text(
                source == 'gallery'
                    ? l10n.ocrActionChooseImage
                    : l10n.ocrActionTakePhoto,
              ),
            );
            await tester.pumpAndSettle();
            expect(
              find.text(l10n.translateImagePermissionDenied),
              findsOneWidget,
            );
            expect(container.read(notificationServiceProvider), isEmpty);
            expect(find.textContaining('private native details'), findsNothing);
          } finally {
            debugDefaultTargetPlatformOverride = null;
          }
        },
      );
    }
  }
  testWidgets('older image card batch progress does not move the Image list', (
    tester,
  ) async {
    final ctl = container.read(translateControllerProvider.notifier);
    await tester.pumpWidget(
      l10nProviderHost(container, const TranslateScreen()),
    );
    await tester.pumpAndSettle();
    final entries = List.generate(
      8,
      (i) => ImageEntry(
        id: 'image-$i',
        attachmentId: 'missing-$i',
        phase: TranslatePhase.error,
        error: 'Failed card $i',
      ),
    );
    ctl.state = ctl.state.copyWith(imageEntries: entries);
    await tester.pumpAndSettle();
    // The filter field above the list has its own Scrollable; use the list's.
    final scrollable = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byType(ReorderableListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    scrollable.position.jumpTo(0);
    await tester.pump();
    final before = scrollable.position.pixels;
    ctl.state = ctl.state.copyWith(
      imageEntries: [
        entries.first.copyWith(
          phase: TranslatePhase.working,
          batchesDone: 1,
          batchesTotal: 3,
        ),
        ...entries.skip(1),
      ],
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(scrollable.position.pixels, before);
    expect(scrollable.position.maxScrollExtent, greaterThan(0));
  });

  testWidgets(
    'saved output language tags Kanji Japanese without retagging old Chinese',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1000, 1600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final ctl = container.read(translateControllerProvider.notifier);
      await tester.pumpWidget(
        l10nProviderHost(container, const TranslateScreen()),
      );
      await tester.pumpAndSettle();
      final savedJapanese = TranslationEntry.fromJson(
        const TranslationEntry(
          id: 'ja',
          source: 'weather',
          translation: '天気予報',
          translationLanguage: TranslateLang.ja,
        ).toJson(),
      );
      final savedChinese = TranslationEntry.fromJson(
        const TranslationEntry(
          id: 'zh',
          source: 'weather',
          translation: '天气预报',
          translationLanguage: TranslateLang.zh,
        ).toJson(),
      );
      ctl.state = ctl.state.copyWith(
        target: TranslateLang.ja,
        entries: [savedJapanese, savedChinese],
      );
      await tester.pumpAndSettle();
      final japanese = tester.widget<SelectableText>(
        find.byWidgetPredicate((w) => w is SelectableText && w.data == '天気予報'),
      );
      final chinese = tester.widget<SelectableText>(
        find.byWidgetPredicate((w) => w is SelectableText && w.data == '天气预报'),
      );
      expect(japanese.style?.locale, const Locale('ja', 'JP'));
      expect(japanese.style?.fontFamilyFallback, isNotEmpty);
      expect(chinese.style?.locale, isNull);
      expect(chinese.style?.fontFamilyFallback, isNull);
      ctl.setTarget(TranslateLang.zh);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<SelectableText>(
              find.byWidgetPredicate(
                (w) => w is SelectableText && w.data == '天気予報',
              ),
            )
            .style
            ?.locale,
        const Locale('ja', 'JP'),
      );
    },
  );
}
