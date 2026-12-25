import 'dart:io';

import 'package:buddy/services/models/mirror/mirror_resolver.dart';
import 'package:buddy/services/models/mirror/mirror_selector.dart';
import 'package:buddy/services/models/mirror/mirror_source.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

/// A mirrored artifact that is a single file (SenseVoice's archive).
const _single = 'sherpa-sensevoice-int8';

MirrorProbe _ok(MirrorSource source, double speed) => MirrorProbe(
  source: source,
  reachable: true,
  supportsRange: true,
  bytesPerSecond: speed,
);

void main() {
  group('resolving a mirrored model', () {
    test('offers both mirrors and nothing else', () async {
      const resolver = MirrorResolver();

      final resolved = await resolver.resolveSingle(catalogId: _single);

      expect(resolved.urls, hasLength(2));
      expect(resolved.urls[0], contains('modelscope.cn'));
      expect(resolved.urls[1], contains('modelscope.ai'));
    });

    test('carries the size and digest the mirror was verified with', () async {
      const resolver = MirrorResolver();

      final resolved = await resolver.resolveSingle(catalogId: _single);

      expect(resolved.expectedBytes, 163002883);
      expect(resolved.sha256, hasLength(64));
    });

    test('resolves one file of a multi-file model by its path', () async {
      const resolver = MirrorResolver();

      final resolved = await resolver.resolveFile(
        catalogId: 'sherpa-qwen3-asr-1.7b',
        relPath: 'tokenizer/vocab.json',
      );

      expect(resolved.expectedBytes, 2776833);
      expect(resolved.urls.first, endsWith('tokenizer/vocab.json'));
      expect(resolved.sha256, hasLength(64));
    });

    test('the fastest mirror is tried first', () async {
      final resolver = MirrorResolver(
        selector: MirrorSelector(
          probe: (source, total) async =>
              _ok(source, source.host == MirrorHost.modelScopeAi ? 9e6 : 1e6),
        ),
      );

      final resolved = await resolver.resolveSingle(catalogId: _single);

      expect(resolved.primary, contains('modelscope.ai'));
      // The other stays available as a fallback, without duplicates.
      expect(resolved.urls, hasLength(2));
      expect(resolved.urls.toSet(), hasLength(2));
    });
  });

  group('a model that was never mirrored', () {
    // Buddy publishes every downloadable model to its own mirrors, so a
    // missing one is a packaging mistake. Failing loudly is the point: quietly
    // fetching from the original publisher would install bytes no digest here
    // can vouch for.
    test('fails rather than reaching somewhere unverified', () async {
      const resolver = MirrorResolver();

      await expectLater(
        resolver.resolveSingle(catalogId: 'not-mirrored-yet'),
        throwsA(isA<ModelNotMirroredException>()),
      );
    });

    test('an unknown file of a mirrored model fails too', () async {
      const resolver = MirrorResolver();

      await expectLater(
        resolver.resolveFile(
          catalogId: 'sherpa-qwen3-asr-1.7b',
          relPath: 'tokenizer/not-a-real-file.json',
        ),
        throwsA(isA<ModelNotMirroredException>()),
      );
    });

    test('the failure names the model, so the log is actionable', () {
      expect(
        const ModelNotMirroredException('qwen3-99b').toString(),
        contains('qwen3-99b'),
      );
      expect(
        const ModelNotMirroredException(
          'x',
          relPath: 'tokenizer/vocab.json',
        ).toString(),
        contains('tokenizer/vocab.json'),
      );
    });
  });

  group('naming the host in a log', () {
    test('each mirror is named, not just its URL', () {
      expect(
        mirrorHostLabel(
          'https://modelscope.cn/models/vendor/buddy-models/resolve/'
          'abc123/models/llm/qwen3-4b/v1/model.gguf',
        ),
        'modelscope.cn',
      );
      expect(
        mirrorHostLabel(
          'https://www.modelscope.ai/models/vendor.ai/buddy-models/'
          'resolve/def456/models/llm/qwen3-4b/v1/model.gguf',
        ),
        'modelscope.ai',
      );
    });

    test('an unparseable url still yields something printable', () {
      expect(mirrorHostLabel('not a url'), isNotEmpty);
    });
  });

  group('verifying what was downloaded', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('mirror_verify_');
    });

    tearDown(() async {
      if (dir.existsSync()) await dir.delete(recursive: true);
    });

    File write(String name, String content) =>
        File('${dir.path}/$name')..writeAsStringSync(content);

    String shaOf(String content) =>
        sha256.convert(content.codeUnits).toString();

    test('a file matching size and digest is accepted', () async {
      const content = 'buddy model bytes';
      final file = write('ok.bin', content);

      await verifyDownload(
        file: file,
        resolved: ResolvedDownload(
          urls: const ['https://example.test/x'],
          expectedBytes: content.length,
          sha256: shaOf(content),
        ),
      );

      expect(file.existsSync(), isTrue);
    });

    test('a wrong-length file is rejected and deleted', () async {
      final file = write('short.bin', 'short');

      await expectLater(
        verifyDownload(
          file: file,
          resolved: ResolvedDownload(
            urls: const ['https://example.test/x'],
            expectedBytes: 999,
            sha256: shaOf('short'),
          ),
        ),
        // Said as a damaged download (SPEECH-50 line 2 A).
        throwsA(isA<DownloadSizeMismatch>()),
      );
      expect(
        file.existsSync(),
        isFalse,
        reason: 'a bad file left on disk would read as installed',
      );
    });

    test('a right-length file with wrong bytes is rejected', () async {
      // The case a size check cannot catch: a corrupt or substituted mirror
      // serving exactly the right number of bytes.
      const expected = 'buddy model bytes';
      final file = write('swapped.bin', 'WRONG CONTENT BYT');

      await expectLater(
        verifyDownload(
          file: file,
          resolved: ResolvedDownload(
            urls: const ['https://example.test/x'],
            expectedBytes: expected.length,
            sha256: shaOf(expected),
          ),
        ),
        throwsA(isA<ChecksumMismatch>()),
      );
      expect(file.existsSync(), isFalse);
    });

    test('a missing file is an error, not a silent pass', () async {
      await expectLater(
        verifyDownload(
          file: File('${dir.path}/never-written.bin'),
          resolved: ResolvedDownload(
            urls: const ['https://example.test/x'],
            expectedBytes: 10,
            sha256: shaOf('whatever'),
          ),
        ),
        throwsA(isA<StateError>()),
      );
    });
  });
}
