import 'dart:async';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/features/providers/ocr_models_section.dart';
import 'package:buddy/features/settings/voice_models_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/mirror/mirror_probe.dart';
import 'package:buddy/services/models/mirror/mirror_resolver.dart';
import 'package:buddy/services/models/mirror/mirror_selector.dart';
import 'package:buddy/services/models/mirror/mirror_source.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'support/tooltip_finder.dart';

/// Round 78 (the seventeenth review's fix round): model downloads.
/// APP-22, REG-284 line 6, SPEECH-38 lines 9, 10 and 11.

final _sense = SpeechModelCatalog.byId('sherpa-sensevoice-int8')!;

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

/// Resolves every model to [bytes], optionally held at [gate] the way the
/// real mirror lookup holds a resumed download in "Preparing…".
class _Resolver extends MirrorResolver {
  _Resolver(this.bytes, {this.gate});
  final List<int> bytes;
  final Completer<void>? gate;
  var calls = 0;

  Future<ResolvedDownload> _resolve() async {
    calls++;
    await gate?.future;
    return ResolvedDownload(
      urls: const ['http://mirror.invalid/model'],
      expectedBytes: bytes.length,
      sha256: sha256.convert(bytes).toString(),
    );
  }

  @override
  Future<ResolvedDownload> resolveSingle({required String catalogId}) =>
      _resolve();

  @override
  Future<ResolvedDownload> resolveFile({
    required String catalogId,
    required String relPath,
  }) => _resolve();
}

/// Serves [bytes] in full for every request and counts them.
class _Adapter implements HttpClientAdapter {
  _Adapter(this.bytes);
  final List<int> bytes;
  final ranges = <String?>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    ranges.add(options.headers[HttpHeaders.rangeHeader] as String?);
    return ResponseBody.fromBytes(bytes, 200);
  }

  @override
  void close({bool force = false}) {}
}

/// Holds every request as if still connecting, until it is cancelled.
class _HeldAdapter implements HttpClientAdapter {
  final connecting = Completer<void>();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (!connecting.isCompleted) connecting.complete();
    await (cancelFuture ?? Completer<void>().future);
    throw DioException(requestOptions: options, type: DioExceptionType.cancel);
  }

  @override
  void close({bool force = false}) {}
}

List<int> _archive(Map<String, String> files) {
  final archive = Archive();
  for (final MapEntry(key: name, value: text) in files.entries) {
    archive.addFile(ArchiveFile(name, text.length, text.codeUnits));
  }
  return BZip2Encoder().encode(TarEncoder().encode(archive));
}

/// An interrupted download's row: 90% of Qwen3 0.6B's archive on disk.
ModelDownload _interrupted(String modelId) => ModelDownload(
  modelId: modelId,
  downloadUrl: 'https://example.invalid/model',
  status: ModelDownloadStatus.failed,
  downloadedBytes: 790832180,
  totalBytes: 878702423,
);

/// Downloads with a live Stop, in whatever state each test sets.
class _Coordinator extends ModelDownloadCoordinator {
  _Coordinator(this.initial);
  final Map<String, ModelDownloadState> initial;
  int stops = 0;

  @override
  Map<String, ModelDownloadState> build() {
    super.build();
    return initial;
  }

  @override
  void Function()? stopCallback(String modelId) =>
      () => stops++;
}

