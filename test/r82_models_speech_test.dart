import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/features/settings/voice_models_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/mirror/mirror_resolver.dart';
import 'package:buddy/services/notification/durable_removal.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:buddy/ui/widgets/download_indicator.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'mirror_download_fixture.dart';
import 'support/tooltip_finder.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

/// Resolves each file of a multi-file model to one fixture URL, with its
/// catalog size and the digest the test gives it.
class _FileResolver extends MirrorResolver {
  _FileResolver(this.sizes, this.digests);
  final Map<String, int> sizes;
  final Map<String, String> digests;
  @override
  Future<ResolvedDownload> resolveFile({
    required String catalogId,
    required String relPath,
  }) async => ResolvedDownload(
    urls: ['http://mirror.invalid/$relPath'],
    expectedBytes: sizes[relPath]!,
    sha256: digests[relPath] ?? 'fixture-digest',
  );
}

/// Records every request and serves none of them.
class _RecordingAdapter implements HttpClientAdapter {
  final requests = <String>[];
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options.uri.path);
    throw DioException.connectionError(
      requestOptions: options,
      reason: 'offline fixture',
    );
  }

  @override
  void close({bool force = false}) {}
}

/// Serves [bodies] by path and records each request.
class _ServingAdapter implements HttpClientAdapter {
  _ServingAdapter(this.bodies);
  final Map<String, List<int>> bodies;
  final requests = <String>[];
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options.uri.path);
    final body = bodies[options.uri.path];
    if (body == null) {
      throw DioException.connectionError(
        requestOptions: options,
        reason: 'offline fixture',
      );
    }
    return ResponseBody.fromBytes(body, 200);
  }

  @override
  void close({bool force = false}) {}
}

/// Two small files, so a whole multi-file download runs from fixtures.
const _twoFiles = SpeechModel(
  id: 'r82-two-files',
  kind: ModelKind.stt,
  family: 'qwen3',
  displayName: 'Two files',
  summary: '',
  sizeBytes: 30,
  files: [
    ModelFile(relPath: 'first', url: '', sizeBytes: 10),
    ModelFile(relPath: 'second', url: '', sizeBytes: 20),
  ],
);

String _sha(List<int> bytes) => sha256.convert(bytes).toString();

/// An archive model, downloaded as one `.tar.bz2`; its fixture body passes
/// the check but is no archive.
const _archiveSize = 65536;
final _archiveBody = List<int>.generate(_archiveSize, (i) => i % 251);
const _archive = SpeechModel(
  id: 'r82-archive',
  kind: ModelKind.stt,
  family: 'sensevoice',
  displayName: 'Archive',
  summary: '',
  downloadUrl: 'https://example.test/r82-archive.tar.bz2',
  sizeBytes: _archiveSize,
);

