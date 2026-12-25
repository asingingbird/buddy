import 'package:flutter_test/flutter_test.dart';

import '../../tool/model_mirror/src/prepare.dart';
import '../../tool/model_mirror/src/remote_verify.dart';
import '../../tool/model_mirror/src/sources.dart';

const _shaA =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _shaB =
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

const _manifest = StagedManifest(
  repo: 'buddy-models',
  files: [
    StagedFile(
      repoPath: 'models/llm/demo/v1/model.bin',
      bytes: 17,
      sha256: _shaA,
    ),
  ],
);

class _FakeListing implements RemoteListing {
  _FakeListing(this.files);

  final List<RemoteFile> files;
  final List<String> listed = [];

  @override
  Future<List<RemoteFile>> list(MirrorSite site, String repo) async {
    listed.add(site.repoId(repo));
    return files;
  }
}

MirrorSources _sources() => MirrorSources.parse('''
{
  "repo": "buddy-models",
  "sites": {"cn": {"endpoint": "https://modelscope.cn", "namespace": "vendor"},
            "ai": {"endpoint": "https://www.modelscope.ai", "namespace": "vendor.ai"}},
  "artifacts": [
    {"id": "llm/demo", "catalogId": "demo", "catalog": "onDevice",
     "version": "v1", "origin": "download", "license": "MIT",
     "licenseDir": "demo",
     "files": [{"relPath": "model.bin", "url": "https://example.test/model.bin",
                "expectedBytes": 17}]}
  ]
}
''');

void main() {
  test('a site holding the staged bytes reports no mismatch', () {
    final mismatches = compareRemote(
      manifest: _manifest,
      remote: const [
        RemoteFile(
          path: 'models/llm/demo/v1/model.bin',
          bytes: 17,
          sha256: _shaA,
        ),
      ],
    );
    expect(mismatches, isEmpty);
  });

  test('a missing file is a mismatch', () {
    final mismatches = compareRemote(manifest: _manifest, remote: const []);
    expect(mismatches.single.path, 'models/llm/demo/v1/model.bin');
    expect(mismatches.single.reason, 'missing');
  });

  test('a wrong size is a mismatch', () {
    final mismatches = compareRemote(
      manifest: _manifest,
      remote: const [
        RemoteFile(
          path: 'models/llm/demo/v1/model.bin',
          bytes: 16,
          sha256: _shaA,
        ),
      ],
    );
    expect(mismatches.single.reason, contains('16 bytes'));
  });

  test('the right size with the wrong digest is still a mismatch', () {
    final mismatches = compareRemote(
      manifest: _manifest,
      remote: const [
        RemoteFile(
          path: 'models/llm/demo/v1/model.bin',
          bytes: 17,
          sha256: _shaB,
        ),
      ],
    );
    expect(mismatches.single.reason, contains('hashes to'));
  });

  test('a site that publishes no digest is trusted on size alone', () {
    final mismatches = compareRemote(
      manifest: _manifest,
      remote: const [
        RemoteFile(path: 'models/llm/demo/v1/model.bin', bytes: 17, sha256: ''),
      ],
    );
    expect(mismatches, isEmpty);
  });

  test('every requested site is checked under its own namespace', () async {
    final listing = _FakeListing(const [
      RemoteFile(
        path: 'models/llm/demo/v1/model.bin',
        bytes: 17,
        sha256: _shaA,
      ),
    ]);

    final result = await verifyRemote(
      sources: _sources(),
      manifest: _manifest,
      listing: listing,
      siteKeys: const ['cn', 'ai'],
    );

    expect(result.keys, containsAll(<String>['cn', 'ai']));
    expect(result.values.every((m) => m.isEmpty), isTrue);
    expect(listing.listed, ['vendor/buddy-models', 'vendor.ai/buddy-models']);
  });
}