class _RealHttp extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppLocalizations en;
  late AppDatabase db;

  setUpAll(() async {
    en = await AppLocalizations.delegate.load(const Locale('en'));
  });
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() async => db.close());

  group('APP-22: Stop asks whenever more than 5% of the model would go', () {
    tearDown(() => OrtSupport.debugOverride(null));

    /// Taps a row's Stop and reports whether it asked; a dialog is confirmed.
    Future<({bool asked, int stops})> stop(
      WidgetTester tester, {
      required bool ocr,
      DownloadProgress? progress,
      ModelDownload? row,
    }) async {
      OrtSupport.debugOverride(true);
      final id = ocr ? OcrModelCatalog.ppOcrV6.id : _sense.id;
      final coordinator = _Coordinator({
        id: ModelDownloadState(displayName: 'Model', progress: progress),
      });
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          modelDownloadCoordinatorProvider.overrideWith(() => coordinator),
          unusedSpeechModelsProvider.overrideWith((ref) async => const []),
          speechCatalogProvider.overrideWith(
            (ref) async => [CatalogEntry(model: _sense, download: row)],
          ),
          ocrInstallReadinessProvider.overrideWith(
            (ref) async => const ModelReadinessState.missing(),
          ),
          ocrCatalogProvider.overrideWith(
            (ref) async => [
              OcrCatalogEntry(model: OcrModelCatalog.ppOcrV6, download: row),
            ],
          ),
        ],
      );
      addTearDown(c.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SingleChildScrollView(
                child: ocr
                    ? const OcrModelsSection()
                    : const VoiceModelsSection(),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.tap(findTooltip(en.actionStop));
      await tester.pump(const Duration(milliseconds: 300));
      final asked = find.byType(AlertDialog).evaluate().isNotEmpty;
      if (asked) {
        await tester.tap(
          find.widgetWithText(
            FilledButton,
            en.modelCancelDownloadConfirmAction,
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
      }
      final stops = coordinator.stops;
      await tester.pumpWidget(const SizedBox.shrink());
      return (asked: asked, stops: stops);
    }

    const moving = DownloadProgress(
      phase: DownloadPhase.downloading,
      fraction: 0.42,
      receivedBytes: 42,
      totalBytes: 100,
    );

    testWidgets('downloading at 42% asks (unchanged)', (tester) async {
      final result = await stop(tester, ocr: false, progress: moving);
      expect(result, (asked: true, stops: 1));
    });

    for (final phase in [DownloadPhase.verifying, DownloadPhase.extracting]) {
      testWidgets('a speech model ${phase.name} asks before Stop discards it', (
        tester,
      ) async {
        final result = await stop(
          tester,
          ocr: false,
          progress: DownloadProgress(phase: phase),
        );
        expect(result, (asked: true, stops: 1));
      });
    }

    testWidgets('a resumed download still preparing at 90% on disk asks', (
      tester,
    ) async {
      final result = await stop(
        tester,
        ocr: false,
        row: _interrupted(_sense.id),
      );
      expect(result, (asked: true, stops: 1));
    });

    testWidgets('an OCR model verifying asks before Stop discards it', (
      tester,
    ) async {
      final result = await stop(
        tester,
        ocr: true,
        progress: const DownloadProgress(phase: DownloadPhase.verifying),
      );
      expect(result, (asked: true, stops: 1));
    });

    testWidgets('a fresh download at 3% stops without asking', (tester) async {
      final result = await stop(
        tester,
        ocr: false,
        progress: const DownloadProgress(
          phase: DownloadPhase.downloading,
          fraction: 0.03,
          receivedBytes: 3,
          totalBytes: 100,
        ),
      );
      expect(result, (asked: false, stops: 1));
    });
  });

  group('manager and mirror', () {
    late Directory support;
    late ProviderRepo repo;

    const archiveModel = SpeechModel(
      id: 'r78-archive',
      kind: ModelKind.stt,
      family: 'test',
      displayName: 'R78 archive',
      summary: 'test',
      downloadUrl: 'https://example.invalid/r78-top.tar.bz2',
      sizeBytes: 0,
    );
    const multiFileModel = SpeechModel(
      id: 'r78-multi',
      kind: ModelKind.stt,
      family: 'test',
      displayName: 'R78 multi-file',
      summary: 'test',
      sizeBytes: 4,
      files: [ModelFile(relPath: 'model.bin', url: '', sizeBytes: 4)],
    );

    setUp(() {
      support = Directory.systemTemp.createTempSync('r78-models');
      PathProviderPlatform.instance = _Paths(support.path);
      repo = ProviderRepo(db);
    });
    tearDown(() async {
      if (support.existsSync()) await support.delete(recursive: true);
    });
    test(
      'REG-284.6b A Pause during extraction finishes and installs',
      () async {
        final bytes = _archive({
          'model/tokens.txt': 'tokens',
          'model/model.int8.onnx': 'model',
        });
        final mgr = SpeechModelManager(
          repo,
          resolver: _Resolver(bytes),
          dio: Dio()..httpClientAdapter = _Adapter(bytes),
        );
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            speechModelManagerProvider.overrideWithValue(mgr),
          ],
        );
        addTearDown(c.dispose);
        var paused = false;
        final sub = c.listen(modelDownloadCoordinatorProvider, (
          previous,
          next,
        ) {
          if (!paused &&
              next[_sense.id]?.progress?.phase == DownloadPhase.extracting) {
            paused = true;
            c
                .read(modelDownloadCoordinatorProvider.notifier)
                .pause(ModelDownloadKind.speech, _sense.id);
          }
        });
        addTearDown(sub.close);
        await c
            .read(modelDownloadCoordinatorProvider.notifier)
            .download(
              kind: ModelDownloadKind.speech,
              modelId: _sense.id,
              displayName: _sense.displayName,
            );
        expect(paused, isTrue);
        expect(
          (await repo.downloadFor(_sense.id))?.status,
          ModelDownloadStatus.ready,
        );
        expect(await mgr.installedDirFor(_sense.id), isNotNull);
        expect(
          c.read(modelDownloadCoordinatorProvider).containsKey(_sense.id),
          isFalse,
        );
      },
    );

    Matcher keeps(ModelDownload row) => isA<ModelDownload>()
        .having((d) => d.status, 'status', ModelDownloadStatus.failed)
        .having(
          (d) => d.downloadedBytes,
          'downloadedBytes',
          row.downloadedBytes,
        )
        .having((d) => d.totalBytes, 'totalBytes', row.totalBytes);

    group('REG-284 line 6 (a): Pause while preparing keeps the Interrupted '
        'row', () {
      for (final model in [archiveModel, multiFileModel]) {
        // Multi-file totals come from the catalog: 3 of its 4 bytes on disk.
        ModelDownload interrupted() => model.isMultiFile
            ? _interrupted(
                model.id,
              ).copyWith(downloadedBytes: 3, totalBytes: () => 4)
            : _interrupted(model.id);

        test('${model.id}: a cancel during the first step keeps it', () async {
          final previous = interrupted();
          await repo.upsertDownload(previous);
          final mgr = SpeechModelManager(repo, resolver: _Resolver([1, 2]));

          final attempt = mgr.download(model);
          mgr.cancel(model.id);
          await attempt;

          expect(await repo.downloadFor(model.id), keeps(previous));
        });

        test(
          '${model.id}: a cancel during the mirror lookup keeps it',
          () async {
            final previous = interrupted();
            await repo.upsertDownload(previous);
            final gate = Completer<void>();
            final resolver = _Resolver([1, 2, 3, 4], gate: gate);
            final adapter = _Adapter([1, 2, 3, 4]);
            final mgr = SpeechModelManager(
              repo,
              resolver: resolver,
              dio: Dio()..httpClientAdapter = adapter,
            );

            final attempt = mgr.download(model);
            while (resolver.calls == 0) {
              await Future<void>.delayed(const Duration(milliseconds: 5));
            }
            mgr.cancel(model.id);
            gate.complete();
            await attempt;

            expect(await repo.downloadFor(model.id), keeps(previous));
            expect(adapter.ranges, isEmpty, reason: 'nothing was fetched');
          },
        );
      }
    });

    test('SPEECH-38 line 13: while an archive download connects, its record '
        'keeps the interrupted bytes, so Stop still asks', () async {
      final previous = _interrupted(archiveModel.id);
      await repo.upsertDownload(previous);
      final adapter = _HeldAdapter();
      final mgr = SpeechModelManager(
        repo,
        resolver: _Resolver([1, 2, 3, 4]),
        dio: Dio()..httpClientAdapter = adapter,
      );

      final attempt = mgr.download(archiveModel);
      await adapter.connecting.future;
      final connecting = await repo.downloadFor(archiveModel.id);
      expect(connecting?.status, ModelDownloadStatus.downloading);
      expect(connecting?.downloadedBytes, previous.downloadedBytes);
      expect(connecting?.totalBytes, previous.totalBytes);
      expect(connecting?.progress, greaterThan(0.05));

      mgr.cancel(archiveModel.id);
      await attempt;
      expect(await repo.downloadFor(archiveModel.id), keeps(previous));
    });

    test('SPEECH-38 line 9: a disk failure while extracting keeps the '
        'verified archive, so Resume does not fetch it again', () async {
      // The second entry's parent is a file: writing it fails with ENOTDIR,
      // a FileSystemException like a full disk's ENOSPC.
      final bytes = _archive({'r78-top/a': 'x', 'r78-top/a/b': 'y'});
      final adapter = _Adapter(bytes);
      final mgr = SpeechModelManager(
        repo,
        resolver: _Resolver(bytes),
        dio: Dio()..httpClientAdapter = adapter,
      );
      final archive = File(
        '${support.path}/speech_models/'
        '${archiveModel.id}.${archiveModel.family}.tar.bz2',
      );

      await expectLater(
        mgr.download(archiveModel),
        throwsA(isA<FileSystemException>()),
      );
      expect(archive.existsSync(), isTrue, reason: 'verified archive kept');
      expect(
        (await repo.downloadFor(archiveModel.id))?.status,
        ModelDownloadStatus.failed,
      );

      await expectLater(
        mgr.download(archiveModel),
        throwsA(isA<FileSystemException>()),
      );
      expect(adapter.ranges, hasLength(1), reason: 'Resume fetched nothing');
    });

    test('SPEECH-38 line 10: a folder that cannot be deleted throws and keeps '
        'the row, rather than reading as Installed again', () async {
      final folder = Directory('${support.path}/speech_models/r78-top');
      final locked = Directory('${folder.path}/locked')
        ..createSync(recursive: true);
      File('${locked.path}/weights.bin').writeAsStringSync('weights');
      await Process.run('chmod', ['0555', locked.path]);
      addTearDown(() => Process.run('chmod', ['0755', locked.path]));
      await repo.upsertDownload(
        const ModelDownload(
          modelId: 'r78-archive',
          downloadUrl: '',
          status: ModelDownloadStatus.ready,
          extractSubpath: 'speech_models/r78-top',
        ),
      );
      final mgr = SpeechModelManager(repo, resolver: _Resolver(const []));

      await expectLater(
        mgr.deleteFiles(archiveModel.id),
        throwsA(isA<FileSystemException>()),
      );
      expect(
        (await repo.downloadFor(archiveModel.id))?.status,
        ModelDownloadStatus.ready,
      );
    });

    group(
      'SPEECH-38 line 11: the mirror probe and a 200 with Content-Range',
      () {
        Future<MirrorProbe> probe(String contentRange) async {
          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          addTearDown(() => server.close(force: true));
          server.listen((request) async {
            request.response.headers.set(
              HttpHeaders.contentRangeHeader,
              contentRange,
            );
            request.response.add('buddy model bytes'.codeUnits);
            await request.response.close();
          });
          // The test binding answers every HttpClient request with a 400;
          // the probe needs the real one to reach the loopback host.
          return HttpOverrides.runWithHttpOverrides(
            () => probeMirror(
              MirrorSource(
                host: MirrorHost.modelScopeAi,
                url: 'http://127.0.0.1:${server.port}/vocab.json',
              ),
              17,
            ),
            _RealHttp(),
          );
        }

        test('a 200 whose Content-Range starts at the byte asked for is '
            'usable', () async {
          final result = await probe('bytes 0-16/17');
          expect(result.usable, isTrue);
          expect(result.totalBytes, 17);
        });

        test('a 200 whose Content-Range starts elsewhere is not', () async {
          expect((await probe('bytes 5-16/17')).usable, isFalse);
        });

        test('a 200 carrying the whole file is timed on its first 64 KiB, '
            'not downloaded', () async {
          const chunk = 64 * 1024;
          const chunks = 400; // 25 MiB, 8 s at the pace below
          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          addTearDown(() => server.close(force: true));
          server.listen((request) async {
            request.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes 0-${chunk * chunks - 1}/${chunk * chunks}',
            );
            try {
              for (var i = 0; i < chunks; i++) {
                request.response.add(List.filled(chunk, 7));
                await request.response.flush();
                await Future<void>.delayed(const Duration(milliseconds: 20));
              }
              await request.response.close();
            } catch (_) {
              // The probe hung up, as it should.
            }
          });
          final watch = Stopwatch()..start();
          final result = await HttpOverrides.runWithHttpOverrides(
            () => probeMirror(
              MirrorSource(
                host: MirrorHost.modelScopeAi,
                url: 'http://127.0.0.1:${server.port}/model.bin',
              ),
              chunk * chunks,
            ),
            _RealHttp(),
          );
          expect(result.usable, isTrue);
          expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
        });
      },
    );
  });
}
