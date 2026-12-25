import 'dart:io';

import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

/// A model manager whose disk inspection is scripted, so the readiness layer can
/// be driven through every state without staging ~45 MB of real model files.
class _ScriptedOcrModelManager extends OcrModelManager {
  _ScriptedOcrModelManager(super.repo);

  OcrInstallReport report = const OcrInstallReport(OcrInstallState.absent);

  /// Whether [resolve] can produce the model files — separate from [report] so
  /// the "package verified but files won't resolve" case can be reached.
  bool resolvable = false;

  Object? inspectError;

  int deleteCalls = 0;
  int downloadCalls = 0;

  @override
  Future<OcrInstallReport> inspect(OcrModel model) async {
    if (inspectError case final error?) throw error;
    return report;
  }

  @override
  Future<OcrModelFiles?> resolve() async => resolvable
      ? const OcrModelFiles(detPath: 'det', recPath: 'rec', dict: [])
      : null;

  @override
  Future<List<OcrCatalogEntry>> catalog() async => [
    OcrCatalogEntry(
      model: OcrModelCatalog.ppOcrV6,
      download: report.isInstalled
          ? ModelDownload(
              modelId: OcrModelCatalog.ppOcrV6.id,
              downloadUrl: '',
              status: ModelDownloadStatus.ready,
            )
          : null,
    ),
  ];

  @override
  Future<OcrDownloadOutcome> download(
    OcrModel model, {
    void Function(DownloadProgress progress)? onProgress,
    void Function()? beforeTransfer,
  }) async {
    downloadCalls++;
    report = const OcrInstallReport(OcrInstallState.installed);
    resolvable = true;
    return OcrDownloadOutcome.installed;
  }

  @override
  Future<void> delete(OcrModel model) async {
    deleteCalls++;
    report = const OcrInstallReport(OcrInstallState.absent);
    resolvable = false;
  }
}

