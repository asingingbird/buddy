import 'dart:io';

import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tool/model_mirror/src/sources.dart';

void main() {
  final sources = MirrorSources.load();

  test('no on-device chat model is mirrored any more', () {
    expect(
      sources.artifacts.where((a) => a.catalog == MirrorCatalog.onDevice),
      isEmpty,
    );
  });

  test('every speech catalog model is mirrored', () {
    final mirrored = {
      for (final a in sources.artifacts)
        if (a.catalog == MirrorCatalog.speech) a.catalogId,
    };
    for (final model in SpeechModelCatalog.all) {
      expect(mirrored, contains(model.id), reason: '${model.id} not mirrored');
    }
  });

  test('every OCR catalog item is mirrored file for file', () {
    for (final model in OcrModelCatalog.all) {
      final artifact = sources.artifacts.singleWhere(
        (entry) =>
            entry.catalog == MirrorCatalog.ocr && entry.catalogId == model.id,
      );
      expect(artifact.origin, MirrorOrigin.download);
      expect(
        {for (final file in artifact.files) file.relPath: file.expectedBytes},
        {for (final file in model.files) file.name: file.sizeBytes},
      );
    }
  });

  test('PP-OCRv6 small with the Korean recognizer is mirrored for the '
      'switch (IMG-1 and IMG-3, owner, 2026-11-21)', () {
    final small = sources.artifacts.singleWhere(
      (entry) => entry.catalogId == 'pp-ocrv6-small',
    );
    expect(small.catalog, MirrorCatalog.ocr);
    expect(small.licenseDir, 'ppocr-small');
    expect(small.files.map((file) => file.relPath).toSet(), {
      'ppocrv6_det.onnx',
      'ppocrv6_rec.onnx',
      'ppocrv6_dict.txt',
      'korean_rec.onnx',
      'korean_dict.txt',
    });
    expect(
      File('tool/model_mirror/licenses/ppocr-small/NOTICE').existsSync(),
      isTrue,
    );
  });

  test('mirrored downloads use the catalog urls', () {
    final speech = {for (final m in SpeechModelCatalog.all) m.id: m};
    for (final artifact in sources.artifacts) {
      if (artifact.catalog != MirrorCatalog.speech) continue;
      final model = speech[artifact.catalogId]!;
      if (model.isMultiFile) {
        expect(
          {for (final f in artifact.files) f.url},
          {for (final f in model.files!) f.url},
          reason: '${artifact.id} file urls drifted from the catalog',
        );
      } else {
        expect(artifact.files.single.url, model.downloadUrl);
      }
    }
  });

  test('no Gemma artifact is mirrored', () {
    expect(sources.artifacts.where((a) => a.id.contains('gemma')), isEmpty);
  });

  test('bundled artifacts come from repository assets that match', () async {
    final bundled = sources.artifacts
        .where((a) => a.origin == MirrorOrigin.repoAsset)
        .toList();
    expect(
      bundled.map((a) => a.id),
      containsAll(<String>['ocr/picodet-layout', 'vad/silero']),
    );
    for (final artifact in bundled) {
      for (final file in artifact.files) {
        final asset = File(file.assetPath!);
        expect(asset.existsSync(), isTrue, reason: file.assetPath);
        expect(asset.lengthSync(), file.expectedBytes, reason: file.assetPath);
        expect(file.knownSha256, isNotNull, reason: file.assetPath);
      }
    }
  });

  test('published paths are versioned and unique', () {
    final paths = <String>{};
    for (final artifact in sources.artifacts) {
      expect(artifact.repoPath, startsWith('models/'));
      expect(artifact.repoPath, endsWith('/${artifact.version}'));
      for (final file in artifact.files) {
        expect(
          paths.add('${artifact.repoPath}/${file.relPath}'),
          isTrue,
          reason: 'duplicate ${file.relPath} in ${artifact.id}',
        );
      }
    }
  });

  test('both sites are declared with their own namespace', () {
    expect(sources.repo, 'buddy-models');
    expect(sources.site('cn').namespace, 'bcsoft');
    expect(sources.site('ai').namespace, 'bcsoft');
    expect(sources.site('ai').endpoint, 'https://www.modelscope.ai');
    expect(sources.site('cn').repoId(sources.repo), 'bcsoft/buddy-models');
  });

  test('the ONNX Runtime 1.31.0 libraries are mirrored for picos from '
      'Microsoft\'s release archives, with their license and notices', () {
    final runtime = sources.byId('runtime/onnxruntime')!;
    expect(runtime.catalog, MirrorCatalog.external);
    expect(runtime.catalogId, isNull);
    expect(runtime.license, 'MIT');
    expect(runtime.files.map((file) => file.relPath).toSet(), {
      'windows-x86_64/onnxruntime.dll',
      'linux-x86_64/libonnxruntime.so.1.31.0',
      'macos-aarch64/libonnxruntime.1.31.0.dylib',
    });

    final dir = 'tool/model_mirror/licenses/${runtime.licenseDir}';
    for (final name in ['LICENSE', 'ThirdPartyNotices.txt', 'NOTICE']) {
      expect(File('$dir/$name').existsSync(), isTrue, reason: name);
    }
    // The notice names each archive, its digest and the member taken from it.
    final notice = File('$dir/NOTICE').readAsStringSync();
    for (final file in runtime.files) {
      final archive = file.archive!;
      expect(file.url, startsWith('https://github.com/microsoft/onnxruntime/'));
      expect(file.knownSha256, isNotNull, reason: file.relPath);
      expect(notice, contains(file.url));
      expect(notice, contains(archive.sha256));
      expect(notice, contains(archive.member));
    }
  });

  test('the Real-ESRGAN upscale models are mirrored for picos as its '
      'conversion script makes them, with their license and notice', () {
    for (final id in [
      'upscale/realesr-general-x4v3',
      'upscale/realesrgan-x4plus',
    ]) {
      final model = sources.byId(id)!;
      expect(model.catalog, MirrorCatalog.external);
      expect(model.origin, MirrorOrigin.converted);
      expect(model.license, 'BSD-3-Clause');
      final file = model.files.single;
      expect(file.convertedBy, contains('tool/upscale/convert.py'));
      expect(file.knownSha256, isNotNull);

      final dir = 'tool/model_mirror/licenses/${model.licenseDir}';
      expect(File('$dir/LICENSE').existsSync(), isTrue);
      // The notice names each file and the weights it was converted from.
      expect(File('$dir/NOTICE').readAsStringSync(), contains(file.relPath));
    }
  });

  group('the parser refuses a manifest it cannot trust', () {
    String manifestWith(String artifact) =>
        '''
{
  "repo": "buddy-models",
  "sites": {"cn": {"endpoint": "https://modelscope.cn", "namespace": "a"}},
  "artifacts": [$artifact]
}
''';

    test('an absolute file path', () {
      expect(
        () => MirrorSources.parse(
          manifestWith('''
{"id": "llm/x", "catalogId": "x", "catalog": "onDevice", "version": "v1",
 "origin": "download", "license": "MIT", "licenseDir": "x",
 "files": [{"relPath": "/etc/passwd", "url": "https://e/x", "expectedBytes": 1}]}
'''),
        ),
        throwsFormatException,
      );
    });

    test('a traversing file path', () {
      expect(
        () => MirrorSources.parse(
          manifestWith('''
{"id": "llm/x", "catalogId": "x", "catalog": "onDevice", "version": "v1",
 "origin": "download", "license": "MIT", "licenseDir": "x",
 "files": [{"relPath": "../x", "url": "https://e/x", "expectedBytes": 1}]}
'''),
        ),
        throwsFormatException,
      );
    });

    test('a download without a url', () {
      expect(
        () => MirrorSources.parse(
          manifestWith('''
{"id": "llm/x", "catalogId": "x", "catalog": "onDevice", "version": "v1",
 "origin": "download", "license": "MIT", "licenseDir": "x",
 "files": [{"relPath": "x", "expectedBytes": 1}]}
'''),
        ),
        throwsFormatException,
      );
    });

    test('a repo asset without an asset path', () {
      expect(
        () => MirrorSources.parse(
          manifestWith('''
{"id": "ocr/x", "catalog": "bundled", "version": "v1",
 "origin": "repoAsset", "license": "MIT", "licenseDir": "x",
 "files": [{"relPath": "x", "expectedBytes": 1}]}
'''),
        ),
        throwsFormatException,
      );
    });

    test('a zero byte size', () {
      expect(
        () => MirrorSources.parse(
          manifestWith('''
{"id": "llm/x", "catalogId": "x", "catalog": "onDevice", "version": "v1",
 "origin": "download", "license": "MIT", "licenseDir": "x",
 "files": [{"relPath": "x", "url": "https://e/x", "expectedBytes": 0}]}
'''),
        ),
        throwsFormatException,
      );
    });

    test('a malformed digest', () {
      expect(
        () => MirrorSources.parse(
          manifestWith('''
{"id": "llm/x", "catalogId": "x", "catalog": "onDevice", "version": "v1",
 "origin": "download", "license": "MIT", "licenseDir": "x",
 "files": [{"relPath": "x", "url": "https://e/x", "expectedBytes": 1,
            "knownSha256": "nope"}]}
'''),
        ),
        throwsFormatException,
      );
    });

    test('an unversioned directory', () {
      expect(
        () => MirrorSources.parse(
          manifestWith('''
{"id": "llm/x", "catalogId": "x", "catalog": "onDevice", "version": "latest",
 "origin": "download", "license": "MIT", "licenseDir": "x",
 "files": [{"relPath": "x", "url": "https://e/x", "expectedBytes": 1}]}
'''),
        ),
        throwsFormatException,
      );
    });

    test('two artifacts with the same id', () {
      const artifact = '''
{"id": "llm/x", "catalogId": "x", "catalog": "onDevice", "version": "v1",
 "origin": "download", "license": "MIT", "licenseDir": "x",
 "files": [{"relPath": "x", "url": "https://e/x", "expectedBytes": 1}]}
''';
      expect(
        () => MirrorSources.parse(manifestWith('$artifact, $artifact')),
        throwsFormatException,
      );
    });

    test('an archive member without the archive\'s digest', () {
      expect(
        () => MirrorSources.parse(
          manifestWith('''
{"id": "runtime/x", "catalog": "external", "version": "v1",
 "origin": "download", "license": "MIT", "licenseDir": "x",
 "files": [{"relPath": "x", "url": "https://e/x.zip", "expectedBytes": 1,
            "archiveMember": "x", "archiveBytes": 1}]}
'''),
        ),
        throwsFormatException,
      );
    });

    test('an archive that is neither a zip nor a tarball', () {
      expect(
        () => MirrorSources.parse(
          manifestWith('''
{"id": "runtime/x", "catalog": "external", "version": "v1",
 "origin": "download", "license": "MIT", "licenseDir": "x",
 "files": [{"relPath": "x", "url": "https://e/x.7z", "expectedBytes": 1,
            "archiveMember": "x", "archiveBytes": 1,
            "archiveSha256": "${'a' * 64}"}]}
'''),
        ),
        throwsFormatException,
      );
    });

    test('a traversing archive member', () {
      expect(
        () => MirrorSources.parse(
          manifestWith('''
{"id": "runtime/x", "catalog": "external", "version": "v1",
 "origin": "download", "license": "MIT", "licenseDir": "x",
 "files": [{"relPath": "x", "url": "https://e/x.tgz", "expectedBytes": 1,
            "archiveMember": "../x", "archiveBytes": 1,
            "archiveSha256": "${'a' * 64}"}]}
'''),
        ),
        throwsFormatException,
      );
    });

    test('an external artifact that names a Buddy catalog entry', () {
      expect(
        () => MirrorSources.parse(
          manifestWith('''
{"id": "runtime/x", "catalogId": "x", "catalog": "external", "version": "v1",
 "origin": "download", "license": "MIT", "licenseDir": "x",
 "files": [{"relPath": "x", "url": "https://e/x", "expectedBytes": 1}]}
'''),
        ),
        throwsFormatException,
      );
    });

    test('a converted file without its digest', () {
      expect(
        () => MirrorSources.parse(
          manifestWith('''
{"id": "upscale/x", "catalog": "external", "version": "v1",
 "origin": "converted", "license": "MIT", "licenseDir": "x",
 "files": [{"relPath": "x", "convertedBy": "convert.py", "expectedBytes": 1}]}
'''),
        ),
        throwsFormatException,
      );
    });

    test('a converted file with a url', () {
      expect(
        () => MirrorSources.parse(
          manifestWith('''
{"id": "upscale/x", "catalog": "external", "version": "v1",
 "origin": "converted", "license": "MIT", "licenseDir": "x",
 "files": [{"relPath": "x", "convertedBy": "convert.py", "url": "https://e/x",
            "expectedBytes": 1, "knownSha256": "${'a' * 64}"}]}
'''),
        ),
        throwsFormatException,
      );
    });
  });
}
