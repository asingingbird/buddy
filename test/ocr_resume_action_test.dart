import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/features/providers/ocr_models_section.dart';
import 'package:buddy/features/settings/voice_models_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/notification/durable_removal.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _Actions extends ModelDownloadCoordinator {
  int downloads = 0;
  int discards = 0;

  @override
  Future<void> download({
    required ModelDownloadKind kind,
    required String modelId,
    required String displayName,
  }) async {
    downloads++;
  }

  @override
  Future<void> discard(ModelDownloadKind kind, String modelId) async {
    discards++;
  }

  @override
  Future<void> deferDiscard(ModelDownloadKind kind, String modelId) async {
    ref
        .read(deferredItemRemovalsProvider.notifier)
        .remove(
          '${kind.name}:$modelId',
          (_) => discard(kind, modelId),
          successMessage: ref
              .read(appLocalizationsProvider)
              .removalPartialDiscarded,
          failureMessage: ref
              .read(appLocalizationsProvider)
              .removalPartialFailed,
        );
  }
}

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late _Actions actions;
  var status = ModelDownloadStatus.failed;

  setUp(() {
    status = ModelDownloadStatus.failed;
    OrtSupport.debugOverride(true);
    db = AppDatabase(NativeDatabase.memory());
    actions = _Actions();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        modelDownloadCoordinatorProvider.overrideWith(() => actions),
        unusedSpeechModelsProvider.overrideWith((ref) async => const []),
        speechCatalogProvider.overrideWith((ref) async => const []),
        ocrInstallReadinessProvider.overrideWith(
          (ref) async => const ModelReadinessState.missing(),
        ),
        ocrCatalogProvider.overrideWith(
          (ref) async => [
            OcrCatalogEntry(
              model: OcrModelCatalog.ppOcrV6,
              download: ModelDownload(
                modelId: 'pp-ocrv6-small',
                downloadUrl: '',
                status: status,
                downloadedBytes: 8192,
              ),
            ),
          ],
        ),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    await db.close();
    OrtSupport.debugOverride(null);
  });

  testWidgets('Resume retries an interrupted OCR download without discarding', (
    tester,
  ) async {
    await tester.pumpWidget(
      l10nProviderHost(container, const OcrModelsSection()),
    );
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(OcrModelsSection));
    final l10n = AppLocalizations.of(context);

    await tester.tap(find.text(l10n.modelActionResume));
    await tester.pump();

    expect(actions.downloads, 1);
    expect(actions.discards, 0);
  });

  testWidgets(
    'orphaned downloading OCR row retains bytes and offers Resume and Discard',
    (tester) async {
      status = ModelDownloadStatus.downloading;
      await tester.pumpWidget(
        l10nProviderHost(container, const OcrModelsSection()),
      );
      await tester.pumpAndSettle();
      final l10n = AppLocalizations.of(
        tester.element(find.byType(OcrModelsSection)),
      );
      expect(find.text(l10n.modelActionResume), findsOneWidget);
      expect(findTooltip(l10n.modelActionDiscard), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(
        (await container.read(
          ocrCatalogProvider.future,
        )).single.download!.downloadedBytes,
        8192,
      );
      await tester.tap(find.text(l10n.modelActionResume));
      await tester.pump();
      expect(actions.downloads, 1);
      expect(actions.discards, 0);
    },
  );

  testWidgets(
    'OCR Discard confirms permanent loss and Cancel retains progress',
    (tester) async {
      await tester.pumpWidget(
        l10nProviderHost(container, const OcrModelsSection()),
      );
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(OcrModelsSection));
      final l10n = AppLocalizations.of(context);

      await tester.tap(findTooltip(l10n.modelActionDiscard));
      await tester.pumpAndSettle();
      expect(actions.discards, 0);
      expect(find.text(l10n.confirmDiscardPartialBody), findsOneWidget);
      expect(find.text(l10n.modelCancelDownloadConfirmBody), findsNothing);
      await tester.tap(find.widgetWithText(TextButton, l10n.actionCancel));
      await tester.pumpAndSettle();
      expect(actions.discards, 0);
      await tester.tap(findTooltip(l10n.modelActionDiscard));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(FilledButton, l10n.modelActionDiscard),
      );
      await tester.pumpAndSettle();
      expect(actions.discards, 0, reason: 'Undo retains progress until expiry');
      expect(findTooltip(l10n.modelActionDiscard), findsNothing);
      await tester.tap(find.text(l10n.actionUndo));
      await tester.pumpAndSettle();
      expect(actions.discards, 0);
      expect(findTooltip(l10n.modelActionDiscard), findsOneWidget);
      await tester.tap(findTooltip(l10n.modelActionDiscard));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(FilledButton, l10n.modelActionDiscard),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 9));
      await tester.pumpAndSettle();

      expect(actions.discards, 1);
      expect(actions.downloads, 0);
    },
  );

  testWidgets(
    'Speech Discard confirms permanent loss and Cancel retains progress',
    (tester) async {
      final model = SpeechModelCatalog.all.first;
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          SingleChildScrollView(
            child: VoiceModelsSection(
              catalog: AsyncData([
                CatalogEntry(
                  model: model,
                  download: ModelDownload(
                    modelId: model.id,
                    downloadUrl: model.downloadUrl,
                    status: ModelDownloadStatus.failed,
                    downloadedBytes: 8192,
                  ),
                ),
              ]),
            ),
          ),
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
      final l10n = AppLocalizations.of(
        tester.element(find.byType(VoiceModelsSection)),
      );
      await tester.tap(findTooltip(l10n.modelActionDiscard));
      await tester.pumpAndSettle();
      expect(actions.discards, 0);
      expect(
        find.text(l10n.confirmDiscardPartialTitle(model.displayName)),
        findsOneWidget,
      );
      expect(find.text(l10n.confirmDiscardPartialBody), findsOneWidget);
      expect(find.text(l10n.modelCancelDownloadConfirmBody), findsNothing);
      await tester.tap(find.widgetWithText(TextButton, l10n.actionCancel));
      await tester.pumpAndSettle();
      expect(actions.discards, 0);
      await tester.tap(findTooltip(l10n.modelActionDiscard));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(FilledButton, l10n.modelActionDiscard),
      );
      await tester.pumpAndSettle();
      expect(actions.discards, 0, reason: 'Undo retains progress until expiry');
      expect(findTooltip(l10n.modelActionDiscard), findsNothing);
      await tester.tap(find.text(l10n.actionUndo));
      await tester.pumpAndSettle();
      expect(actions.discards, 0);
      expect(findTooltip(l10n.modelActionDiscard), findsOneWidget);
      await tester.tap(findTooltip(l10n.modelActionDiscard));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(FilledButton, l10n.modelActionDiscard),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 9));
      await tester.pumpAndSettle();
      expect(actions.discards, 1);
      expect(actions.downloads, 0);
    },
  );
}
