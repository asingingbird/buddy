import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/services/models/mirror/mirror_resolver.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// A process kill during an install's last renames must not cost the verified
/// download or strand the folder it was replacing.
///
/// A multi-file install renames the previous folder aside, commits the
/// verified files into place and then deletes the set-aside copy. A kill
/// (a quit, a crash) can land between any two of those steps, and only the
/// next launch's reconcile can clean up after it. These tests stop a real
/// download at a rename, as a kill would, and let a fresh manager pick up.
class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

final _content = {
  'model.onnx': Uint8List.fromList(List.generate(4096, (i) => i % 251)),
  'tokens.txt': Uint8List.fromList(List.generate(512, (i) => i % 7)),
};

class _Resolver extends MirrorResolver {
  @override
  Future<ResolvedDownload> resolveFile({
    required String catalogId,
    required String relPath,
  }) async {
    final bytes = _content[relPath]!;
    return ResolvedDownload(
      urls: ['https://mirror.invalid/$relPath'],
      expectedBytes: bytes.length,
      sha256: sha256.convert(bytes).toString(),
    );
  }
}

/// Serves each file's bytes and counts how many it sent.
class _Mirror implements HttpClientAdapter {
  int sentBytes = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final bytes = _content[options.uri.pathSegments.last]!;
    sentBytes += bytes.length;
    return ResponseBody.fromBytes(bytes, 200);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory support;
  late AppDatabase db;
  late ProviderRepo repo;

  final model = SpeechModel(
    id: 'test-multifile-model',
    kind: ModelKind.stt,
    family: 'test',
    displayName: 'Test multi-file model',
    summary: 'test',
    sizeBytes: 4608,
    files: [
      for (final MapEntry(key: name, value: bytes) in _content.entries)
        ModelFile(relPath: name, url: '', sizeBytes: bytes.length),
    ],
  );

  Directory root() => Directory('${support.path}/speech_models');
  Directory installed() => Directory('${root().path}/${model.id}');
  Directory retained() => Directory('${root().path}/.${model.id}.partial');
  List<String> names() =>
      root()
          .listSync()
          .map((e) => e.uri.pathSegments.lastWhere((s) => s.isNotEmpty))
          .toList()
        ..sort();

  SpeechModelManager managerWith(
    _Mirror mirror, {
    SpeechDirectoryRename? renameDirectory,
  }) => SpeechModelManager(
    repo,
    resolver: _Resolver(),
    dio: Dio()..httpClientAdapter = mirror,
    renameDirectory: renameDirectory,
  );

  /// Starts a download whose [killedAt]-th rename never returns, like a
  /// process killed there; [afterRename] says whether that rename happened.
  Future<void> killDownloadAt(int killedAt, {required bool afterRename}) async {
    final stopped = Completer<void>();
    var renames = 0;
    final mgr = managerWith(
      _Mirror(),
      renameDirectory: (from, toPath) async {
        if (++renames < killedAt || afterRename) await from.rename(toPath);
        if (renames < killedAt) return;
        stopped.complete();
        await Completer<void>().future;
      },
    );
    unawaited(mgr.download(model));
    await stopped.future;
  }

  /// An incomplete earlier copy, which a download is allowed to replace.
  void writeIncompleteCopy() {
    File('${installed().path}/tokens.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('earlier copy');
  }

  setUp(() {
    support = Directory.systemTemp.createTempSync('speech-interrupted-install');
    PathProviderPlatform.instance = _Paths(support.path);
    db = AppDatabase(NativeDatabase.memory());
    repo = ProviderRepo(db);
  });

  tearDown(() async {
    await db.close();
    if (support.existsSync()) await support.delete(recursive: true);
  });

  test('a kill after every file verified keeps the download, and Resume '
      'installs it without downloading again', () async {
    writeIncompleteCopy();
    await killDownloadAt(1, afterRename: false);

    final mirror = _Mirror();
    final next = managerWith(mirror);
    await next.catalog();
    expect(
      [
        for (final f in model.files!) File('${retained().path}/${f.relPath}'),
      ].every((f) => f.existsSync()),
      isTrue,
      reason: 'the next launch must keep the verified files for Resume',
    );

    await next.download(model);
    expect(mirror.sentBytes, 0);
    expect(
      File('${installed().path}/model.onnx').readAsBytesSync(),
      _content['model.onnx'],
    );
    expect(names(), [model.id]);
    expect((await repo.downloadFor(model.id))?.isReady, isTrue);
  });

  test('a kill after the earlier copy was set aside puts it back', () async {
    writeIncompleteCopy();
    await killDownloadAt(1, afterRename: true);
    expect(installed().existsSync(), isFalse);

    final mirror = _Mirror();
    final next = managerWith(mirror);
    await next.catalog();
    expect(
      File('${installed().path}/tokens.txt').readAsStringSync(),
      'earlier copy',
    );
    expect(names(), ['.${model.id}.partial', model.id]);

    await next.download(model);
    expect(mirror.sentBytes, 0);
    expect(names(), [model.id]);
    expect((await repo.downloadFor(model.id))?.isReady, isTrue);
  });

  test('a kill after the commit removes the replaced copy and keeps the '
      'new install', () async {
    writeIncompleteCopy();
    await killDownloadAt(2, afterRename: true);

    await managerWith(_Mirror()).catalog();
    expect(names(), [model.id]);
    expect(
      File('${installed().path}/model.onnx').readAsBytesSync(),
      _content['model.onnx'],
    );
  });

  test(
    'a set-aside copy is left alone while its model is downloading',
    () async {
      final setAside = Directory('${installed().path}.replaced.1000')
        ..createSync(recursive: true);
      final mgr = managerWith(_Mirror())..debugTrackDownload(model.id);

      await mgr.reconcileFromDisk();

      expect(setAside.existsSync(), isTrue);
      expect(installed().existsSync(), isFalse);
    },
  );
}
