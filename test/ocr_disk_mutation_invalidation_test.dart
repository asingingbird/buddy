import 'dart:async';

import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/features/providers/ocr_models_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/widgets/download_indicator.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// Every OCR entry surface (Providers & Models, the OCR tool, Image
/// Translate) reads readiness through [ocrInstallReadinessProvider] (directly,
/// or via the composed `ocrReadinessProvider`, or via the derived
/// [ocrStatusProvider]) — a cached app-scoped `FutureProvider` that never
/// re-runs on its own. A disk-state mutation (install, remove, discard) MUST
/// invalidate it alongside [ocrCatalogProvider], or a retained OCR/Image
/// Translate screen keeps showing the pre-mutation readiness.
///
/// These tests drive the real [ocrCatalogProvider]/[ocrStatusProvider]/
/// [ocrInstallReadinessProvider] wiring — only [ocrModelManagerProvider] is
/// swapped for a disk-free fake — so a regression that drops any invalidate
/// call fails here first.
class _FakeOcrModelManager extends OcrModelManager {
  _FakeOcrModelManager(super.repo);

  /// Stands in for "the files are on disk and match the manifest".
  bool installed = false;

  int deleteCalls = 0;

  @override
  Future<OcrModelFiles?> resolve() async => installed
      ? const OcrModelFiles(detPath: 'det', recPath: 'rec', dict: [])
      : null;

  /// The typed disk classification the readiness layer reads. Kept in step with
  /// [installed] so the fake can't describe a state the real manager couldn't.
  @override
  Future<OcrInstallReport> inspect(OcrModel model) async => installed
      ? const OcrInstallReport(OcrInstallState.installed)
      : const OcrInstallReport(OcrInstallState.absent);

  /// As the real list answers: a ready row, its bytes and folder recorded,
  /// while the package is on disk, and none once its files are deleted.
  @override
  Future<List<OcrCatalogEntry>> catalog() async => [
    OcrCatalogEntry(
      model: OcrModelCatalog.ppOcrV6,
      download: installed
          ? ModelDownload(
              modelId: OcrModelCatalog.ppOcrV6.id,
              downloadUrl: '',
              status: ModelDownloadStatus.ready,
              extractSubpath: 'ocr_models/${OcrModelCatalog.ppOcrV6.id}',
              downloadedBytes: OcrModelCatalog.ppOcrV6.sizeBytes,
              totalBytes: OcrModelCatalog.ppOcrV6.sizeBytes,
            )
          : null,
    ),
  ];

  /// When set, a download reports 1 % and waits here, then stops.
  Completer<void>? hold;

  @override
  Future<OcrDownloadOutcome> download(
    OcrModel model, {
    void Function(DownloadProgress progress)? onProgress,
    void Function()? beforeTransfer,
  }) async {
    if (hold case final hold?) {
      onProgress?.call(
        DownloadProgress(
          phase: DownloadPhase.downloading,
          fraction: 0.01,
          receivedBytes: model.sizeBytes ~/ 100,
          totalBytes: model.sizeBytes,
        ),
      );
      await hold.future;
      return OcrDownloadOutcome.cancelled;
    }
    installed = true;
    return OcrDownloadOutcome.installed;
  }

  @override
  Future<void> delete(OcrModel model) async {
    installed = false;
    deleteCalls++;
  }

  @override
  Future<void> deleteFiles(OcrModel model) => delete(model);
}

