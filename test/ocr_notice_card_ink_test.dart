import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// XC-73.3 A (owner, 2026-11-30): on an OCR card and on Translate's
/// picture card, the model notice's buttons (Download PP-OCRv6 model,
/// Redownload, Open settings during a download) are drawn on the card's
/// grey, where the accent read 4.31:1 in light, under the 4.5:1 the design
/// asks for 14 px text. They take the accent text colour, as Settings'
/// and Scribe's cards do (XC-32), and so does the OCR tool's card that adds
/// a picture, the same grey; the OCR page's own notice, on the white page,
/// keeps the accent.
class _Ocr extends OcrToolController {
  _Ocr(this.readiness);
  final ModelReadinessState readiness;

  @override
  OcrToolState build() => OcrToolState(
    entries: [
      OcrEntry(
        id: 'card',
        attachmentId: 'missing-picture',
        phase: OcrPhase.error,
        failure: OcrFailure.modelNotReady,
        modelReadiness: readiness,
      ),
    ],
  );
}

void main() {
  late AppDatabase db;

  setUp(() {
    OrtSupport.debugOverride(true);
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() async {
    OrtSupport.debugOverride(null);
    await db.close();
  });

  ProviderContainer containerFor(
    ModelReadinessState disk, {
    List<Override> overrides = const [],
  }) {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ocrInstallReadinessProvider.overrideWith((ref) => Future.value(disk)),
        ocrStatusProvider.overrideWith(
          (ref) => Future.value(
            disk.isReady ? OcrStatus.ready : OcrStatus.needsModel,
          ),
        ),
        ...overrides,
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  Future<void> pump(
    WidgetTester tester,
    ProviderContainer container,
    Widget screen, {
    required bool dark,
    bool busy = false,
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        screen,
        theme: dark ? AppTheme.dark() : AppTheme.light(),
      ),
    );
    if (busy) {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    } else {
      await tester.pumpAndSettle();
    }
  }

  /// The colour [label] is drawn in.
  Color inkOf(WidgetTester tester, String label) =>
      tester.renderObject<RenderParagraph>(find.text(label)).text.style!.color!;

  BuildContext contextOf(WidgetTester tester, String label) =>
      tester.element(find.text(label));

  void expectCardInk(WidgetTester tester, String label) {
    final context = contextOf(tester, label);
    final ink = inkOf(tester, label);
    expect(ink, context.appAccentText, reason: label);
    expect(ink, isNot(Theme.of(context).colorScheme.primary), reason: label);
    expect(
      contrastRatio(ink, context.appSurface),
      greaterThanOrEqualTo(4.5),
      reason: '$label on the card',
    );
  }

  final en = lookupAppLocalizations(const Locale('en'));

  for (final dark in [false, true]) {
    final look = dark ? 'dark' : 'light';

    testWidgets('an OCR card, $look: Download takes the accent text colour', (
      tester,
    ) async {
      const missing = ModelReadinessState.missing();
      final container = containerFor(
        missing,
        overrides: [
          ocrToolControllerProvider.overrideWith(() => _Ocr(missing)),
          ocrServiceProvider.overrideWithValue(
            OcrService(resolveModel: () async => null),
          ),
        ],
      );
      await pump(tester, container, const OcrScreen(), dark: dark);
      final download = find.descendant(
        of: find.byKey(const ValueKey('ocr-card-card')),
        matching: find.text(en.ocrActionDownloadModel),
      );
      expect(download, findsOneWidget);
      final context = tester.element(download);
      final ink = tester
          .renderObject<RenderParagraph>(download)
          .text
          .style!
          .color!;
      expect(ink, context.appAccentText);
      expect(contrastRatio(ink, context.appSurface), greaterThanOrEqualTo(4.5));

      // The card that adds a picture, at the list's end, is the same grey.
      final add = find.descendant(
        of: find.byKey(const ValueKey('ocr-add-card')),
        matching: find.text(en.ocrActionDownloadModel),
      );
      await tester.scrollUntilVisible(
        add,
        200,
        scrollable: find
            .ancestor(
              of: find.byKey(const ValueKey('ocr-card-card')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(add, findsOneWidget);
      expect(
        tester.renderObject<RenderParagraph>(add).text.style!.color,
        tester.element(add).appAccentText,
      );
    });

    testWidgets('an OCR card, $look: Redownload takes it too', (tester) async {
      const corrupt = ModelReadinessState.corrupt();
      final container = containerFor(
        corrupt,
        overrides: [
          ocrToolControllerProvider.overrideWith(() => _Ocr(corrupt)),
          ocrServiceProvider.overrideWithValue(
            OcrService(resolveModel: () async => null),
          ),
        ],
      );
      await pump(tester, container, const OcrScreen(), dark: dark);
      final redownload = find.descendant(
        of: find.byKey(const ValueKey('ocr-card-card')),
        matching: find.text(en.modelActionRedownload),
      );
      expect(redownload, findsOneWidget);
      final context = tester.element(redownload);
      expect(
        tester.renderObject<RenderParagraph>(redownload).text.style!.color,
        context.appAccentText,
      );
    });

    testWidgets("Translate's picture card, $look: Download, then Open "
        'settings while it downloads, take the accent text colour', (
      tester,
    ) async {
      final container = containerFor(
        const ModelReadinessState.missing(),
        overrides: [
          translateControllerProvider.overrideWith(TranslateController.new),
        ],
      );
      await pump(tester, container, const TranslateScreen(), dark: dark);
      final controller = container.read(translateControllerProvider.notifier);
      controller.addImageEntry();
      await tester.pumpAndSettle();
      final id = container
          .read(translateControllerProvider)
          .imageEntries
          .last
          .id;
      controller.state = container
          .read(translateControllerProvider)
          .copyWith(
            imageEntries: [
              for (final e
                  in container.read(translateControllerProvider).imageEntries)
                if (e.id == id)
                  e.copyWith(
                    attachmentId: 'missing-image',
                    phase: TranslatePhase.error,
                    error: en.translateErrorOcrUnavailable,
                    ocrReadiness: const ModelReadinessState.missing(),
                  )
                else
                  e,
            ],
          );
      await tester.pumpAndSettle();
      expectCardInk(tester, en.ocrActionDownloadModel);

      container.read(modelDownloadCoordinatorProvider.notifier).state = {
        OcrModelCatalog.ppOcrV6.id: ModelDownloadState(
          displayName: OcrModelCatalog.ppOcrV6.displayName,
          progress: const DownloadProgress(
            phase: DownloadPhase.downloading,
            fraction: 0.4,
          ),
        ),
      };
      await tester.pump();
      await tester.pump();
      expectCardInk(tester, en.actionOpenSettings);
      container.read(modelDownloadCoordinatorProvider.notifier).state = {};
      await tester.pumpAndSettle();
    });

    testWidgets("the OCR page's own notice, $look, keeps the accent", (
      tester,
    ) async {
      final container = containerFor(const ModelReadinessState.missing());
      await pump(tester, container, const OcrScreen(), dark: dark);
      final context = contextOf(tester, en.ocrActionDownloadModel);
      expect(
        inkOf(tester, en.ocrActionDownloadModel),
        Theme.of(context).colorScheme.primary,
      );
    });
  }
}
