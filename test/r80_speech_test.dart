import 'dart:async';
import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/services/models/mirror/mirror_probe.dart';
import 'package:buddy/services/models/mirror/mirror_resolver.dart';
import 'package:buddy/services/models/mirror/mirror_source.dart';
import 'package:buddy/services/models/mirror/resumable_download.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/tts_segmenter.dart';
import 'package:buddy/ui/widgets/download_indicator.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _RealHttp extends HttpOverrides {}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

const _model = SpeechModel(
  id: 'r80-download',
  kind: ModelKind.stt,
  family: 'qwen3',
  displayName: 'Test model',
  summary: '',
  sizeBytes: 30,
  files: [
    ModelFile(relPath: 'first', url: '', sizeBytes: 10),
    ModelFile(relPath: 'second', url: '', sizeBytes: 20),
  ],
);

class _Resolver extends MirrorResolver {
  final entered = Completer<void>();
  final release = Completer<void>();
  final firstHash =
      '01d448afd928065458cf670b60f5a594d735af0172c8d67f22a81680132681ca';
  @override
  Future<ResolvedDownload> resolveFile({
    required String catalogId,
    required String relPath,
  }) async {
    if (relPath != 'first') {
      entered.complete();
      await release.future;
    }
    return ResolvedDownload(
      urls: const ['http://127.0.0.1:9/never'],
      expectedBytes: relPath == 'first' ? 10 : 20,
      sha256: firstHash,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('SPEECH-38.3 nested and triple emphasis strips to spoken words', () {
    expect(
      sanitizeForSpeech('***Important: read this.***'),
      'Important: read this.',
    );
    expect(
      sanitizeForSpeech('___Important: read this.___'),
      'Important: read this.',
    );
    expect(
      sanitizeForSpeech('**Bold with *italic inside* here.**'),
      'Bold with italic inside here.',
    );
    expect(
      sanitizeForSpeech('*Italic with **bold inside** here.*'),
      'Italic with bold inside here.',
    );
    expect(
      sanitizeForSpeech('__Bold with _italic inside_ here.__'),
      'Bold with italic inside here.',
    );
    expect(sanitizeForSpeech('3 * 4 * 5'), '3 × 4 × 5');
    expect(sanitizeForSpeech('file_name'), 'file name');
    // Lone marks are dropped (owner, 2026-11-18, SPEECH-41.3 A).
    expect(
      sanitizeForSpeech('A stray * mark and unfinished **bold'),
      'A stray mark and unfinished bold',
    );
    expect(sanitizeForSpeech('unmatched _ at end_'), 'unmatched at end');
  });
  late Directory root;
  late PathProviderPlatform paths;
  setUp(() {
    root = Directory.systemTemp.createTempSync('r80-speech-');
    paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
  });
  tearDown(() async {
    PathProviderPlatform.instance = paths;
    await root.delete(recursive: true);
  });

  test(
    'APP-25: resumed multi-file bytes never drop while rechecking',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = ProviderRepo(db);
      final partial = Directory(
        '${root.path}/speech_models/.${_model.id}.partial',
      )..createSync(recursive: true);
      File('${partial.path}/first').writeAsBytesSync(List.filled(10, 0));
      File('${partial.path}/second.part').writeAsBytesSync(List.filled(18, 0));
      // Even a stale under-recorded previous row must be repaired from disk.
      await repo.upsertDownload(
        const ModelDownload(
          modelId: 'r80-download',
          downloadUrl: '',
          status: ModelDownloadStatus.failed,
          downloadedBytes: 1,
          totalBytes: 30,
        ),
      );
      final resolver = _Resolver();
      final manager = SpeechModelManager(repo, resolver: resolver);
      final progress = <DownloadProgress>[];
      final attempt = manager.download(_model, onProgress: progress.add);
      await resolver.entered.future.timeout(const Duration(seconds: 5));
      final row = await repo.downloadFor(_model.id);
      expect(row!.downloadedBytes, 28);
      expect(progress.first.receivedBytes, 28);
      expect(
        progress.where((p) => p.phase == DownloadPhase.verifying),
        isNotEmpty,
      );
      expect(progress.last.receivedBytes, 28);
      expect(stopDiscardsFraction(progress.last, row), closeTo(28 / 30, 1e-9));
      manager.cancel(_model.id);
      resolver.release.complete();
      await attempt;
      expect((await repo.downloadFor(_model.id))!.downloadedBytes, 28);
      expect(File('${partial.path}/second.part').lengthSync(), 18);
    },
  );

  test('APP-25: OCR paused during lookup retains interrupted bytes', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = ProviderRepo(db);
    final model = OcrModelCatalog.ppOcrV6;
    await repo.upsertDownload(
      ModelDownload(
        modelId: model.id,
        downloadUrl: '',
        status: ModelDownloadStatus.failed,
        downloadedBytes: 120000000,
        totalBytes: model.sizeBytes,
      ),
    );
    final resolver = _Resolver();
    final manager = OcrModelManager(repo, resolver: resolver);
    final attempt = manager.download(model);
    await resolver.entered.future.timeout(const Duration(seconds: 5));
    expect((await repo.downloadFor(model.id))!.downloadedBytes, 120000000);
    manager.cancel(model.id);
    resolver.release.complete();
    expect(await attempt, OcrDownloadOutcome.cancelled);
    expect((await repo.downloadFor(model.id))!.downloadedBytes, 120000000);
  });

