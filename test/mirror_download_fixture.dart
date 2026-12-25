import 'dart:async';
import 'dart:io';

import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/services/models/mirror/mirror_resolver.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class DownloadPaths extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  DownloadPaths(this.path);
  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class DownloadResolver extends MirrorResolver {
  DownloadResolver(this.resolved);
  final ResolvedDownload resolved;

  @override
  Future<ResolvedDownload> resolveSingle({required String catalogId}) async =>
      resolved;

  @override
  Future<ResolvedDownload> resolveFile({
    required String catalogId,
    required String relPath,
  }) async => resolved;
}

class DownloadFixture {
  DownloadFixture(this.root, this.repo, {List<int>? content})
    : bytes = content ?? List<int>.generate(65536, (index) => index % 251);
  final Directory root;
  final ProviderRepo repo;
  final List<int> bytes;
  final ranges = <String?>[];
  final sentBytes = <int>[];
  final release = Completer<void>();
  late HttpServer server;
  late SpeechModelManager manager;
  bool ignoreRange = false;
  bool mismatchedRange = false;
  int rangeStatus = 206;
  String etag = '"v1"';
  bool dropConnection = false;
  late ResolvedDownload resolved;

  static const model = SpeechModel(
    id: 'resume-fixture',
    kind: ModelKind.stt,
    family: 'test',
    displayName: 'Resume fixture',
    summary: 'test',
    sizeBytes: 65536,
    files: [ModelFile(relPath: 'model.bin', url: '', sizeBytes: 65536)],
  );

  File get part =>
      File('${root.path}/speech_models/.${model.id}.partial/model.bin.part');
  File get sidecar => File('${part.path}.json');
  File get installed =>
      File('${root.path}/speech_models/${model.id}/model.bin');

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) => unawaited(_serve(request)));
    final url = 'http://127.0.0.1:${server.port}/model.bin';
    resolved = ResolvedDownload(
      urls: [url],
      expectedBytes: bytes.length,
      sha256: sha256.convert(bytes).toString(),
    );
    manager = SpeechModelManager(
      repo,
      resolver: DownloadResolver(resolved),
      dio: Dio(),
    );
  }

  Future<void> _serve(HttpRequest request) async {
    request.response.bufferOutput = false;
    final range = request.headers.value(HttpHeaders.rangeHeader);
    final index = ranges.length;
    ranges.add(range);
    final offset = range == null || ignoreRange
        ? 0
        : int.parse(range.substring(6, range.length - 1));
    request.response.headers.set(HttpHeaders.etagHeader, etag);
    if (range != null && !ignoreRange) {
      request.response.statusCode = rangeStatus;
      request.response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes ${mismatchedRange ? 0 : offset}-${bytes.length - 1}/${bytes.length}',
      );
    }
    request.response.contentLength = bytes.length - offset;
    sentBytes.add(bytes.length - offset);
    try {
      if (index == 0) {
        request.response.add(bytes.sublist(0, 8192));
        await request.response.flush();
        await release.future;
        if (dropConnection) {
          await request.response.close();
          return;
        }
        request.response.add(bytes.sublist(8192));
      } else {
        request.response.add(bytes.sublist(offset));
      }
      await request.response.close();
    } on SocketException {
      // A cancelled client deliberately closes this connection.
    } on HttpException {
      // A cancelled client deliberately closes this connection.
    }
  }

  Future<void> interrupt() async {
    var cancelled = false;
    await manager.download(
      model,
      onProgress: (progress) {
        if (!cancelled && (progress.receivedBytes ?? 0) >= 8192) {
          cancelled = true;
          manager.cancel(model.id);
        }
      },
    );
  }

  Future<void> close() async {
    if (!release.isCompleted) release.complete();
    await server.close(force: true);
  }
}
