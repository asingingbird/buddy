import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tool/model_mirror/src/fetcher.dart';
import '../../tool/model_mirror/src/hashing.dart';
import '../../tool/model_mirror/src/modelscope_cli.dart';
import '../../tool/model_mirror/src/prepare.dart';
import '../../tool/model_mirror/src/sources.dart';
import '../../tool/model_mirror/src/upload.dart';

/// Serves a small body with real Range support, so resume is exercised without
/// downloading a multi-GB artifact.
class _Fixture {
  _Fixture(this.server, this.body);

  final HttpServer server;
  final List<int> body;
  int requests = 0;
  final List<String?> ranges = [];

  static Future<_Fixture> start(String text) => serve(utf8.encode(text));

  static Future<_Fixture> serve(List<int> body) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fixture = _Fixture(server, body);
    server.listen((request) async {
      fixture.requests++;
      final range = request.headers.value(HttpHeaders.rangeHeader);
      fixture.ranges.add(range);
      final total = fixture.body.length;
      if (range != null) {
        final start = int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)![1]!);
        request.response.statusCode = HttpStatus.partialContent;
        request.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-${total - 1}/$total',
        );
        request.response.add(fixture.body.sublist(start));
      } else {
        request.response.add(fixture.body);
      }
      await request.response.close();
    });
    return fixture;
  }

  String get url => 'http://${server.address.address}:${server.port}/model.bin';

  /// The fixture's body under [name], for a source whose URL decides how the
  /// body is read.
  String urlFor(String name) =>
      'http://${server.address.address}:${server.port}/$name';

  Future<void> stop() => server.close(force: true);
}

MirrorSources _sourcesFor(String url, int bytes, {String? sha}) =>
    MirrorSources.parse('''
{
  "repo": "buddy-models",
  "sites": {"cn": {"endpoint": "https://modelscope.cn", "namespace": "a"},
            "ai": {"endpoint": "https://www.modelscope.ai", "namespace": "b"}},
  "artifacts": [
    {"id": "llm/demo", "catalogId": "demo", "catalog": "onDevice",
     "version": "v1", "origin": "download", "license": "MIT",
     "licenseDir": "demo",
     "files": [{"relPath": "model.bin", "url": "$url",
                "expectedBytes": $bytes${sha == null ? '' : ', "knownSha256": "$sha"'}}]}
  ]
}
''');