  test('APP-25: Stop uses the greater retained live or recorded fraction', () {
    const row = ModelDownload(
      modelId: 'm',
      downloadUrl: '',
      downloadedBytes: 90,
      totalBytes: 100,
    );
    const live = DownloadProgress(
      phase: DownloadPhase.downloading,
      fraction: .02,
    );
    expect(stopDiscardsFraction(live, row), .9);
    expect(
      stopDiscardsFraction(
        const DownloadProgress(phase: DownloadPhase.downloading, fraction: .95),
        row,
      ),
      .95,
    );
  });

  test('APP-25: rechecking an existing artifact announces Verifying', () async {
    final destination = File('${root.path}/retained')..writeAsBytesSync([1]);
    var verifying = false;
    await resumableDownload(
      dio: Dio(),
      destPath: destination.path,
      token: CancelToken(),
      resolved: const ResolvedDownload(
        urls: ['http://127.0.0.1:9/never'],
        expectedBytes: 1,
        sha256: 'good',
      ),
      digest: (_) async => 'good',
      onVerifying: () => verifying = true,
    );
    expect(verifying, isTrue);
  });

  for (final wrongTotal in [false, true]) {
    test(
      'SPEECH-39.2: rejected ${wrongTotal ? 'total' : 'range'} cancels body',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final release = Completer<void>();
        final handlers = <Future<void>>[];
        final subscription = server.listen((request) {
          handlers.add(() async {
            request.response.statusCode = wrongTotal ? 206 : 200;
            request.response.contentLength = 1024 * 1024;
            if (wrongTotal) {
              request.response.headers.set(
                HttpHeaders.contentRangeHeader,
                'bytes 0-65535/999',
              );
            }
            request.response.add(List.filled(1024, 0));
            try {
              await request.response.flush();
              await release.future;
              await request.response.close();
            } on Object {
              /* A cancelled probe closes its connection. */
            }
          }());
        });
        try {
          final probe = await HttpOverrides.runWithHttpOverrides(
            () => probeMirror(
              MirrorSource(
                host: MirrorHost.modelScopeAi,
                url: 'http://127.0.0.1:${server.port}/artifact',
              ),
              1024 * 1024,
            ).timeout(const Duration(seconds: 1)),
            _RealHttp(),
          );
          expect(probe.usable, isFalse);
        } finally {
          release.complete();
          await subscription.cancel();
          await server.close(force: true);
          await Future.wait(handlers);
        }
      },
    );
  }

  test('SPEECH-38.8: bundled SenseVoice notice names chosen license', () {
    final notice = File(
      'assets/licenses/model-sensevoice-NOTICE.txt',
    ).readAsStringSync();
    expect(notice, contains('FunASR Model License v1.1'));
    expect(notice, isNot(contains('MIT (see LICENSE)')));
  });
}
