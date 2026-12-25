import 'dart:async';
import 'dart:io';

import 'package:buddy/app/quit_cleanup.dart';
import 'package:buddy/core/buddy_temp_dir.dart';
import 'package:buddy/services/dictionary/word_audio_cache.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// The owner's "Recording cache" B: each word's clip is kept until Buddy
/// quits. Quitting starts their deletion and never waits for it; the next
/// launch's temp-folder sweep stays the fallback.
class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationCachePath() async => dir;
}

void main() {
  // What Buddy runs, before any test swaps in a fake.
  final shipped = QuitCleanup.task;
  late Directory cache;

  setUp(() async {
    await deleteBuddyTempDir();
    cache = await Directory.systemTemp.createTemp('quit-cleanup');
    PathProviderPlatform.instance = _Paths(cache.path);
  });

  tearDown(() async {
    QuitCleanup.task = shipped;
    await deleteBuddyTempDir();
    await cache.delete(recursive: true);
  });

  group('deleting the recordings at quit', () {
    test('deletes the run\'s recordings and nothing else in the temp '
        'folder', () async {
      var fetched = 0;
      final recordings = WordAudioCache(
        fetch: (_) async {
          fetched++;
          return [1, 2, 3];
        },
      );
      final us = await recordings.file('harbour&type=2');
      final uk = await recordings.file('harbour&type=1');
      final root = await buddyTempDir();
      final speech = File('${root.path}/sherpa_tts_1.wav')
        ..writeAsBytesSync([1]);
      final cloud = Directory('${root.path}/buddy_cloud_tts_1')..createSync();
      final cloudClip = File('${cloud.path}/clip.wav')..writeAsBytesSync([1]);

      await WordAudioCache.deleteAtQuit();

      expect(us.existsSync(), isFalse);
      expect(uk.existsSync(), isFalse);
      expect(speech.existsSync(), isTrue);
      expect(cloudClip.existsSync(), isTrue);

      // Should the app go on (an Android engine back again), a word is
      // fetched afresh rather than played from a file that is gone.
      final again = await recordings.file('harbour&type=2');
      expect(fetched, 3);
      expect(again.existsSync(), isTrue);
    });

    test('makes no temp folder when the run made none', () async {
      await WordAudioCache.deleteAtQuit();
      expect(cache.listSync(), isEmpty);
    });
  });

  group('QuitCleanup.start', () {
    test('starts the clean-up and returns at once, without waiting for '
        'it', () async {
      final running = Completer<void>();
      var starts = 0;
      QuitCleanup.task = () {
        starts++;
        return running.future;
      };
      QuitCleanup.start();
      expect(starts, 1);
      expect(running.isCompleted, isFalse);
      running.complete();
    });

    test('a clean-up that fails is only logged', () async {
      QuitCleanup.task = () => Future<void>.error(StateError('disk gone'));
      QuitCleanup.start();
      QuitCleanup.task = () => throw StateError('no folder');
      QuitCleanup.start();
      // An escaped error would fail this test.
      await pumpEventQueue();
    });

    test('runs the recordings\' deletion by default', () async {
      final recordings = WordAudioCache(fetch: (_) async => [1]);
      final clip = await recordings.file('harbour&type=2');
      QuitCleanup.start();
      for (var i = 0; i < 100 && clip.existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(clip.existsSync(), isFalse);
    });
  });
}
