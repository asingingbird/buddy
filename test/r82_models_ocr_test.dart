import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/services/models/mirror/mirror_manifest.dart';
import 'package:buddy/services/models/mirror/mirror_resolver.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/ui/widgets/download_indicator.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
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

final _model = OcrModelCatalog.ppOcrV6;
final _sizes = {for (final f in _model.files) f.name: f.sizeBytes};

class _Resolver extends MirrorResolver {
  /// Holds every lookup until it completes, when set.
  Completer<void>? gate;
  @override
  Future<ResolvedDownload> resolveFile({
    required String catalogId,
    required String relPath,
  }) async {
    await gate?.future;
    return ResolvedDownload(
      urls: ['http://mirror.invalid/$relPath'],
      expectedBytes: _sizes[relPath]!,
      sha256: 'fixture-digest',
    );
  }
}

/// Each request gets a body the test feeds by hand, or fails at once when
/// [fail] is set; every request is recorded.
class _Adapter implements HttpClientAdapter {
  _Adapter({this.fail = false});
  final bool fail;
  final requests = <String>[];
  final bodies = <StreamController<Uint8List>>[];
  final _requested = StreamController<String>.broadcast();
  Stream<String> get requested => _requested.stream;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options.uri.path);
    _requested.add(options.uri.path);
    if (fail) {
      throw DioException.connectionError(
        requestOptions: options,
        reason: 'offline fixture',
      );
    }
    final body = StreamController<Uint8List>();
    bodies.add(body);
    return ResponseBody(body.stream, 200);
  }

  /// Sends [bytes] zero bytes on the latest body.
  void send(int bytes) {
    const chunk = 1 << 20;
    for (var left = bytes; left > 0; left -= chunk) {
      bodies.last.add(Uint8List(left < chunk ? left : chunk));
    }
  }

  @override
  void close({bool force = false}) {}
}