/// Answers each request with [handler] and records its path and Range.
class _HandlerAdapter implements HttpClientAdapter {
  _HandlerAdapter(this.handler);
  final Future<ResponseBody> Function(RequestOptions options) handler;
  final requests = <String>[];
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) {
    final range = options.headers['range'];
    requests.add('${options.uri.path}${range == null ? '' : ' $range'}');
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

Never _offline(RequestOptions options) => throw DioException.connectionError(
  requestOptions: options,
  reason: 'offline fixture',
);

/// [bytes] zero bytes as a whole 200 body, ignoring any Range, in [chunk]
/// pieces. Once [holdAfter] bytes are sent it completes [reached] and waits
/// for [hold].
ResponseBody _zeros(
  int bytes, {
  int chunk = 1 << 20,
  int? holdAfter,
  Completer<void>? hold,
  Completer<void>? reached,
}) {
  Stream<Uint8List> body() async* {
    var sent = 0;
    while (sent < bytes) {
      if (holdAfter != null && sent >= holdAfter && hold != null) {
        if (reached != null && !reached.isCompleted) reached.complete();
        await hold.future;
      }
      final size = bytes - sent < chunk ? bytes - sent : chunk;
      yield Uint8List(size);
      sent += size;
      await Future<void>.delayed(Duration.zero);
    }
  }

  return ResponseBody(body(), 200);
}

class _DigestSink implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

/// The sha256 of [bytes] zero bytes.
String _zeroSha(int bytes) {
  final out = _DigestSink();
  final input = sha256.startChunkedConversion(out);
  final block = Uint8List(1 << 20);
  for (var left = bytes; left > 0; left -= block.length) {
    input.add(left < block.length ? Uint8List(left) : block);
  }
  input.close();
  return out.value.toString();
}

/// The metadata an interrupted transfer leaves beside its part.
void _sidecar(String part, String url, int expected, String sha) =>
    File('$part.json').writeAsStringSync(
      jsonEncode({
        'url': url,
        'expectedBytes': expected,
        'sha256': sha,
        'etag': null,
        'lastModified': null,
      }),
    );

/// The model bytes under [path]: files and parts, not their metadata.
int _bytesIn(String path) {
  final dir = Directory(path);
  if (!dir.existsSync()) return 0;
  var total = 0;
  for (final entry in dir.listSync(recursive: true)) {
    if (entry is File && !entry.path.endsWith('.json')) {
      total += entry.lengthSync();
    }
  }
  return total;
}

/// A file of [bytes] zero bytes that takes no disk space.
File _sparse(String path, int bytes) {
  final file = File(path)..parent.createSync(recursive: true);
  final handle = file.openSync(mode: FileMode.write);
  handle.truncateSync(bytes);
  handle.closeSync();
  return file;
}

Directory _appSupport() {
  final root = Directory.systemTemp.createTempSync('r82-models-');
  final previous = PathProviderPlatform.instance;
  PathProviderPlatform.instance = _Paths(root.path);
  addTearDown(() async {
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });
  return root;
}

/// Downloads [modelId] through the real coordinator and manager, pausing
/// synchronously at its first Verifying, as a tap there does.
Future<ProviderContainer> _downloadPausingAtCheck(
  ModelDownloadKind kind,
  String modelId, {
  required ProviderRepo repo,
  required AppDatabase db,
  SpeechModelManager? speech,
  OcrModelManager? ocr,
}) async {
  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      if (speech != null) speechModelManagerProvider.overrideWithValue(speech),
      if (ocr != null) ocrModelManagerProvider.overrideWithValue(ocr),
    ],
  );
  addTearDown(container.dispose);
  var paused = false;
  final listener = container.listen(modelDownloadCoordinatorProvider, (
    previous,
    next,
  ) {
    if (!paused && next[modelId]?.progress?.phase == DownloadPhase.verifying) {
      paused = true;
      container
          .read(modelDownloadCoordinatorProvider.notifier)
          .pause(kind, modelId);
    }
  });
  addTearDown(listener.close);
  await container
      .read(modelDownloadCoordinatorProvider.notifier)
      .download(kind: kind, modelId: modelId, displayName: 'Fixture')
      .timeout(const Duration(seconds: 30));
  expect(paused, isTrue);
  return container;
}

/// A speech manager whose only model is installed until its files go.
class _DeletingManager extends SpeechModelManager {
  _DeletingManager(super.repo, this.model);
  final SpeechModel model;
  var installed = true;

  @override
  Future<List<CatalogEntry>> catalog() async => [
    CatalogEntry(
      model: model,
      download: installed
          ? ModelDownload(
              modelId: model.id,
              downloadUrl: '',
              status: ModelDownloadStatus.ready,
              extractSubpath: 'speech_models/${model.id}',
            )
          : null,
    ),
  ];

  @override
  Future<void> detachForDeletion(String modelId) async {}

  @override
  Future<void> deleteFiles(String modelId) async => installed = false;
}

