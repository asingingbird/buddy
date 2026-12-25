import 'dart:io';

import 'package:buddy/services/dictionary/word_audio_cache.dart';
import 'package:flutter_test/flutter_test.dart';

/// The bound on the run's pronunciation recordings ("Recording cache" B):
/// past [WordAudioCache.maxBytes] the clips played least recently are
/// deleted first, never the one just fetched.
/// Lets the deletes of evicted files land (real file IO).
Future<void> _deletes() =>
    Future<void>.delayed(const Duration(milliseconds: 50));

void main() {
  late Directory folder;
  late List<String> fetched;
  late WordAudioCache cache;

  setUp(() async {
    folder = await Directory.systemTemp.createTemp('word-audio-bound');
    fetched = [];
    // Each recording is 10 bytes; the cache holds 25.
    cache = WordAudioCache(
      maxBytes: 25,
      folder: () async => folder,
      fetch: (url) async {
        fetched.add(url);
        return List<int>.filled(10, url.codeUnitAt(0));
      },
    );
  });

  tearDown(() => folder.delete(recursive: true));

  List<String> filesLeft() => [
    for (final f in folder.listSync().whereType<File>()) f.path,
  ];

  test('the default bound is 8 MB', () {
    expect(WordAudioCache.defaultMaxBytes, 8 * 1024 * 1024);
    expect(WordAudioCache(fetch: (_) async => const []).maxBytes, 8 << 20);
  });

  test(
    'past the bound the clip played least recently goes, file and all',
    () async {
      final a = await cache.file('a');
      final b = await cache.file('b');
      // a is played again, so b is now the least recently played.
      expect((await cache.file('a')).path, a.path);
      final c = await cache.file('c');

      await _deletes();
      expect(filesLeft()..sort(), [a.path, c.path]..sort());
      expect(b.existsSync(), isFalse);
      expect(fetched, ['a', 'b', 'c']);

      // a and c are still kept; b is fetched again, and a (now the least
      // recently played) makes room for it.
      await cache.file('c');
      await cache.file('b');
      await _deletes();
      expect(fetched, ['a', 'b', 'c', 'b']);
      expect(a.existsSync(), isFalse);
      expect(filesLeft(), hasLength(2));
    },
  );

  test('a recording larger than the whole bound still plays, and goes when '
      'the next one comes', () async {
    final big = WordAudioCache(
      maxBytes: 5,
      folder: () async => folder,
      fetch: (url) async => List<int>.filled(10, 1),
    );
    final first = await big.file('first');
    expect(first.existsSync(), isTrue);
    final second = await big.file('second');
    await _deletes();
    expect(first.existsSync(), isFalse);
    expect(second.existsSync(), isTrue);
  });
}