void main() {
  late Directory staging;

  setUp(() async {
    staging = await Directory.systemTemp.createTemp('mirror_prepare_');
  });

  tearDown(() async {
    if (staging.existsSync()) await staging.delete(recursive: true);
  });

  test('stages a download and records its real digest', () async {
    const text = 'buddy model bytes';
    final fixture = await _Fixture.start(text);
    addTearDown(fixture.stop);

    final manifest = await prepareAll(
      sources: _sourcesFor(fixture.url, text.length),
      staging: staging,
      fetcher: HttpFetcher(),
    );

    final staged = File('${staging.path}/models/llm/demo/v1/model.bin');
    expect(staged.readAsStringSync(), text);
    expect(manifest.files.single.repoPath, 'models/llm/demo/v1/model.bin');
    expect(manifest.files.single.bytes, text.length);
    expect(manifest.files.single.sha256, await sha256OfFile(staged));
  });

  test('resumes a partial download instead of starting over', () async {
    const text = 'buddy model bytes';
    final fixture = await _Fixture.start(text);
    addTearDown(fixture.stop);

    final staged = File('${staging.path}/models/llm/demo/v1/model.bin')
      ..createSync(recursive: true)
      ..writeAsStringSync(text.substring(0, 6));

    await prepareAll(
      sources: _sourcesFor(fixture.url, text.length),
      staging: staging,
      fetcher: HttpFetcher(),
    );

    expect(staged.readAsStringSync(), text);
    expect(fixture.ranges.single, 'bytes=6-');
  });

  test('a staged file with the wrong digest is fetched again', () async {
    const text = 'buddy model bytes';
    final fixture = await _Fixture.start(text);
    addTearDown(fixture.stop);
    final seed = File('${staging.path}/seed')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
    final sha = await sha256OfFile(seed);
    await seed.delete();

    File('${staging.path}/models/llm/demo/v1/model.bin')
      ..createSync(recursive: true)
      ..writeAsStringSync('WRONG CONTENT BYT');

    await prepareAll(
      sources: _sourcesFor(fixture.url, text.length, sha: sha),
      staging: staging,
      fetcher: HttpFetcher(),
    );

    expect(fixture.requests, 1);
    expect(
      File('${staging.path}/models/llm/demo/v1/model.bin').readAsStringSync(),
      text,
    );
  });

  test('a truncated download fails instead of being published', () async {
    final fixture = await _Fixture.start('short');
    addTearDown(fixture.stop);

    await expectLater(
      prepareAll(
        sources: _sourcesFor(fixture.url, 999),
        staging: staging,
        fetcher: HttpFetcher(),
      ),
      throwsA(isA<StateError>()),
    );
  });

  test('copies repository assets rather than downloading them', () async {
    final repoRoot = await Directory.systemTemp.createTemp('mirror_repo_');
    addTearDown(() => repoRoot.delete(recursive: true));
    const text = 'bundled asset';
    File('${repoRoot.path}/assets/demo.onnx')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);

    final sources = MirrorSources.parse('''
{
  "repo": "buddy-models",
  "sites": {"cn": {"endpoint": "https://modelscope.cn", "namespace": "a"}},
  "artifacts": [
    {"id": "vad/demo", "catalog": "bundled", "version": "v1",
     "origin": "repoAsset", "license": "MIT", "licenseDir": "demo",
     "files": [{"relPath": "demo.onnx", "assetPath": "assets/demo.onnx",
                "expectedBytes": ${text.length}}]}
  ]
}
''');

    final manifest = await prepareAll(
      sources: sources,
      staging: staging,
      fetcher: _RefusingFetcher(),
      repoRoot: repoRoot.path,
    );

    expect(
      File('${staging.path}/models/vad/demo/v1/demo.onnx').readAsStringSync(),
      text,
    );
    expect(manifest.files.single.bytes, text.length);
  });

  test('copies a converted file from the folder --from names, checked '
      'against its pinned digest', () async {
    final converted = await Directory.systemTemp.createTemp('mirror_conv_');
    addTearDown(() => converted.delete(recursive: true));
    const text = 'converted model';
    final made = File('${converted.path}/demo.onnx')..writeAsStringSync(text);
    final sha = await sha256OfFile(made);

    MirrorSources sourcesWith(String digest) => MirrorSources.parse('''
{
  "repo": "buddy-models",
  "sites": {"cn": {"endpoint": "https://modelscope.cn", "namespace": "a"}},
  "artifacts": [
    {"id": "upscale/demo", "catalog": "external", "version": "v1",
     "origin": "converted", "license": "MIT", "licenseDir": "demo",
     "files": [{"relPath": "demo.onnx", "convertedBy": "convert.py",
                "expectedBytes": ${text.length}, "knownSha256": "$digest"}]}
  ]
}
''');

    // Without --from there is nothing to copy it from.
    await expectLater(
      prepareAll(
        sources: sourcesWith(sha),
        staging: staging,
        fetcher: _RefusingFetcher(),
      ),
      throwsA(isA<StateError>()),
    );

    final manifest = await prepareAll(
      sources: sourcesWith(sha),
      staging: staging,
      fetcher: _RefusingFetcher(),
      convertedFrom: converted.path,
    );
    expect(
      File(
        '${staging.path}/models/upscale/demo/v1/demo.onnx',
      ).readAsStringSync(),
      text,
    );
    expect(manifest.files.single.sha256, sha);

    // A conversion that made other bytes is refused.
    await File('${staging.path}/models/upscale/demo/v1/demo.onnx').delete();
    await expectLater(
      prepareAll(
        sources: sourcesWith('0' * 64),
        staging: staging,
        fetcher: _RefusingFetcher(),
        convertedFrom: converted.path,
      ),
      throwsA(isA<StateError>()),
    );
  });

  test('an artifact ships with its license beside the weights', () async {
    final repoRoot = await Directory.systemTemp.createTemp('mirror_lic_');
    addTearDown(() => repoRoot.delete(recursive: true));
    File('${repoRoot.path}/tool/model_mirror/licenses/demo/LICENSE')
      ..createSync(recursive: true)
      ..writeAsStringSync('Apache License 2.0 text');
    File('${repoRoot.path}/tool/model_mirror/licenses/demo/NOTICE')
      ..createSync(recursive: true)
      ..writeAsStringSync('Original authors; quantized to GGUF.');

    const text = 'buddy model bytes';
    final fixture = await _Fixture.start(text);
    addTearDown(fixture.stop);

    final manifest = await prepareAll(
      sources: _sourcesFor(fixture.url, text.length),
      staging: staging,
      fetcher: HttpFetcher(),
      repoRoot: repoRoot.path,
    );

    expect(
      manifest.files.map((f) => f.repoPath),
      containsAll(<String>[
        'models/llm/demo/v1/model.bin',
        'models/llm/demo/v1/LICENSE',
        'models/llm/demo/v1/NOTICE',
      ]),
    );
    expect(
      File('${staging.path}/models/llm/demo/v1/LICENSE').readAsStringSync(),
      'Apache License 2.0 text',
    );
  });

  test('the manifest is stable across repeated preparation', () async {
    const text = 'buddy model bytes';
    final fixture = await _Fixture.start(text);
    addTearDown(fixture.stop);
    final sources = _sourcesFor(fixture.url, text.length);

    final first = await prepareAll(
      sources: sources,
      staging: staging,
      fetcher: HttpFetcher(),
    );
    final firstFile = await first.write(staging);
    final firstText = firstFile.readAsStringSync();

    final second = await prepareAll(
      sources: sources,
      staging: staging,
      fetcher: HttpFetcher(),
    );
    final secondFile = await second.write(staging);

    expect(secondFile.readAsStringSync(), firstText);
  });

  test('upload publishes the staged tree to both sites', () async {
    const text = 'buddy model bytes';
    final fixture = await _Fixture.start(text);
    addTearDown(fixture.stop);
    final sources = _sourcesFor(fixture.url, text.length);
    final manifest = await prepareAll(
      sources: sources,
      staging: staging,
      fetcher: HttpFetcher(),
    );

    final cli = RecordingMsCli();
    await Uploader(sources: sources, cli: cli, staging: staging).upload(
      manifest: manifest,
      siteKeys: ['cn', 'ai'],
      tokens: {'cn': 'cn-token', 'ai': 'ai-token'},
    );

    final repos = [for (final call in cli.calls) call.argv[1]];
    expect(repos, contains('a/buddy-models'));
    expect(repos, contains('b/buddy-models'));
    expect(
      cli.calls.where((c) => c.argv.first == 'upload').map((c) => c.argv[3]),
      contains('models/llm/demo/v1'),
    );
  });

  test(
    'a resume cache from one site cannot make the next site skip files',
    () async {
      const text = 'buddy model bytes';
      final fixture = await _Fixture.start(text);
      addTearDown(fixture.stop);
      final sources = _sourcesFor(fixture.url, text.length);
      final manifest = await prepareAll(
        sources: sources,
        staging: staging,
        fetcher: HttpFetcher(),
      );
      final cache = File('${staging.path}/models/llm/demo/v1/.ms_upload_cache');
      final cachePresent = <bool>[];
      final cli = _CacheWritingCli(cache, cachePresent);

      await Uploader(sources: sources, cli: cli, staging: staging).upload(
        manifest: manifest,
        siteKeys: ['cn', 'ai'],
        tokens: {'cn': 'cn-token', 'ai': 'ai-token'},
      );

      expect(cachePresent, [false, false]);
    },
  );

  test('the token never reaches argv, only the child environment', () async {
    const secret = 'ms-SECRET-do-not-leak';
    const text = 'buddy model bytes';
    final fixture = await _Fixture.start(text);
    addTearDown(fixture.stop);
    final sources = _sourcesFor(fixture.url, text.length);
    final manifest = await prepareAll(
      sources: sources,
      staging: staging,
      fetcher: HttpFetcher(),
    );

    final cli = RecordingMsCli();
    await Uploader(
      sources: sources,
      cli: cli,
      staging: staging,
    ).upload(manifest: manifest, siteKeys: ['cn'], tokens: {'cn': secret});

    for (final call in cli.calls) {
      expect(call.argv.join(' '), isNot(contains(secret)));
      expect(call.env[Uploader.tokenEnvVar], secret);
      expect(call.env[Uploader.endpointEnvVar], 'https://modelscope.cn');
    }
  });

  test(
    'each site is named by its domain, which the pinned CLI reads',
    () async {
      const text = 'buddy model bytes';
      final fixture = await _Fixture.start(text);
      addTearDown(fixture.stop);
      final sources = _sourcesFor(fixture.url, text.length);
      final manifest = await prepareAll(
        sources: sources,
        staging: staging,
        fetcher: HttpFetcher(),
      );

      final cli = RecordingMsCli();
      await Uploader(sources: sources, cli: cli, staging: staging).upload(
        manifest: manifest,
        siteKeys: ['cn', 'ai'],
        tokens: {'cn': 'cn-token', 'ai': 'ai-token'},
      );

      // modelscope 1.35.4 ignores MODELSCOPE_ENDPOINT: without a domain it
      // looks for the repo on the CN site first, so an AI upload went to CN.
      for (final call in cli.calls) {
        final cn = call.env[Uploader.tokenEnvVar] == 'cn-token';
        expect(
          call.env[Uploader.domainEnvVar],
          cn ? 'modelscope.cn' : 'www.modelscope.ai',
        );
      }
      expect(cli.calls.map((c) => c.env[Uploader.domainEnvVar]).toSet(), {
        'modelscope.cn',
        'www.modelscope.ai',
      });
    },
  );

  test('a dry run sends nothing', () async {
    const text = 'buddy model bytes';
    final fixture = await _Fixture.start(text);
    addTearDown(fixture.stop);
    final sources = _sourcesFor(fixture.url, text.length);
    final manifest = await prepareAll(
      sources: sources,
      staging: staging,
      fetcher: HttpFetcher(),
    );

    final cli = RecordingMsCli();
    final planned = await Uploader(sources: sources, cli: cli, staging: staging)
        .upload(
          manifest: manifest,
          siteKeys: ['cn', 'ai'],
          tokens: {'cn': 'x', 'ai': 'y'},
          dryRun: true,
        );

    expect(cli.calls, isEmpty);
    expect(planned, isNotEmpty);
  });

  test('a missing token stops the upload', () async {
    const text = 'buddy model bytes';
    final fixture = await _Fixture.start(text);
    addTearDown(fixture.stop);
    final sources = _sourcesFor(fixture.url, text.length);
    final manifest = await prepareAll(
      sources: sources,
      staging: staging,
      fetcher: HttpFetcher(),
    );

    await expectLater(
      Uploader(
        sources: sources,
        cli: RecordingMsCli(),
        staging: staging,
      ).upload(manifest: manifest, siteKeys: ['cn'], tokens: const {}),
      throwsA(isA<StateError>()),
    );
  });

  test('the receipt records what was published, without the token', () async {
    final receipt = UploadReceipt(
      repo: 'buddy-models',
      sites: const ['cn', 'ai'],
      files: const [
        StagedFile(
          repoPath: 'models/llm/demo/v1/model.bin',
          bytes: 17,
          sha256:
              '0000000000000000000000000000000000000000000000000000000000000000',
        ),
      ],
      uploadedAt: DateTime.utc(2026, 8, 17),
    );
    final file = await receipt.write('${staging.path}/receipt.json');
    final text = file.readAsStringSync();

    expect(text, contains('models/llm/demo/v1/model.bin'));
    expect(text, contains('"sites"'));
    expect(text.toLowerCase(), isNot(contains('token')));
  });

  group('a file published only inside an archive', () {
    const member = 'pkg-1.0/lib/libdemo.so';
    const library = 'library bytes';
    const stagedPath = 'models/runtime/demo/v1/linux/libdemo.so';

    Archive packed(String name) => Archive()
      ..addFile(ArchiveFile.bytes('pkg-1.0/LICENSE', utf8.encode('MIT')))
      ..addFile(ArchiveFile.bytes(name, utf8.encode(library)));

    MirrorSources sourcesFor(
      String url,
      List<int> archive, {
      String? archiveSha,
      String named = member,
    }) => MirrorSources.parse('''
{
  "repo": "buddy-models",
  "sites": {"cn": {"endpoint": "https://modelscope.cn", "namespace": "a"}},
  "artifacts": [
    {"id": "runtime/demo", "catalog": "external", "version": "v1",
     "origin": "download", "license": "MIT", "licenseDir": "demo",
     "files": [{"relPath": "linux/libdemo.so", "url": "$url",
                "archiveMember": "$named",
                "archiveBytes": ${archive.length},
                "archiveSha256": "${archiveSha ?? sha256.convert(archive)}",
                "expectedBytes": ${library.length}}]}
  ]
}
''');

    test('a zip member is staged, and only the member is published', () async {
      final zip = ZipEncoder().encode(packed(member));
      final fixture = await _Fixture.serve(zip);
      addTearDown(fixture.stop);

      final manifest = await prepareAll(
        sources: sourcesFor(fixture.urlFor('pkg.zip'), zip),
        staging: staging,
        fetcher: HttpFetcher(),
      );

      final staged = File('${staging.path}/$stagedPath');
      expect(staged.readAsStringSync(), library);
      expect(manifest.files.map((f) => f.repoPath), [stagedPath]);
      expect(manifest.files.single.sha256, await sha256OfFile(staged));
    });

    test('a tarball member is staged, also when the tarball names it '
        './member as the macOS ONNX Runtime archive does', () async {
      final tgz = GZipEncoder().encode(
        TarEncoder().encode(packed('./$member')),
      );
      final fixture = await _Fixture.serve(tgz);
      addTearDown(fixture.stop);

      await prepareAll(
        sources: sourcesFor(fixture.urlFor('pkg.tgz'), tgz),
        staging: staging,
        fetcher: HttpFetcher(),
      );

      expect(File('${staging.path}/$stagedPath').readAsStringSync(), library);
    });

    test('a staged member is reused without fetching its archive', () async {
      final zip = ZipEncoder().encode(packed(member));
      final fixture = await _Fixture.serve(zip);
      addTearDown(fixture.stop);
      final sources = sourcesFor(fixture.urlFor('pkg.zip'), zip);

      await prepareAll(
        sources: sources,
        staging: staging,
        fetcher: HttpFetcher(),
      );
      File('${staging.path}/archives/pkg.zip').deleteSync();
      await prepareAll(
        sources: sources,
        staging: staging,
        fetcher: _RefusingFetcher(),
      );

      expect(fixture.requests, 1);
    });

    test('an archive with the wrong digest is refused before anything is '
        'extracted', () async {
      final zip = ZipEncoder().encode(packed(member));
      final fixture = await _Fixture.serve(zip);
      addTearDown(fixture.stop);

      await expectLater(
        prepareAll(
          sources: sourcesFor(
            fixture.urlFor('pkg.zip'),
            zip,
            archiveSha: '0' * 64,
          ),
          staging: staging,
          fetcher: HttpFetcher(),
        ),
        throwsA(isA<StateError>()),
      );
      expect(File('${staging.path}/$stagedPath').existsSync(), isFalse);
    });

    test('an archive without the member is refused', () async {
      final tgz = GZipEncoder().encode(TarEncoder().encode(packed(member)));
      final fixture = await _Fixture.serve(tgz);
      addTearDown(fixture.stop);

      await expectLater(
        prepareAll(
          sources: sourcesFor(
            fixture.urlFor('pkg.tgz'),
            tgz,
            named: 'pkg-1.0/lib/libother.so',
          ),
          staging: staging,
          fetcher: HttpFetcher(),
        ),
        throwsA(isA<StateError>()),
      );
      expect(File('${staging.path}/$stagedPath').existsSync(), isFalse);
    });
  });
}

class _RefusingFetcher implements Fetcher {
  @override
  Future<int> download(String url, File dest) =>
      throw StateError('must not download $url');
}

/// Leaves a resume cache behind after every folder upload, like the real CLI,
/// and records whether one was already there when the upload started.
class _CacheWritingCli implements MsCli {
  _CacheWritingCli(this.cache, this.presentAtUpload);

  final File cache;
  final List<bool> presentAtUpload;

  @override
  Future<void> run(
    List<String> argv, {
    required Map<String, String> env,
  }) async {
    if (argv.first != 'upload') return;
    presentAtUpload.add(cache.existsSync());
    await cache.writeAsString('{"repo_id": "${argv[1]}"}');
  }
}