late Directory _root;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late PathProviderPlatform previousPaths;
  late AppDatabase db;
  late ProviderRepo repo;

  setUp(() {
    _root = Directory.systemTemp.createTempSync('r82-models-ocr-');
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(_root.path);
    db = AppDatabase(NativeDatabase.memory());
    repo = ProviderRepo(db);
  });
  tearDown(() async {
    PathProviderPlatform.instance = previousPaths;
    await db.close();
    await _root.delete(recursive: true);
  });

  OcrModelManager manager(_Adapter adapter, {_Resolver? resolver}) =>
      OcrModelManager(
        repo,
        resolver: resolver ?? _Resolver(),
        dio: Dio()..httpClientAdapter = adapter,
        digest: (_) async => 'fixture-digest',
      );

  ProviderContainer container(OcrModelManager ocr) {
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ocrModelManagerProvider.overrideWithValue(ocr),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  ModelDownloadCoordinator coordinator(ProviderContainer c) =>
      c.read(modelDownloadCoordinatorProvider.notifier);

  Future<void> download(ProviderContainer c) => coordinator(c).download(
    kind: ModelDownloadKind.ocr,
    modelId: _model.id,
    displayName: 'OCR',
  );

  /// Waits until the coordinator reports at least [bytes] received.
  Future<void> received(ProviderContainer c, int bytes) async {
    final done = Completer<void>();
    final sub = c.listen(modelDownloadCoordinatorProvider, (_, next) {
      final got = next[_model.id]?.progress?.receivedBytes ?? 0;
      if (got >= bytes && !done.isCompleted) done.complete();
    });
    await done.future.timeout(const Duration(seconds: 20));
    sub.close();
  }

  group('REG-299: a cancel with nothing downloading blocks no download', () {
    test(
      'Discard with nothing running, then Download, requests the files',
      () async {
        final adapter = _Adapter(fail: true);
        final ocr = manager(adapter);
        // An interrupted download's partial, which Discard deletes.
        File(
            '${_root.path}/ocr_models/${_model.id}.partial/ppocrv6_det.onnx.part',
          )
          ..createSync(recursive: true)
          ..writeAsBytesSync([1, 2, 3]);
        await ocr.delete(_model);
        await expectLater(ocr.download(_model), throwsA(isA<DioException>()));
        expect(adapter.requests, ['/ppocrv6_det.onnx']);
      },
    );

    test('Stop, then Download, requests the files again', () async {
      final adapter = _Adapter();
      final c = container(manager(adapter));
      final first = download(c);
      await adapter.requested.first.timeout(const Duration(seconds: 10));
      coordinator(c).stopCallback(_model.id)!();
      await first;
      await coordinator(c).discard(ModelDownloadKind.ocr, _model.id);
      expect(adapter.requests, hasLength(1));

      final again = download(c);
      await adapter.requested.first.timeout(const Duration(seconds: 10));
      expect(adapter.requests, hasLength(2));
      coordinator(c).stopCallback(_model.id)!();
      await again;
    });

    test('Download again on a damaged package downloads it', () async {
      final adapter = _Adapter(fail: true);
      final c = container(manager(adapter));
      final dir = Directory('${_root.path}/ocr_models/${_model.id}')
        ..createSync(recursive: true);
      File('${dir.path}/ppocrv6_det.onnx').writeAsBytesSync([1, 2, 3]);
      expect(
        (await c.read(ocrModelManagerProvider).inspect(_model)).isDamaged,
        isTrue,
      );
      await coordinator(c).redownload(
        kind: ModelDownloadKind.ocr,
        modelId: _model.id,
        displayName: 'OCR',
      );
      expect(dir.existsSync(), isFalse);
      expect(adapter.requests, ['/ppocrv6_det.onnx']);
    });
  });

  group('APP-25: OCR Stop knows what a resumed download would lose', () {
    test(
      'the row keeps up with a running download, as a quit leaves it',
      () async {
        final adapter = _Adapter();
        final c = container(manager(adapter));
        final attempt = download(c);
        await adapter.requested.first.timeout(const Duration(seconds: 10));
        // Part of the first file, as a real interrupted transfer leaves it.
        expect(8 << 20, lessThan(_model.files.first.sizeBytes));
        adapter.send(8 << 20);
        await received(c, 8 << 20);
        // What a restart would find, had Buddy been killed here.
        final row = await repo.downloadFor(_model.id);
        expect(row?.downloadedBytes, greaterThan(6 << 20));
        expect(stopDiscardsFraction(null, row), greaterThan(.05));
        coordinator(c).stopCallback(_model.id)!();
        await attempt;
      },
    );

    test('after a Pause the list holds the bytes, so Stop while Preparing '
        'asks', () async {
      final adapter = _Adapter();
      final c = container(manager(adapter));
      // The list as the row first showed it, before any download.
      expect((await c.read(ocrCatalogProvider.future)).single.download, isNull);
      final attempt = download(c);
      await adapter.requested.first.timeout(const Duration(seconds: 10));
      adapter.send(8 << 20);
      await received(c, 8 << 20);
      coordinator(c).pause(ModelDownloadKind.ocr, _model.id);
      await attempt;
      expect(
        c.read(modelDownloadCoordinatorProvider)[_model.id]?.isPaused,
        isTrue,
      );

      final entry = (await c.read(ocrCatalogProvider.future)).single;
      expect(entry.status, ModelDownloadStatus.failed);
      // Resume's Preparing has no progress yet: Stop goes by the row.
      expect(stopDiscardsFraction(null, entry.download), greaterThan(.05));
    });
  });

  test(
    'APP-27 line 3: after a failed download the list offers Resume',
    () async {
      final adapter = _Adapter();
      final c = container(manager(adapter));
      expect((await c.read(ocrCatalogProvider.future)).single.download, isNull);
      final attempt = download(c);
      await adapter.requested.first.timeout(const Duration(seconds: 10));
      adapter.send(8 << 20);
      await received(c, 8 << 20);
      adapter.bodies.last.addError(const SocketException('connection reset'));
      await attempt;
      expect(c.read(modelDownloadCoordinatorProvider), isEmpty);

      final entry = (await c.read(ocrCatalogProvider.future)).single;
      expect(entry.status, ModelDownloadStatus.failed);
      expect(entry.download?.downloadedBytes, greaterThan(0));
    },
  );

  group('Deleting before any OCR folder exists', () {
    test('deleteFiles on a fresh folder removes a failed row', () async {
      await repo.upsertDownload(
        ModelDownload(
          modelId: _model.id,
          downloadUrl: '',
          archiveFormat: 'files',
          status: ModelDownloadStatus.failed,
        ),
      );
      await OcrModelManager(repo).deleteFiles(_model);
      expect(await repo.downloadFor(_model.id), isNull);
    });

    test(
      'Stop during the first download\'s first lookup leaves Download',
      () async {
        final resolver = _Resolver()..gate = Completer<void>();
        final adapter = _Adapter();
        final c = container(manager(adapter, resolver: resolver));
        final first = download(c);
        await pumpEventQueue();
        coordinator(c).stopCallback(_model.id)!();
        resolver.gate!.complete();
        await first;
        // Queued behind Stop's own discard, so this waits for it.
        await coordinator(c).discard(ModelDownloadKind.ocr, _model.id);
        expect(await repo.downloadFor(_model.id), isNull);
        expect(
          (await c.read(ocrCatalogProvider.future)).single.download,
          isNull,
        );
        expect(adapter.requests, isEmpty);
      },
    );
  });

  group('APP-27 line 4: the bundled layout model is checked', () {
    final manifest = kMirroredArtifacts[_model.id]!;

    /// A verified package, as the identity tests stage one.
    Future<void> installPackage() async {
      for (final spec in _model.files) {
        final file = File(
          p.join(_root.path, 'ocr_models', _model.id, spec.name),
        )..parent.createSync(recursive: true);
        final handle = file.openSync(mode: FileMode.write);
        handle.truncateSync(spec.sizeBytes);
        handle.closeSync();
      }
    }

    OcrModelManager installed() => OcrModelManager(
      repo,
      digest: (file) async => manifest.files
          .singleWhere((entry) => entry.relPath == p.basename(file.path))
          .sha256,
    );

    final asset = File('assets/ocr/layout_cdla.onnx').readAsBytesSync();
    final assetSha = sha256.convert(asset).toString();
    File layoutFile() =>
        File(p.join(_root.path, 'ocr_models', 'layout_cdla.onnx'));

    test('a copy cut short is copied again from the bundle', () async {
      await installPackage();
      final layout = layoutFile()..writeAsBytesSync(asset.sublist(0, 4096));

      final files = await installed().resolve();

      expect(files, isNotNull);
      expect(files!.layoutPath, layout.path);
      expect(layout.lengthSync(), asset.length);
      expect(sha256.convert(layout.readAsBytesSync()).toString(), assetSha);
    });

    test('an intact copy is used as it is', () async {
      await installPackage();
      final layout = layoutFile()..writeAsBytesSync(asset);
      final modified = layout.lastModifiedSync();

      final files = await installed().resolve();

      expect(files?.layoutPath, layout.path);
      expect(layout.lastModifiedSync(), modified);
    });

    test('two resolvers at once share one check and one copy', () async {
      await installPackage();
      final layout = layoutFile()..writeAsBytesSync(asset.sublist(0, 4096));
      var loads = 0;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMessageHandler('flutter/assets', (message) async {
        final key = Uri.decodeFull(const StringCodec().decodeMessage(message)!);
        if (key == 'assets/ocr/layout_cdla.onnx') loads++;
        return ByteData.sublistView(File(key).readAsBytesSync());
      });
      addTearDown(
        () => messenger.setMockMessageHandler('flutter/assets', null),
      );

      final manager = installed();
      final results = await Future.wait([manager.resolve(), manager.resolve()]);

      expect(
        [for (final r in results) r?.layoutPath],
        [layout.path, layout.path],
      );
      expect(loads, 1);
      expect(sha256.convert(layout.readAsBytesSync()).toString(), assetSha);
    });

    test('sources.json records the digest of the bundled asset', () {
      final sources =
          jsonDecode(File('tool/model_mirror/sources.json').readAsStringSync())
              as Map<String, dynamic>;
      final layout = (sources['artifacts'] as List)
          .cast<Map<String, dynamic>>()
          .singleWhere((a) => a['id'] == 'ocr/picodet-layout');
      final file = (layout['files'] as List).single as Map<String, dynamic>;
      expect(file['assetPath'], 'assets/ocr/layout_cdla.onnx');
      expect(file['knownSha256'], assetSha);
    });
  });
}