void main() {
  final sense = SpeechModelCatalog.byId('sherpa-sensevoice-int8')!;

  for (final language in ['en', 'zh']) {
    testWidgets(
      'REG-297 $language: a committed speech Delete leaves the row on Download',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final manager = _DeletingManager(ProviderRepo(db), sense);
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            speechModelManagerProvider.overrideWithValue(manager),
            unusedSpeechModelsProvider.overrideWith((ref) async => const []),
          ],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              locale: Locale(language),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: const Scaffold(
                body: SingleChildScrollView(child: VoiceModelsSection()),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final l10n = await AppLocalizations.delegate.load(Locale(language));
        expect(find.text(l10n.modelStatusInstalled), findsOneWidget);

        await tester.tap(findTooltip(l10n.modelActionDelete));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, l10n.actionDelete));
        await tester.pumpAndSettle();
        expect(find.text(sense.displayName), findsNothing);

        // The Undo window closes without Undo: the delete commits.
        container
            .read(notificationServiceProvider.notifier)
            .pendingToast!
            .complete(ToastDismissReason.dismissed);
        await tester.pumpAndSettle();

        expect(manager.installed, isFalse);
        expect(container.read(deferredItemRemovalsProvider), isEmpty);
        expect(find.text(sense.displayName), findsOneWidget);
        expect(find.text(l10n.modelStatusInstalled), findsNothing);
        expect(findTooltip(l10n.modelActionDownload), findsOneWidget);
        expect(findTooltip(l10n.modelActionDelete), findsNothing);
        final catalog = await container.read(speechCatalogProvider.future);
        expect(catalog.single.isInstalled, isFalse);
      },
    );
  }

  group('REG-298: a Pause during a check between files downloads no more', () {
    final ocrModel = OcrModelCatalog.ppOcrV6;
    final ocrSizes = {for (final f in ocrModel.files) f.name: f.sizeBytes};

    for (final retained in ['the checked file', 'a complete part']) {
      test('OCR, $retained: the next file is not requested', () async {
        final root = _appSupport();
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final repo = ProviderRepo(db);
        final adapter = _RecordingAdapter();
        final partial = '${root.path}/ocr_models/${ocrModel.id}.partial';
        final det = '$partial/ppocrv6_det.onnx';
        if (retained == 'the checked file') {
          _sparse(det, ocrSizes['ppocrv6_det.onnx']!);
        } else {
          _sparse('$det.part', ocrSizes['ppocrv6_det.onnx']!);
          File('$det.part.json').writeAsStringSync(
            jsonEncode({
              'url': 'http://mirror.invalid/ppocrv6_det.onnx',
              'expectedBytes': ocrSizes['ppocrv6_det.onnx'],
              'sha256': 'fixture-digest',
              'etag': null,
              'lastModified': null,
            }),
          );
        }
        final manager = OcrModelManager(
          repo,
          resolver: _FileResolver(ocrSizes, const {}),
          dio: Dio()..httpClientAdapter = adapter,
          digest: (_) async => 'fixture-digest',
        );
        final container = await _downloadPausingAtCheck(
          ModelDownloadKind.ocr,
          ocrModel.id,
          repo: repo,
          db: db,
          ocr: manager,
        );

        expect(adapter.requests, isEmpty);
        expect(File('$partial/ppocrv6_rec.onnx.part').existsSync(), isFalse);
        // The check finished and its file is kept for Resume.
        expect(File(det).lengthSync(), ocrSizes['ppocrv6_det.onnx']);
        expect(File('$det.part').existsSync(), isFalse);
        final entry = container.read(
          modelDownloadCoordinatorProvider,
        )[ocrModel.id];
        expect(entry?.isPaused, isTrue);
        expect(
          container
              .read(modelDownloadCoordinatorProvider.notifier)
              .stopCallback(ocrModel.id),
          isNotNull,
        );
        final row = await repo.downloadFor(ocrModel.id);
        expect(row?.status, ModelDownloadStatus.failed);
      });
    }

    test(
      'Resume after such a Pause checks again and fetches the next file',
      () async {
        final root = _appSupport();
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final repo = ProviderRepo(db);
        final adapter = _RecordingAdapter();
        final partial = '${root.path}/ocr_models/${ocrModel.id}.partial';
        _sparse('$partial/ppocrv6_det.onnx', ocrSizes['ppocrv6_det.onnx']!);
        final manager = OcrModelManager(
          repo,
          resolver: _FileResolver(ocrSizes, const {}),
          dio: Dio()..httpClientAdapter = adapter,
          digest: (_) async => 'fixture-digest',
        );
        final container = await _downloadPausingAtCheck(
          ModelDownloadKind.ocr,
          ocrModel.id,
          repo: repo,
          db: db,
          ocr: manager,
        );
        expect(adapter.requests, isEmpty);

        await container
            .read(modelDownloadCoordinatorProvider.notifier)
            .download(
              kind: ModelDownloadKind.ocr,
              modelId: ocrModel.id,
              displayName: 'Fixture',
            )
            .timeout(const Duration(seconds: 30));
        expect(adapter.requests, ['/ppocrv6_rec.onnx']);
      },
    );

    test('Resume tapped while the check runs continues after it', () async {
      final root = _appSupport();
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = ProviderRepo(db);
      final adapter = _RecordingAdapter();
      final partial = '${root.path}/ocr_models/${ocrModel.id}.partial';
      _sparse('$partial/ppocrv6_det.onnx', ocrSizes['ppocrv6_det.onnx']!);
      final check = Completer<void>();
      final manager = OcrModelManager(
        repo,
        resolver: _FileResolver(ocrSizes, const {}),
        dio: Dio()..httpClientAdapter = adapter,
        digest: (_) async {
          await check.future;
          return 'fixture-digest';
        },
      );
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          ocrModelManagerProvider.overrideWithValue(manager),
        ],
      );
      addTearDown(container.dispose);
      final coordinator = container.read(
        modelDownloadCoordinatorProvider.notifier,
      );
      final checking = Completer<void>();
      final listener = container.listen(modelDownloadCoordinatorProvider, (
        _,
        next,
      ) {
        if (!checking.isCompleted &&
            next[ocrModel.id]?.progress?.phase == DownloadPhase.verifying) {
          checking.complete();
        }
      });
      addTearDown(listener.close);
      Future<void> download() => coordinator.download(
        kind: ModelDownloadKind.ocr,
        modelId: ocrModel.id,
        displayName: 'Fixture',
      );
      final first = download();
      await checking.future.timeout(const Duration(seconds: 10));
      coordinator.pause(ModelDownloadKind.ocr, ocrModel.id);
      final resumed = download();
      check.complete();
      await Future.wait([first, resumed]).timeout(const Duration(seconds: 30));
      expect(adapter.requests, ['/ppocrv6_rec.onnx']);
    });

    test('Qwen3 ASR 1.7B: the encoder is not requested', () async {
      final root = _appSupport();
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = ProviderRepo(db);
      final adapter = _RecordingAdapter();
      final model = SpeechModelCatalog.byId('sherpa-qwen3-asr-1.7b')!;
      final first = model.files!.first;
      final checked = _sparse(
        '${root.path}/speech_models/.${model.id}.partial/${first.relPath}',
        first.sizeBytes,
      );
      final digest = (await sha256.bind(checked.openRead()).first).toString();
      final manager = SpeechModelManager(
        repo,
        resolver: _FileResolver(
          {for (final f in model.files!) f.relPath: f.sizeBytes},
          {first.relPath: digest},
        ),
        dio: Dio()..httpClientAdapter = adapter,
      );
      final container = await _downloadPausingAtCheck(
        ModelDownloadKind.speech,
        model.id,
        repo: repo,
        db: db,
        speech: manager,
      );

      expect(adapter.requests, isEmpty);
      expect(checked.lengthSync(), first.sizeBytes);
      expect(
        container.read(modelDownloadCoordinatorProvider)[model.id]?.isPaused,
        isTrue,
      );
      final row = await repo.downloadFor(model.id);
      expect(row?.status, ModelDownloadStatus.failed);
      expect(row?.downloadedBytes, greaterThanOrEqualTo(first.sizeBytes));
    });
  });

  group('REG-303 line 16: progress counts the bytes on disk', () {
    final first = List.filled(10, 0);
    final second = List.filled(20, 7);

    test('a resumed download whose last part was discarded moves from what is '
        'left', () async {
      final root = _appSupport();
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = ProviderRepo(db);
      final partial = '${root.path}/speech_models/.${_twoFiles.id}.partial';
      File('$partial/first')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(first);
      // The last attempt had all 30 bytes; the second file then failed its
      // check and was thrown away.
      await repo.upsertDownload(
        ModelDownload(
          modelId: _twoFiles.id,
          downloadUrl: '',
          status: ModelDownloadStatus.failed,
          downloadedBytes: 30,
          totalBytes: 30,
        ),
      );
      final manager = SpeechModelManager(
        repo,
        resolver: _FileResolver(
          {'first': 10, 'second': 20},
          {'first': _sha(first), 'second': _sha(second)},
        ),
        dio: Dio()..httpClientAdapter = _ServingAdapter({'/second': second}),
      );
      final progress = <DownloadProgress>[];
      await manager.download(_twoFiles, onProgress: progress.add);

      expect(
        (await repo.downloadFor(_twoFiles.id))?.status,
        ModelDownloadStatus.ready,
      );
      final afterCheck = progress
          .skipWhile((p) => p.phase != DownloadPhase.verifying)
          .where((p) => p.phase == DownloadPhase.downloading)
          .map((p) => p.receivedBytes)
          .toList();
      expect(afterCheck.first, 10);
      expect(afterCheck.last, 30);
    });

    test('a part that fails its check no longer counts in the row', () async {
      final root = _appSupport();
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = ProviderRepo(db);
      final partial = '${root.path}/speech_models/.${_twoFiles.id}.partial';
      File('$partial/first')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(first);
      final manager = SpeechModelManager(
        repo,
        resolver: _FileResolver(
          {'first': 10, 'second': 20},
          {'first': _sha(first), 'second': _sha(List.filled(20, 1))},
        ),
        dio: Dio()..httpClientAdapter = _ServingAdapter({'/second': second}),
      );
      await expectLater(manager.download(_twoFiles), throwsA(anything));

      expect(File('$partial/second').existsSync(), isFalse);
      expect(File('$partial/second.part').existsSync(), isFalse);
      final row = await repo.downloadFor(_twoFiles.id);
      expect(row?.status, ModelDownloadStatus.failed);
      expect(row?.downloadedBytes, 10);
    });

    // SPEECH-51 line 1: an archive model (SenseVoice, Qwen3 ASR 0.6B,
    // Kokoro) kept the count it last recorded, the whole archive for a body
    // of the right size, though nothing was kept, so the next attempt's Stop
    // asked to discard it at any point.
    for (final (what, body, thrown) in [
      (
        'a body that fails its check',
        List<int>.filled(_archiveSize, 7),
        isA<ChecksumMismatch>(),
      ),
      (
        'an archive that will not unpack',
        _archiveBody,
        isNot(isA<FileSystemException>()),
      ),
    ]) {
      test('an archive model: $what no longer counts in the row', () async {
        _appSupport();
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final repo = ProviderRepo(db);
        final manager = SpeechModelManager(
          repo,
          resolver: DownloadResolver(
            ResolvedDownload(
              urls: const ['http://mirror.invalid/archive.tar.bz2'],
              expectedBytes: _archiveSize,
              sha256: _sha(_archiveBody),
            ),
          ),
          dio: Dio()
            ..httpClientAdapter = _ServingAdapter({'/archive.tar.bz2': body}),
        );
        await expectLater(manager.download(_archive), throwsA(thrown));

        final row = await repo.downloadFor(_archive.id);
        expect(row?.status, ModelDownloadStatus.failed);
        expect(row?.downloadedBytes, 0);
        // The next attempt's Stop asks by the 5 % rule again.
        expect(
          stopDiscardsFraction(
            const DownloadProgress(
              phase: DownloadPhase.downloading,
              fraction: 0.02,
              receivedBytes: _archiveSize ~/ 50,
              totalBytes: _archiveSize,
            ),
            row,
          ),
          0.02,
        );
      });
    }

    test(
      'an archive model: a transfer cut off counts what its part holds',
      () async {
        final root = _appSupport();
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final repo = ProviderRepo(db);
        // 1000 bytes, saved in the row at 1 %, then 300 more, short of the
        // next 2 %, and the connection drops.
        Stream<Uint8List> cutOff() async* {
          yield Uint8List.fromList(_archiveBody.sublist(0, 1000));
          yield Uint8List.fromList(_archiveBody.sublist(1000, 1300));
          throw const SocketException('connection reset');
        }

        final manager = SpeechModelManager(
          repo,
          resolver: DownloadResolver(
            ResolvedDownload(
              urls: const ['http://mirror.invalid/archive.tar.bz2'],
              expectedBytes: _archiveSize,
              sha256: _sha(_archiveBody),
            ),
          ),
          dio: Dio()
            ..httpClientAdapter = _HandlerAdapter(
              (_) async => ResponseBody(cutOff(), 200),
            ),
        );
        await expectLater(manager.download(_archive), throwsA(anything));

        final part = File(
          '${root.path}/speech_models/${_archive.id}.${_archive.family}'
          '.tar.bz2.part',
        );
        expect(part.lengthSync(), 1300);
        final row = await repo.downloadFor(_archive.id);
        expect(row?.status, ModelDownloadStatus.failed);
        expect(row?.downloadedBytes, 1300);
      },
    );

    test('OCR: a resumed download counts the files left on disk', () async {
      final root = _appSupport();
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = ProviderRepo(db);
      final model = OcrModelCatalog.ppOcrV6;
      final sizes = {for (final f in model.files) f.name: f.sizeBytes};
      final partial = '${root.path}/ocr_models/${model.id}.partial';
      _sparse('$partial/ppocrv6_det.onnx', sizes['ppocrv6_det.onnx']!);
      _sparse('$partial/ppocrv6_dict.txt', sizes['ppocrv6_dict.txt']!);
      // The recognizer was thrown away after the whole package had arrived.
      await repo.upsertDownload(
        ModelDownload(
          modelId: model.id,
          downloadUrl: '',
          archiveFormat: 'files',
          status: ModelDownloadStatus.failed,
          downloadedBytes: model.sizeBytes,
          totalBytes: model.sizeBytes,
        ),
      );
      final manager = OcrModelManager(
        repo,
        resolver: _FileResolver(sizes, const {}),
        dio: Dio()..httpClientAdapter = _RecordingAdapter(),
        digest: (_) async => 'fixture-digest',
      );
      final progress = <DownloadProgress>[];
      await expectLater(
        manager.download(model, onProgress: progress.add),
        throwsA(anything),
      );

      final onDisk = sizes['ppocrv6_det.onnx']! + sizes['ppocrv6_dict.txt']!;
      final checked = progress
          .skipWhile((p) => p.phase != DownloadPhase.verifying)
          .firstWhere((p) => p.phase == DownloadPhase.downloading);
      expect(checked.receivedBytes, onDisk);
      expect((await repo.downloadFor(model.id))?.downloadedBytes, onDisk);
    });

    test(
      'OCR: a part that fails its check no longer counts in the row',
      () async {
        final root = _appSupport();
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final repo = ProviderRepo(db);
        final model = OcrModelCatalog.ppOcrV6;
        final sizes = {for (final f in model.files) f.name: f.sizeBytes};
        final partial = '${root.path}/ocr_models/${model.id}.partial';
        _sparse('$partial/ppocrv6_det.onnx', sizes['ppocrv6_det.onnx']!);
        final adapter = _HandlerAdapter((o) async {
          if (o.uri.path == '/ppocrv6_rec.onnx') {
            return _zeros(sizes['ppocrv6_rec.onnx']!);
          }
          _offline(o);
        });
        final manager = OcrModelManager(
          repo,
          resolver: _FileResolver(sizes, const {}),
          dio: Dio()..httpClientAdapter = adapter,
          digest: (file) async => file.path.endsWith('ppocrv6_rec.onnx.part')
              ? 'not-the-published-digest'
              : 'fixture-digest',
        );
        await expectLater(manager.download(model), throwsA(anything));

        expect(File('$partial/ppocrv6_rec.onnx.part').existsSync(), isFalse);
        final row = await repo.downloadFor(model.id);
        expect(row?.status, ModelDownloadStatus.failed);
        expect(_bytesIn(partial), sizes['ppocrv6_det.onnx']);
        expect(row?.downloadedBytes, sizes['ppocrv6_det.onnx']);
      },
    );

    test('a host that ignores Range shows the drop and saves it', () async {
      final root = _appSupport();
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = ProviderRepo(db);
      final a = List<int>.filled(10, 3);
      const bSize = 2 << 20;
      const kept = 3 << 19;
      const model = SpeechModel(
        id: 'r82-range',
        kind: ModelKind.stt,
        family: 'qwen3',
        displayName: 'Range',
        summary: '',
        sizeBytes: 10 + bSize,
        files: [
          ModelFile(relPath: 'a', url: '', sizeBytes: 10),
          ModelFile(relPath: 'b', url: '', sizeBytes: bSize),
        ],
      );
      final partial = '${root.path}/speech_models/.${model.id}.partial';
      File('$partial/a')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(a);
      _sparse('$partial/b.part', kept);
      final bSha = _zeroSha(bSize);
      _sidecar('$partial/b.part', 'http://mirror.invalid/b', bSize, bSha);
      await repo.upsertDownload(
        const ModelDownload(
          modelId: 'r82-range',
          downloadUrl: '',
          status: ModelDownloadStatus.failed,
          downloadedBytes: 10 + kept,
          totalBytes: 10 + bSize,
        ),
      );
      final hold = Completer<void>();
      final reached = Completer<void>();
      final adapter = _HandlerAdapter((o) async {
        if (o.uri.path == '/b') {
          return _zeros(
            bSize,
            chunk: 64 << 10,
            holdAfter: 256 << 10,
            hold: hold,
            reached: reached,
          );
        }
        _offline(o);
      });
      final manager = SpeechModelManager(
        repo,
        resolver: _FileResolver(
          {'a': 10, 'b': bSize},
          {'a': _sha(a), 'b': bSha},
        ),
        dio: Dio()..httpClientAdapter = adapter,
      );
      final progress = <int?>[];
      final done = manager.download(
        model,
        onProgress: (p) {
          if (p.phase == DownloadPhase.downloading) {
            progress.add(p.receivedBytes);
          }
        },
      );
      await reached.future.timeout(const Duration(seconds: 20));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final mid = await repo.downloadFor(model.id);
      final onDisk = _bytesIn(partial);
      hold.complete();
      await done.timeout(const Duration(seconds: 20));

      expect(adapter.requests, ['/b bytes=$kept-']);
      expect(
        (await repo.downloadFor(model.id))?.status,
        ModelDownloadStatus.ready,
      );
      // b's part was thrown away, so progress falls to a's 10 bytes.
      expect(progress, contains(10));
      expect(mid!.downloadedBytes, lessThanOrEqualTo(onDisk));
    });

    test('OCR: a host that ignores Range shows the drop, and a cancel records '
        'what is on disk', () async {
      final root = _appSupport();
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = ProviderRepo(db);
      final model = OcrModelCatalog.ppOcrV6;
      final sizes = {for (final f in model.files) f.name: f.sizeBytes};
      final det = sizes['ppocrv6_det.onnx']!;
      final recSize = sizes['ppocrv6_rec.onnx']!;
      final partial = '${root.path}/ocr_models/${model.id}.partial';
      _sparse('$partial/ppocrv6_det.onnx', det);
      const kept = 8 << 20;
      // A part shorter than the file, or it is no part to resume.
      expect(kept, lessThan(recSize));
      _sparse('$partial/ppocrv6_rec.onnx.part', kept);
      _sidecar(
        '$partial/ppocrv6_rec.onnx.part',
        'http://mirror.invalid/ppocrv6_rec.onnx',
        recSize,
        'fixture-digest',
      );
      await repo.upsertDownload(
        ModelDownload(
          modelId: model.id,
          downloadUrl: '',
          archiveFormat: 'files',
          status: ModelDownloadStatus.failed,
          downloadedBytes: det + kept,
          totalBytes: model.sizeBytes,
        ),
      );
      final hold = Completer<void>();
      final reached = Completer<void>();
      final adapter = _HandlerAdapter((o) async {
        if (o.uri.path == '/ppocrv6_rec.onnx') {
          return _zeros(
            recSize,
            holdAfter: 2 << 20,
            hold: hold,
            reached: reached,
          );
        }
        _offline(o);
      });
      final manager = OcrModelManager(
        repo,
        resolver: _FileResolver(sizes, const {}),
        dio: Dio()..httpClientAdapter = adapter,
        digest: (_) async => 'fixture-digest',
      );
      final progress = <int?>[];
      final done = manager.download(
        model,
        onProgress: (p) {
          if (p.phase == DownloadPhase.downloading) {
            progress.add(p.receivedBytes);
          }
        },
      );
      await reached.future.timeout(const Duration(seconds: 20));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final mid = await repo.downloadFor(model.id);
      final onDiskMid = _bytesIn(partial);
      manager.cancel(model.id);
      hold.complete();
      expect(
        await done.timeout(const Duration(seconds: 20)),
        OcrDownloadOutcome.cancelled,
      );

      expect(adapter.requests, ['/ppocrv6_rec.onnx bytes=$kept-']);
      // rec's part was thrown away, so progress falls to det alone.
      expect(progress, contains(det));
      expect(progress.last, lessThan(det + kept));
      expect(mid!.downloadedBytes, lessThanOrEqualTo(onDiskMid));
      expect(
        (await repo.downloadFor(model.id))?.downloadedBytes,
        _bytesIn(partial),
      );
    });
  });

  // SET-52 line 6: the coordinator read the speech list again only after a
  // success (OCR: after every attempt, APP-27 line 3), and the card's own
  // re-read runs only while it is on screen. A download that failed with
  // the user elsewhere left the list without its failed row: Download, not
  // Resume and Discard, and Stop during the next Preparing threw the kept
  // bytes away unasked.
  test('a speech download that fails with no card on screen leaves the list '
      'offering Resume, and Stop asking', () async {
    _appSupport();
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = ProviderRepo(db);
    // Half the archive, then the connection drops.
    Stream<Uint8List> cutOff() async* {
      yield Uint8List.fromList(_archiveBody.sublist(0, _archiveSize ~/ 2));
      throw const SocketException('connection reset');
    }

    final manager = SpeechModelManager(
      repo,
      resolver: DownloadResolver(
        ResolvedDownload(
          urls: const ['http://mirror.invalid/archive.tar.bz2'],
          expectedBytes: _archiveSize,
          sha256: _sha(_archiveBody),
        ),
      ),
      dio: Dio()
        ..httpClientAdapter = _HandlerAdapter(
          (_) async => ResponseBody(cutOff(), 200),
        ),
    );
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        speechModelManagerProvider.overrideWithValue(manager),
      ],
    );
    addTearDown(c.dispose);
    // The list is kept for the run, as the app-scoped provider is.
    final keep = c.listen(speechCatalogProvider, (_, _) {});
    addTearDown(keep.close);
    const id = 'sherpa-sensevoice-int8';
    CatalogEntry entry(List<CatalogEntry> list) =>
        list.firstWhere((e) => e.model.id == id);
    expect(entry(await c.read(speechCatalogProvider.future)).download, isNull);

    // Started from the card, which the user then left: only the
    // coordinator's own work runs.
    await c
        .read(modelDownloadCoordinatorProvider.notifier)
        .download(
          kind: ModelDownloadKind.speech,
          modelId: id,
          displayName: 'SenseVoice',
        );

    final after = entry(await c.read(speechCatalogProvider.future));
    expect(after.download?.status, ModelDownloadStatus.failed);
    // The next attempt's Preparing has no progress: Stop goes by the row.
    expect(stopDiscardsFraction(null, after.download), 0.5);
  });

  test('a paused speech download reads the list again too, so Stop during '
      "Resume's Preparing asks", () async {
    _appSupport();
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = ProviderRepo(db);
    // Half the archive, then nothing more until the transfer is let go.
    final body = StreamController<Uint8List>();
    addTearDown(body.close);
    final manager = SpeechModelManager(
      repo,
      resolver: DownloadResolver(
        ResolvedDownload(
          urls: const ['http://mirror.invalid/archive.tar.bz2'],
          expectedBytes: _archiveSize,
          sha256: _sha(_archiveBody),
        ),
      ),
      dio: Dio()
        ..httpClientAdapter = _HandlerAdapter((_) async {
          body.add(
            Uint8List.fromList(_archiveBody.sublist(0, _archiveSize ~/ 2)),
          );
          return ResponseBody(body.stream, 200);
        }),
    );
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        speechModelManagerProvider.overrideWithValue(manager),
      ],
    );
    addTearDown(c.dispose);
    final keep = c.listen(speechCatalogProvider, (_, _) {});
    addTearDown(keep.close);
    const id = 'sherpa-sensevoice-int8';
    CatalogEntry entry(List<CatalogEntry> list) =>
        list.firstWhere((e) => e.model.id == id);
    expect(entry(await c.read(speechCatalogProvider.future)).download, isNull);

    final coordinator = c.read(modelDownloadCoordinatorProvider.notifier);
    final halfway = Completer<void>();
    final progress = c.listen(modelDownloadCoordinatorProvider, (_, next) {
      final got = next[id]?.progress?.receivedBytes ?? 0;
      if (got >= _archiveSize ~/ 2 && !halfway.isCompleted) {
        halfway.complete();
      }
    });
    addTearDown(progress.close);
    final attempt = coordinator.download(
      kind: ModelDownloadKind.speech,
      modelId: id,
      displayName: 'SenseVoice',
    );
    await halfway.future.timeout(const Duration(seconds: 20));
    coordinator.pause(ModelDownloadKind.speech, id);
    await attempt;
    expect(c.read(modelDownloadCoordinatorProvider)[id]?.isPaused, isTrue);

    final after = entry(await c.read(speechCatalogProvider.future));
    expect(after.download?.status, ModelDownloadStatus.failed);
    expect(stopDiscardsFraction(null, after.download), 0.5);
  });
}
