import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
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

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

/// Resolves to one fixed URL whose digest matches [bytes], so a crafted
/// archive passes the sha256 check and reaches the extractor.
class _FixedUrlResolver extends MirrorResolver {
  _FixedUrlResolver(this.url, this.bytes) : super();
  final String url;
  final List<int> bytes;

  @override
  Future<ResolvedDownload> resolveSingle({required String catalogId}) async =>
      ResolvedDownload(
        urls: [url],
        expectedBytes: bytes.length,
        sha256: sha256.convert(bytes).toString(),
      );
}

/// Serves fixed bytes for any request, standing in for a mirror.
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.bytes);
  final List<int> bytes;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromBytes(bytes, 200);

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('accepts a confined archive entry', () {
    expect(
      validateSpeechArchiveEntry('model/weights/model.onnx'),
      'model/weights/model.onnx',
    );
  });

  for (final path in [
    '../escape',
    'model/../../escape',
    '/absolute',
    r'C:\absolute',
    r'model\..\escape',
    'model/./file',
  ]) {
    test('rejects unsafe archive path $path', () {
      expect(() => validateSpeechArchiveEntry(path), throwsFormatException);
    });
  }

  test('rejects a late second top-level root before activation', () {
    expect(
      () => validateSpeechArchiveEntries([
        'expected/partial.onnx',
        'second-root/file',
      ]),
      throwsFormatException,
    );
  });

  // SPEECH-52 line 1: the extractor's own refusals were tested only as
  // helpers; with all three taken out of it every archive test passed. The
  // real download, over crafted archives whose digest matches (the sha256
  // is the first guard, these checks the second), refuses each: nothing is
  // installed and nothing lands outside the staging folder.
  group('the speech archive extractor', () {
    late Directory support;
    late AppDatabase db;
    const topDir = 'sherpa-test-archive';
    final model = SpeechModel(
      id: 'test-archive-model',
      kind: ModelKind.stt,
      family: 'test',
      displayName: 'Test Archive Model',
      summary: 'test',
      downloadUrl: 'https://example.invalid/$topDir.tar.bz2',
      sizeBytes: 0,
    );

    setUp(() {
      support = Directory.systemTemp.createTempSync('speech-archive-safety');
      PathProviderPlatform.instance = _FakePathProvider(support.path);
      db = AppDatabase(NativeDatabase.memory());
    });
    tearDown(() async {
      await db.close();
      if (support.existsSync()) await support.delete(recursive: true);
    });

    ArchiveFile file(String name) {
      final bytes = utf8.encode('x');
      return ArchiveFile(name, bytes.length, bytes);
    }

    Future<Object?> install(List<ArchiveFile> entries) async {
      final archive = Archive();
      entries.forEach(archive.addFile);
      final bytes = BZip2Encoder().encode(TarEncoder().encode(archive));
      final manager = SpeechModelManager(
        ProviderRepo(db),
        resolver: _FixedUrlResolver('http://fixed/x.tar.bz2', bytes),
        dio: Dio()..httpClientAdapter = _FakeAdapter(bytes),
      );
      try {
        await manager.download(model);
        return null;
      } on Object catch (error) {
        expect(await manager.installedDirFor(model.id), isNull);
        return error;
      }
    }

    List<String> filesUnderSupport() => [
      for (final f in support.listSync(recursive: true, followLinks: false))
        f.path.substring(support.path.length),
    ];

    // Each bad entry comes after a good one, so a check made only as the
    // entries are written would already have written the first.
    final cases = <String, (List<ArchiveFile>, String)>{
      'a link': (
        [file('$topDir/model.bin'), ArchiveFile.symlink('$topDir/link', '/')],
        'Archive links are not allowed',
      ),
      "a '..' entry": (
        [file('$topDir/model.bin'), file('$topDir/../../escape-dotdot')],
        'Unsafe archive path',
      ),
      'an absolute entry': (
        [file('$topDir/model.bin'), file('/escape-absolute')],
        'Absolute archive path',
      ),
      'a second top-level folder': (
        [file('$topDir/model.bin'), file('second-root/file')],
        'multiple top-level roots',
      ),
    };
    for (final MapEntry(key: what, value: (entries, why)) in cases.entries) {
      test('refuses an archive with $what', () async {
        final error = await install(entries);
        expect(error, isA<FormatException>());
        expect('$error', contains(why));
        expect(filesUnderSupport(), [
          '/speech_models',
        ], reason: 'nothing installed, nothing left, nothing outside');
      });
    }

    test('refuses an empty archive', () async {
      expect(await install([]), isNotNull);
    });

    test('installs an archive with one top-level folder', () async {
      expect(await install([file('$topDir/model.bin')]), isNull);
      expect(
        File('${support.path}/speech_models/$topDir/model.bin').existsSync(),
        isTrue,
      );
    });
  });
}
