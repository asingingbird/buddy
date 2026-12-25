import 'package:buddy/services/models/mirror/mirror_manifest.dart';
import 'package:buddy/services/models/mirror/mirror_source.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

/// The generated mirror manifest is what lets a download fall back to another
/// host, so it has to stay in step with the catalogs it serves. These are the
/// invariants a regeneration must not break.
void main() {
  test('every downloadable speech model has a mirror', () {
    for (final model in SpeechModelCatalog.all) {
      final artifact = mirroredArtifactFor(model.id);
      expect(artifact, isNotNull, reason: '${model.id} has no mirror');
      if (model.isMultiFile) {
        expect(
          artifact!.files.map((f) => f.relPath).toSet(),
          model.files!.map((f) => f.relPath).toSet(),
          reason: '${model.id} mirrors a different set of files',
        );
      } else {
        expect(artifact!.files, hasLength(1));
      }
    }
  });

  test('no retired model is mirrored', () {
    for (final id in ['gemma3-4b', 'qwen3.5-4b', 'qwen3.5-9b']) {
      expect(mirroredArtifactFor(id), isNull, reason: id);
    }
    expect(
      kMirroredArtifacts.values.expand((a) => a.files).map((f) => f.relPath),
      isNot(contains(endsWith('.gguf'))),
    );
  });

  test('every file carries a size and a digest', () {
    // These two are what make the mirrors interchangeable: without them a
    // download could not safely switch hosts, or detect a corrupt one.
    for (final artifact in kMirroredArtifacts.values) {
      for (final file in artifact.files) {
        expect(
          file.sizeBytes,
          greaterThan(0),
          reason: '${artifact.catalogId}/${file.relPath}',
        );
        expect(
          file.sha256,
          hasLength(64),
          reason: '${artifact.catalogId}/${file.relPath}',
        );
        expect(
          RegExp(r'^[0-9a-f]{64}$').hasMatch(file.sha256),
          isTrue,
          reason: '${artifact.catalogId}/${file.relPath}',
        );
      }
    }
  });

  test('both mirrors are offered, with upstream last', () {
    for (final artifact in kMirroredArtifacts.values) {
      for (final file in artifact.files) {
        final hosts = [for (final s in file.sources) s.host];
        expect(hosts, contains(MirrorHost.modelScopeCn));
        expect(hosts, contains(MirrorHost.modelScopeAi));
        expect(
          hosts,
          hasLength(2),
          reason: 'only Buddy mirrors: an unverified host is not a source',
        );
        expect(
          hosts.toSet(),
          hasLength(hosts.length),
          reason: 'a host must not appear twice',
        );
      }
    }
  });

  test('every source is an absolute https url', () {
    for (final artifact in kMirroredArtifacts.values) {
      for (final file in artifact.files) {
        for (final source in file.sources) {
          expect(
            source.url,
            startsWith('https://'),
            reason: '${artifact.catalogId}/${file.relPath}',
          );
        }
      }
    }
  });

  test('each site serves the file from its own namespace', () {
    for (final artifact in kMirroredArtifacts.values) {
      for (final file in artifact.files) {
        for (final source in file.sources) {
          switch (source.host) {
            case MirrorHost.modelScopeCn:
              expect(source.url, contains('modelscope.cn'));
              expect(source.url, contains('bcsoft/buddy-models'));
            case MirrorHost.modelScopeAi:
              expect(source.url, contains('modelscope.ai'));
              expect(source.url, contains('bcsoft/buddy-models'));
          }
        }
      }
    }
  });

  test('mirrored paths are versioned, so a re-export cannot overwrite', () {
    for (final artifact in kMirroredArtifacts.values) {
      expect(RegExp(r'^v\d+$').hasMatch(artifact.version), isTrue);
      for (final file in artifact.files) {
        for (final source in file.sources) {
          expect(source.url, contains('/${artifact.version}/'));
          expect(source.url, endsWith(file.relPath));
        }
      }
    }
  });
}
