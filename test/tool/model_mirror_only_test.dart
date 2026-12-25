import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/model_mirror/src/fetcher.dart';
import '../../tool/model_mirror/src/prepare.dart';
import '../../tool/model_mirror/src/sources.dart';
import '../../tool/model_mirror/src/staged_manifest.dart';
import '../../tool/model_mirror/src/upload.dart';
import '../support/mirror_receipt.dart';

// `--only <artifact id>` stages, uploads and verifies one artifact without
// the rest of the mirror, and a targeted upload is added to the receipt's
// targetedUploadAddenda instead of replacing the receipt.

final _sources = MirrorSources.parse('''
{
  "repo": "buddy-models",
  "sites": {"cn": {"endpoint": "https://modelscope.cn", "namespace": "a"}},
  "artifacts": [
    {"id": "ocr/one", "catalog": "bundled", "version": "v1",
     "origin": "repoAsset", "license": "MIT", "licenseDir": "one",
     "files": [{"relPath": "one.onnx", "assetPath": "assets/one.onnx",
                "expectedBytes": 3}]},
    {"id": "vad/two", "catalog": "bundled", "version": "v1",
     "origin": "repoAsset", "license": "MIT", "licenseDir": "two",
     "files": [{"relPath": "two.onnx", "assetPath": "assets/two.onnx",
                "expectedBytes": 3}]}
  ]
}
''');

StagedFile _file(String path) =>
    StagedFile(repoPath: path, bytes: 3, sha256: '0' * 64);

final _one = _file('models/ocr/one/v1/one.onnx');
final _two = _file('models/vad/two/v1/two.onnx');

void main() {
  late Directory staging;

  setUp(() async {
    staging = await Directory.systemTemp.createTemp('mirror_only_');
  });

  tearDown(() async {
    if (staging.existsSync()) await staging.delete(recursive: true);
  });

  test('prepare --only stages just that artifact, and its manifest says '
      'so', () async {
    final repoRoot = await Directory.systemTemp.createTemp('mirror_only_repo_');
    addTearDown(() => repoRoot.delete(recursive: true));
    for (final name in ['one', 'two']) {
      File('${repoRoot.path}/assets/$name.onnx')
        ..createSync(recursive: true)
        ..writeAsStringSync(name.padRight(3));
    }

    final manifest = await prepareAll(
      sources: _sources,
      staging: staging,
      fetcher: _RefusingFetcher(),
      only: const ['vad/two'],
      repoRoot: repoRoot.path,
    );
    await manifest.write(staging);

    expect(manifest.files.map((f) => f.repoPath), [_two.repoPath]);
    expect(File('${staging.path}/${_one.repoPath}').existsSync(), isFalse);
    expect(readStagedManifest(staging).only, ['vad/two']);
  });

  test('prepare --only refuses an artifact sources.json does not '
      'have', () async {
    await expectLater(
      prepareAll(
        sources: _sources,
        staging: staging,
        fetcher: _RefusingFetcher(),
        only: const ['vad/three'],
      ),
      throwsFormatException,
    );
  });

  test('upload and verify-remote with --only take that artifact\'s files '
      'from a full manifest', () {
    final full = StagedManifest(repo: 'buddy-models', files: [_one, _two]);

    final selected = selectStaged(
      manifest: full,
      sources: _sources,
      ids: const ['vad/two'],
    );

    expect(selected.files, [_two]);
    expect(selected.only, ['vad/two']);
    expect(
      selectStaged(manifest: full, sources: _sources, ids: const []),
      same(full),
    );
  });

  test('a manifest prepared with --only is not taken for the whole mirror, '
      'nor for an artifact it does not hold', () {
    final targeted = StagedManifest(
      repo: 'buddy-models',
      files: [_two],
      only: const ['vad/two'],
    );

    expect(
      () => selectStaged(manifest: targeted, sources: _sources, ids: const []),
      throwsStateError,
    );
    expect(
      () => selectStaged(
        manifest: targeted,
        sources: _sources,
        ids: const ['ocr/one'],
      ),
      throwsStateError,
    );
    expect(
      selectStaged(
        manifest: targeted,
        sources: _sources,
        ids: const ['vad/two'],
      ).files,
      [_two],
    );
  });

  test('a targeted upload is added to the receipt\'s addenda, keeping the '
      'full upload and the earlier addenda', () async {
    final path = '${staging.path}/upload-receipt.json';
    File('tool/model_mirror/upload-receipt.json').copySync(path);
    final before = jsonDecode(File(path).readAsStringSync()) as Map;

    await TargetedUploadAddendum(
      artifacts: const ['vad/two'],
      sites: const ['cn', 'ai'],
      files: [_two],
      uploadedAt: DateTime(2026, 12, 8, 23, 30),
    ).write(path, UploadReceipt.read(path));

    final after = jsonDecode(File(path).readAsStringSync()) as Map;
    expect(after['files'], before['files']);
    expect(after['uploadedAt'], before['uploadedAt']);
    final addenda = after['targetedUploadAddenda'] as List;
    final earlier = before['targetedUploadAddenda'] as List;
    expect(addenda.sublist(0, earlier.length), earlier);
    final added = addenda.last as Map;
    expect(added['date'], '2026-12-08');
    expect(added['sites'], ['cn', 'ai']);
    expect(added['note'], contains('vad/two'));
    expect(newestReceiptRecord(after, _two.repoPath), _two.toJson());
  });

  test('a targeted upload after a full one starts the addenda', () async {
    final path = '${staging.path}/upload-receipt.json';
    await UploadReceipt(
      repo: 'buddy-models',
      sites: const ['cn'],
      files: [_one],
      uploadedAt: DateTime.utc(2026, 12, 1),
    ).write(path);

    await TargetedUploadAddendum(
      artifacts: const ['vad/two'],
      sites: const ['cn'],
      files: [_two],
      uploadedAt: DateTime(2026, 12, 8),
    ).write(path, UploadReceipt.read(path));

    final after = jsonDecode(File(path).readAsStringSync()) as Map;
    expect(after.keys.toList(), [
      'schemaVersion',
      'repo',
      'sites',
      'uploadedAt',
      'targetedUploadAddenda',
      'files',
    ]);
    expect(newestReceiptRecord(after, _one.repoPath), _one.toJson());
    expect(newestReceiptRecord(after, _two.repoPath), _two.toJson());
  });

  test('a targeted upload without a receipt to add to is refused', () {
    expect(
      () => UploadReceipt.read('${staging.path}/upload-receipt.json'),
      throwsStateError,
    );
  });
}

class _RefusingFetcher implements Fetcher {
  @override
  Future<int> download(String url, File dest) =>
      throw StateError('must not download $url');
}