void main() {
  // The coordinator's completion toast reaches WidgetsBinding; without this the
  // download future ends in a caught binding error instead of the success path.
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the manager classifies what is on disk, not just yes/no', () {
    late Directory root;
    late AppDatabase db;
    late OcrModelManager manager;

    setUp(() {
      root = Directory.systemTemp.createTempSync('ocr-readiness');
      PathProviderPlatform.instance = _Paths(root.path);
      db = AppDatabase(NativeDatabase.memory());
      manager = OcrModelManager(ProviderRepo(db));
    });

    tearDown(() async {
      await db.close();
      if (root.existsSync()) await root.delete(recursive: true);
    });

    Future<void> createSized(String name, int bytes) async {
      final file = File(
        p.join(root.path, 'ocr_models', OcrModelCatalog.ppOcrV6.id, name),
      );
      await file.parent.create(recursive: true);
      final handle = await file.open(mode: FileMode.write);
      await handle.truncate(bytes);
      await handle.close();
    }

    test('nothing on disk is absent — a first download, not damage', () async {
      final report = await manager.inspect(OcrModelCatalog.ppOcrV6);

      expect(report.state, OcrInstallState.absent);
      expect(report.isDamaged, isFalse);
      expect(report.isInstalled, isFalse);
    });

    test('a wrong-sized file is damaged, not absent', () async {
      final model = OcrModelCatalog.ppOcrV6;
      final spec = model.files.firstWhere((f) => f.name == 'ppocrv6_rec.onnx');
      await createSized(spec.name, spec.sizeBytes - 1);

      final report = await manager.inspect(model);

      expect(report.state, OcrInstallState.damaged);
      expect(
        report.detail,
        'ppocrv6_rec.onnx wrong size',
        reason: 'the failing file belongs in logs/diagnostics',
      );
      // The old boolean collapsed this into "not installed", which offered the
      // same bare Download for a model the user had already downloaded.
      expect(await manager.isInstalled(model), isFalse);
    });

    test('a right-sized file with untrusted bytes is damaged', () async {
      final model = OcrModelCatalog.ppOcrV6;
      for (final file in model.files) {
        await createSized(file.name, file.sizeBytes);
      }

      final report = await manager.inspect(model);

      expect(report.state, OcrInstallState.damaged);
      expect(report.detail, contains('checksum'));
    });

    test(
      'a partial file set is incomplete — debris to clear, not absent',
      () async {
        // A package with no mirror manifest (so size is the only check it can
        // fail) isolates the count logic: one of two declared files is present
        // and valid, which is a previous attempt that left something behind.
        const model = OcrModel(
          id: 'test-ocr-partial',
          displayName: 'Test package',
          version: 'v1',
          files: [
            OcrModelFile(name: 'a.onnx', sizeBytes: 8),
            OcrModelFile(name: 'b.onnx', sizeBytes: 8),
          ],
        );
        final present = File(
          p.join(root.path, 'ocr_models', model.id, 'a.onnx'),
        );
        await present.parent.create(recursive: true);
        await present.writeAsBytes(List.filled(8, 1));

        final report = await manager.inspect(model);

        expect(report.state, OcrInstallState.incomplete);
        expect(
          report.isDamaged,
          isTrue,
          reason:
              'leftovers must be discarded before a retry, so incomplete '
              'shares the damaged remedy',
        );
      },
    );

    test('a staging directory is invisible to the check', () async {
      final model = OcrModelCatalog.ppOcrV6;
      for (final file in model.files) {
        final staged = File(
          p.join(root.path, 'ocr_models', '${model.id}.download', file.name),
        );
        await staged.parent.create(recursive: true);
        final handle = await staged.open(mode: FileMode.write);
        await handle.truncate(file.sizeBytes);
        await handle.close();
      }

      expect(
        (await manager.inspect(model)).state,
        OcrInstallState.absent,
        reason: 'an in-flight download must not read as installed OR damaged',
      );
    });
  });

  group('the service reports typed readiness', () {
    late AppDatabase db;
    late _ScriptedOcrModelManager manager;

    setUp(() {
      OrtSupport.debugOverride(true);
      db = AppDatabase(NativeDatabase.memory());
      manager = _ScriptedOcrModelManager(ProviderRepo(db));
    });

    tearDown(() async {
      OrtSupport.debugOverride(null);
      await db.close();
    });

    OcrService service() => OcrService(
      resolveModel: manager.resolve,
      inspectModel: () => manager.inspect(OcrModelCatalog.ppOcrV6),
    );

    test(
      'an unsupported host short-circuits before touching the disk',
      () async {
        OrtSupport.debugOverride(false);
        manager
          ..report = const OcrInstallReport(OcrInstallState.installed)
          ..resolvable = true
          ..inspectError = StateError('must not be reached');

        final state = await service().readiness();

        expect(state.readiness, ModelReadiness.unsupported);
        expect(
          state.detail,
          contains('macOS'),
          reason: 'diagnostics should name the requirement that blocked it',
        );
      },
    );

    test('absent files report missing, with the download remedy', () async {
      final state = await service().readiness();

      expect(state.readiness, ModelReadiness.missing);
      expect(state.remedy, ModelRemedy.download);
    });

    test('damaged files report corrupt, with the re-download remedy', () async {
      manager.report = const OcrInstallReport(
        OcrInstallState.damaged,
        detail: 'ppocrv6_det.onnx wrong size',
      );

      final state = await service().readiness();

      expect(state.readiness, ModelReadiness.corrupt);
      expect(state.remedy, ModelRemedy.redownload);
      expect(state.detail, contains('ppocrv6_det.onnx'));
    });

    test(
      'a verified package that will not resolve is corrupt, not ready',
      () async {
        // Recognition also needs the bundled layout model + dictionary, which
        // resolve() stages. Reporting ready here would promise OCR that then
        // silently returns nothing.
        manager
          ..report = const OcrInstallReport(OcrInstallState.installed)
          ..resolvable = false;

        final state = await service().readiness();

        expect(state.readiness, ModelReadiness.corrupt);
        expect(state.detail, contains('resolve'));
      },
    );

    test('a verified, resolvable package is ready', () async {
      manager
        ..report = const OcrInstallReport(OcrInstallState.installed)
        ..resolvable = true;

      final state = await service().readiness();

      expect(state.readiness, ModelReadiness.ready);
      expect(state.remedy, ModelRemedy.none);
    });

    test(
      'an inspection that CANNOT run falls back to presence, never damage',
      () async {
        // A missing app-support dir or a permission error says nothing about the
        // model — claiming "damaged" would send the user to re-download good files.
        manager
          ..inspectError = const FileSystemException('no app support dir')
          ..resolvable = true;

        final state = await service().readiness();

        expect(state.readiness, ModelReadiness.ready);

        manager.resolvable = false;
        expect((await service().readiness()).readiness, ModelReadiness.missing);
      },
    );

    test('a service with no integrity source still answers presence', () async {
      final presenceOnly = OcrService(resolveModel: manager.resolve);

      expect(
        (await presenceOnly.readiness()).readiness,
        ModelReadiness.missing,
      );
      manager.resolvable = true;
      expect((await presenceOnly.readiness()).readiness, ModelReadiness.ready);
    });

    test('the coarse status stays derived from readiness', () async {
      final svc = service();
      expect(await svc.status(), OcrStatus.needsModel);

      manager.report = const OcrInstallReport(OcrInstallState.damaged);
      expect(
        await svc.status(),
        OcrStatus.needsModel,
        reason:
            'damaged is unusable and still fixed by downloading; the finer '
            'distinction lives in readiness()',
      );

      manager
        ..report = const OcrInstallReport(OcrInstallState.installed)
        ..resolvable = true;
      expect(await svc.status(), OcrStatus.ready);

      OrtSupport.debugOverride(false);
      expect(await svc.status(), OcrStatus.unsupported);
    });
  });

  group('the composed provider overlays an in-flight install on disk state', () {
    late AppDatabase db;
    late _ScriptedOcrModelManager manager;

    setUp(() {
      OrtSupport.debugOverride(true);
      db = AppDatabase(NativeDatabase.memory());
      manager = _ScriptedOcrModelManager(ProviderRepo(db));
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

    test('disk answers when nothing is in flight', () async {
      final container = buildContainer();
      addTearDown(container.dispose);

      await container.read(ocrInstallReadinessProvider.future);

      expect(
        container.read(ocrReadinessProvider).value?.readiness,
        ModelReadiness.missing,
      );
    });

    test('an in-flight install wins over a "missing" disk answer', () async {
      // Files land in a staging dir and are renamed into place only at the end,
      // so disk still says missing DURING the download — a screen reading disk
      // alone would show "not downloaded" beside a running progress bar.
      final container = buildContainer();
      addTearDown(container.dispose);
      await container.read(ocrInstallReadinessProvider.future);

      final coordinator = container.read(
        modelDownloadCoordinatorProvider.notifier,
      );
      // Drive the coordinator's own progress plumbing rather than faking state.
      final download = coordinator.download(
        kind: ModelDownloadKind.ocr,
        modelId: OcrModelCatalog.ppOcrV6.id,
        displayName: OcrModelCatalog.ppOcrV6.displayName,
      );

      expect(
        container.read(ocrReadinessProvider).value?.readiness,
        ModelReadiness.downloading,
        reason: 'a started download with no phase yet is still downloading',
      );

      await download;
      await container.read(ocrInstallReadinessProvider.future);
      expect(
        container.read(ocrReadinessProvider).value?.readiness,
        ModelReadiness.ready,
        reason: 'the coordinator invalidates the typed readiness on completion',
      );
    });

    test('unsupported beats anything in flight', () async {
      OrtSupport.debugOverride(false);
      final container = buildContainer();
      addTearDown(container.dispose);
      await container.read(ocrInstallReadinessProvider.future);

      final download = container
          .read(modelDownloadCoordinatorProvider.notifier)
          .download(
            kind: ModelDownloadKind.ocr,
            modelId: OcrModelCatalog.ppOcrV6.id,
            displayName: OcrModelCatalog.ppOcrV6.displayName,
          );

      expect(
        container.read(ocrReadinessProvider).value?.readiness,
        ModelReadiness.unsupported,
        reason:
            'telling the user "installing…" promises a capability that '
            'will never arrive on this host',
      );

      await download;
    });

    test('the loading gap reads as checking, never as missing', () {
      final container = buildContainer();
      addTearDown(container.dispose);

      // Read before the disk future settles — the first frame of a screen.
      final state = ocrReadinessOrChecking(
        container.read(ocrReadinessProvider),
      );

      expect(state.readiness, ModelReadiness.checking);
      expect(state.isReady, isFalse);
      expect(
        state.remedy,
        ModelRemedy.none,
        reason:
            'offering a download for a model we have not looked at yet is '
            'how a screen flashes the wrong verdict; offering Cancel would '
            'abort a download that does not exist',
      );
      expect(
        state.isBusy,
        isFalse,
        reason: 'no install is running, so nothing should animate',
      );
    });

    test('a failed readiness lookup falls back to the actionable state', () {
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          ocrModelManagerProvider.overrideWithValue(manager),
          ocrInstallReadinessProvider.overrideWith(
            (ref) => Future<ModelReadinessState>.error(
              StateError('readiness lookup failed'),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      // Settle the error into the provider.
      container.listen(ocrReadinessProvider, (_, _) {});

      return Future<void>.delayed(Duration.zero, () {
        final state = ocrReadinessOrChecking(
          container.read(ocrReadinessProvider),
        );

        expect(
          state.readiness,
          ModelReadiness.missing,
          reason:
              'the check has given up, so "still checking" would leave the '
              'user waiting forever; a download is at least actionable',
        );
      });
    });

    test('the redownload remedy discards before downloading', () async {
      manager.report = const OcrInstallReport(OcrInstallState.damaged);
      final container = buildContainer();
      addTearDown(container.dispose);
      await container.read(ocrInstallReadinessProvider.future);

      expect(
        container.read(ocrReadinessProvider).value?.remedy,
        ModelRemedy.redownload,
      );

      await container
          .read(modelDownloadCoordinatorProvider.notifier)
          .redownload(
            kind: ModelDownloadKind.ocr,
            modelId: OcrModelCatalog.ppOcrV6.id,
            displayName: OcrModelCatalog.ppOcrV6.displayName,
          );

      expect(
        manager.deleteCalls,
        1,
        reason:
            'starting a download over files the app has refused to trust '
            'would fail the install check for the same reason',
      );
      expect(manager.downloadCalls, 1);
      await container.read(ocrInstallReadinessProvider.future);
      expect(
        container.read(ocrReadinessProvider).value?.readiness,
        ModelReadiness.ready,
      );
    });
  });
}
