// Right after PP-OCRv6's files land, the manager checks them again (about a
// second on a computer, likely longer on a phone) before it answers ready.
// The coordinator dropped its entry at once, so for that second the OCR row
// offered Download again (Resume and Discard after a resumed download) and
// the OCR tool and Translate said the model was needed, beside the "ready"
// toast. It now keeps the entry as Installing…, with nothing to cancel,
// until the refreshed readiness and list have answered, then shows the
// toast (owner, 2026-11-30, SET-57.6 A).
import 'dart:async';

import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/providers/ocr_models_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/notification/notification_service.dart';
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

/// A disk-free manager whose check of the new files waits on [check], as
/// the real one re-hashes the package before it answers ready.
class _SlowCheckManager extends OcrModelManager {
  _SlowCheckManager(super.repo);

  bool installed = false;

  /// While set, the disk check waits for it.
  Completer<void>? check;

  /// While set, the list waits for it.
  Completer<void>? listing;

  @override
  Future<OcrModelFiles?> resolve() async => installed
      ? const OcrModelFiles(detPath: 'det', recPath: 'rec', dict: [])
      : null;

  @override
  Future<OcrInstallReport> inspect(OcrModel model) async {
    await check?.future;
    return installed
        ? const OcrInstallReport(OcrInstallState.installed)
        : const OcrInstallReport(OcrInstallState.absent);
  }

  @override
  Future<List<OcrCatalogEntry>> catalog() async {
    await listing?.future;
    return [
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
  }

  @override
  Future<OcrDownloadOutcome> download(
    OcrModel model, {
    void Function(DownloadProgress progress)? onProgress,
    void Function()? beforeTransfer,
  }) async {
    onProgress?.call(
      DownloadProgress(
        phase: DownloadPhase.downloading,
        fraction: 0.5,
        receivedBytes: model.sizeBytes ~/ 2,
        totalBytes: model.sizeBytes,
      ),
    );
    // Its last word before the files go in place; the row then reads
    // Installing… whatever that word was.
    onProgress?.call(const DownloadProgress(phase: DownloadPhase.verifying));
    installed = true;
    // The files are in place; the next check of them, and the list, are
    // slow.
    check = Completer<void>();
    listing = Completer<void>();
    return OcrDownloadOutcome.installed;
  }
}

void main() {
  late AppDatabase db;
  late _SlowCheckManager manager;

  setUp(() {
    OrtSupport.debugOverride(true);
    db = AppDatabase(NativeDatabase.memory());
    manager = _SlowCheckManager(ProviderRepo(db));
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

  String? toast(ProviderContainer c) =>
      c.read(notificationServiceProvider.notifier).pendingToast?.notice.message;

  for (final checkFirst in [true, false]) {
    test('from the last progress to ready the readiness never says missing, '
        'and the toast waits for the check and the list (the '
        '${checkFirst ? 'check' : 'list'} answering first)', () async {
      final c = buildContainer();
      addTearDown(c.dispose);
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      final model = OcrModelCatalog.ppOcrV6;
      final seen = <ModelReadinessState>[];
      c.listen(
        ocrReadinessProvider,
        (_, next) => seen.add(ocrReadinessOrChecking(next)),
        fireImmediately: true,
      );
      expect(
        (await c.read(ocrInstallReadinessProvider.future)).readiness,
        ModelReadiness.missing,
      );
      final toasts = <String?>[];
      c.listen(notificationToastSignalProvider, (_, _) => toasts.add(toast(c)));

      final done = c
          .read(modelDownloadCoordinatorProvider.notifier)
          .download(
            kind: ModelDownloadKind.ocr,
            modelId: model.id,
            displayName: model.displayName,
          );
      // The download has returned; the check of its files is still running.
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(manager.check, isNotNull);
      expect(manager.check!.isCompleted, isFalse);
      final during = ocrReadinessOrChecking(c.read(ocrReadinessProvider));
      expect(during.readiness, ModelReadiness.installing);
      expect(during.remedy, isNot(ModelRemedy.download));
      expect(
        c.read(modelDownloadCoordinatorProvider)[model.id]?.progress?.phase,
        DownloadPhase.installing,
      );
      expect(
        c
            .read(modelDownloadCoordinatorProvider.notifier)
            .stopCallback(model.id),
        isNull,
        reason: 'nothing to cancel: the files are in place',
      );
      expect(toasts, isEmpty, reason: 'not ready yet');

      // One answers: the entry stays and the toast waits for the other.
      (checkFirst ? manager.check! : manager.listing!).complete();
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(c.read(modelDownloadCoordinatorProvider), contains(model.id));
      expect(toasts, isEmpty, reason: 'one of the two has not answered');

      (checkFirst ? manager.listing! : manager.check!).complete();
      await done;
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      final after = ocrReadinessOrChecking(c.read(ocrReadinessProvider));
      expect(after.readiness, ModelReadiness.ready);
      expect(c.read(modelDownloadCoordinatorProvider), isEmpty);
      expect(toasts, [en.modelDownloadReady(model.displayName)]);

      // From the first install phase on, never missing nor a download.
      final from = seen.indexWhere(
        (s) => s.readiness == ModelReadiness.installing,
      );
      expect(from, isNonNegative);
      for (final s in seen.skip(from)) {
        expect(s.readiness, isNot(ModelReadiness.missing), reason: '$seen');
        expect(s.remedy, isNot(ModelRemedy.download), reason: '$seen');
      }
    });
  }

  testWidgets('the OCR row offers no Download between Installing… and '
      'Installed', (tester) async {
    final c = buildContainer();
    addTearDown(c.dispose);
    final en = await AppLocalizations.delegate.load(const Locale('en'));
    await tester.pumpWidget(
      l10nProviderHost(c, const OcrModelsSection(), scaffold: true),
    );
    await tester.pumpAndSettle();
    expect(findTooltip(en.modelActionDownload), findsOneWidget);

    await tester.tap(findTooltip(en.modelActionDownload));
    for (var i = 0; i < 10; i++) {
      await tester.pump();
    }
    expect(manager.check, isNotNull);
    expect(manager.check!.isCompleted, isFalse);
    // The check runs: Installing…, nothing to stop, no Download, Resume or
    // Discard.
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
      expect(findTooltip(en.modelActionDownload), findsNothing);
      expect(find.text(en.modelActionResume), findsNothing);
      expect(findTooltip(en.modelActionDiscard), findsNothing);
      expect(find.byType(DownloadIndicator), findsNothing);
      expect(find.text(en.modelDownloadInstalling), findsOneWidget);
    }

    manager.check!.complete();
    manager.listing!.complete();
    await tester.pumpAndSettle();
    expect(findTooltip(en.modelActionDownload), findsNothing);
    expect(findTooltip(en.modelActionDelete), findsOneWidget);
    expect(find.text(en.modelDownloadInstalling), findsNothing);
    // The toast's time runs out.
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
  });
}