void main() {
  late AppDatabase db;
  late _FakeOcrModelManager manager;

  setUp(() {
    // Off macOS 15.5+ (or off macOS entirely) this is already true; pinning it
    // keeps the test independent of the host running it.
    OrtSupport.debugOverride(true);
    db = AppDatabase(NativeDatabase.memory());
    manager = _FakeOcrModelManager(ProviderRepo(db));
  });

  tearDown(() async {
    OrtSupport.debugOverride(null);
    await db.close();
  });

  ProviderContainer buildContainer() => ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      ocrModelManagerProvider.overrideWithValue(manager),
    ],
  );

  test(
    'a completed OCR install invalidates both the catalog and readiness',
    () async {
      final container = buildContainer();
      addTearDown(container.dispose);

      // Force ocrStatusProvider to build + cache its pre-install answer, the
      // same as a screen that was already mounted (or retained) before the
      // download completed.
      expect(
        await container.read(ocrStatusProvider.future),
        OcrStatus.needsModel,
      );
      expect(
        (await container.read(ocrCatalogProvider.future)).single.isInstalled,
        isFalse,
      );

      await container
          .read(modelDownloadCoordinatorProvider.notifier)
          .download(
            kind: ModelDownloadKind.ocr,
            modelId: OcrModelCatalog.ppOcrV6.id,
            displayName: OcrModelCatalog.ppOcrV6.displayName,
          );

      expect(
        await container.read(ocrStatusProvider.future),
        OcrStatus.ready,
        reason:
            'the coordinator must invalidate ocrStatusProvider on a '
            'completed download, not just ocrCatalogProvider',
      );
      expect(
        (await container.read(ocrCatalogProvider.future)).single.isInstalled,
        isTrue,
      );
      expect(
        (await container.read(ocrInstallReadinessProvider.future)).readiness,
        ModelReadiness.ready,
        reason:
            'the typed readiness is its own cached provider, so a completed '
            'download must invalidate it too — a screen rendering the typed '
            'contract would otherwise stay on the pre-install verdict',
      );
    },
  );

  test(
    'discarding an OCR download invalidates both the catalog and readiness',
    () async {
      manager.installed = true;
      final container = buildContainer();
      addTearDown(container.dispose);

      expect(await container.read(ocrStatusProvider.future), OcrStatus.ready);

      await container
          .read(modelDownloadCoordinatorProvider.notifier)
          .discard(ModelDownloadKind.ocr, OcrModelCatalog.ppOcrV6.id);

      expect(manager.deleteCalls, 1);
      expect(
        await container.read(ocrStatusProvider.future),
        OcrStatus.needsModel,
        reason: 'discard must invalidate ocrStatusProvider too',
      );
      expect(
        (await container.read(ocrCatalogProvider.future)).single.isInstalled,
        isFalse,
      );
    },
  );

  testWidgets(
    'removing an installed OCR model invalidates readiness for retained '
    'OCR tool / Image Translate screens',
    (tester) async {
      manager.installed = true;
      final container = buildContainer();
      addTearDown(container.dispose);

      // Cache the pre-removal (ready) answer first — this is exactly the
      // window a retained screen left stale before the fix.
      expect(await container.read(ocrStatusProvider.future), OcrStatus.ready);

      await tester.pumpWidget(
        l10nProviderHost(container, const OcrModelsSection(), scaffold: true),
      );
      await tester.pumpAndSettle();

      final en = await AppLocalizations.delegate.load(const Locale('en'));
      expect(findTooltip(en.modelActionDelete), findsOneWidget);
      await tester.tap(findTooltip(en.modelActionDelete));
      await tester.pumpAndSettle();
      // Removing a downloaded model asks first (XC-01); nothing is deleted
      // until it is confirmed.
      expect(manager.deleteCalls, 0);
      await tester.tap(find.widgetWithText(FilledButton, en.actionDelete));
      await tester.pumpAndSettle();
      expect(manager.deleteCalls, 0, reason: 'Undo still retains the package');
      expect(
        await container.read(ocrStatusProvider.future),
        OcrStatus.needsModel,
      );
      await tester.pump(const Duration(seconds: 9));
      await tester.pumpAndSettle();

      expect(manager.deleteCalls, 1);
      expect(findTooltip('Delete'), findsNothing);
      expect(find.text(en.errorGeneral), findsNothing);
      expect(
        await container.read(ocrStatusProvider.future),
        OcrStatus.needsModel,
        reason:
            'the Remove action must invalidate ocrStatusProvider so a '
            'retained OCR/Image Translate screen stops reading stale '
            'readiness',
      );
    },
  );

  // REG-315 line 5: since 867dcc3f the OCR list no longer re-reads when a
  // pending removal ends, and the card's commit only deleted the files, so
  // the list kept the deleted package's ready row until the next download
  // ended: View details showed its folder, and the next download's Stop
  // took the row's 100 % and asked to discard from its first byte.
  testWidgets('a committed Delete re-reads the OCR list: no download record, '
      'no path in View details, and the next download asks to stop only '
      'past 5 %', (tester) async {
    manager.installed = true;
    final container = buildContainer();
    addTearDown(container.dispose);
    final en = await AppLocalizations.delegate.load(const Locale('en'));
    final model = OcrModelCatalog.ppOcrV6;

    await tester.pumpWidget(
      l10nProviderHost(container, const OcrModelsSection(), scaffold: true),
    );
    await tester.pumpAndSettle();
    expect(
      container.read(ocrCatalogProvider).value!.single.download,
      isNotNull,
    );

    await tester.tap(findTooltip(en.modelActionDelete));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, en.actionDelete));
    await tester.pumpAndSettle();
    // The Undo window closes and the delete commits.
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
    expect(manager.deleteCalls, 1);
    expect(
      container.read(ocrCatalogProvider).value!.single.download,
      isNull,
      reason: "the list forgets the deleted package's record",
    );

    await tester.tap(findTooltip(en.modelActionViewDetails));
    await tester.pumpAndSettle();
    expect(
      find.text('ocr_models/${model.id}', findRichText: true),
      findsNothing,
      reason: "the deleted package's folder",
    );
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();

    // Download again: 1 % in, Stop discards 1 %, so it asks nothing.
    final hold = manager.hold = Completer<void>();
    await tester.tap(findTooltip(en.modelActionDownload));
    await tester.pump();
    await tester.pump();
    final indicator = tester.widget<DownloadIndicator>(
      find.byType(DownloadIndicator),
    );
    expect(indicator.discards, closeTo(0.01, 1e-9));

    hold.complete();
    container
        .read(modelDownloadCoordinatorProvider.notifier)
        .cancel(ModelDownloadKind.ocr, model.id);
    await tester.pumpAndSettle();
  });
}
