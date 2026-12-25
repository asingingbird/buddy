import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:audioplayers_platform_interface/audioplayers_platform_interface.dart';
import 'package:buddy/core/buddy_temp_dir.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_tts.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// Deterministic audioplayers platform double: `create`/`resume`/`stop` are
/// no-ops (the event stream drives everything a caller can observe), and
/// [setSourceUrl] — which `AudioPlayer.play(DeviceFileSource(...))` funnels
/// through — either emits `prepared` (so playback proceeds) or throws (a
/// deterministic playback failure) per [failSetSource].
///
/// The global scope is also required: [AudioPlayer]'s constructor calls
/// `GlobalAudioScope.ensureInitialized()` before anything else, so the global
/// interface must be stubbed too or construction itself hangs/throws.
class _FakeAudioPlatform extends AudioplayersPlatformInterface {
  bool failSetSource = false;
  bool resumed = false;
  final Map<String, StreamController<AudioEvent>> _events = {};

  /// The most recently `create()`d player id, so a test can drive its event
  /// stream (e.g. [completePlayback]) without hardcoding the uuid `AudioPlayer`
  /// generates internally.
  String? lastPlayerId;

  /// Fires a `complete` event for [playerId] on demand, standing in for the
  /// real player finishing playback.
  void completePlayback(String playerId) {
    _events[playerId]?.add(
      const AudioEvent(eventType: AudioEventType.complete),
    );
  }

  @override
  Future<void> create(String playerId) async {
    lastPlayerId = playerId;
    _events[playerId] = StreamController<AudioEvent>.broadcast();
  }

  @override
  Future<void> dispose(String playerId) async {
    // No synthetic `complete` event here (there used to be one): `_playClip`
    // must own and cancel its `onPlayerComplete` subscription itself in every
    // exit path, so a real player disposing mid-clip must NOT require this
    // fake's help to avoid an unhandled `Stream.first` `StateError`.
    final controller = _events.remove(playerId);
    await controller?.close();
  }

  @override
  Future<void> setSourceUrl(
    String playerId,
    String url, {
    bool? isLocal,
    String? mimeType,
  }) async {
    if (failSetSource) {
      // No synthetic `complete` event here (there used to be one): production
      // code must cancel its own `onPlayerComplete` subscription when `play()`
      // throws, rather than relying on this fake to unstick a dangling
      // `Stream.first` listener.
      throw StateError('fake native player: setSourceUrl failed');
    }
    _events[playerId]?.add(
      const AudioEvent(eventType: AudioEventType.prepared, isPrepared: true),
    );
  }

  @override
  Future<void> setVolume(String playerId, double volume) async {}

  @override
  Stream<AudioEvent> getEventStream(String playerId) =>
      _events[playerId]!.stream;

  @override
  Future<void> pause(String playerId) async {}

  @override
  Future<void> resume(String playerId) async => resumed = true;

  @override
  Future<void> stop(String playerId) async {}

  @override
  Future<void> release(String playerId) async {}

  @override
  Future<void> seek(String playerId, Duration position) async {}

  @override
  Future<void> setAudioContext(
    String playerId,
    AudioContext audioContext,
  ) async {}

  @override
  Future<void> setBalance(String playerId, double balance) async {}

  @override
  Future<void> setPlaybackRate(String playerId, double playbackRate) async {}

  @override
  Future<void> setPlayerMode(String playerId, PlayerMode playerMode) async {}

  @override
  Future<void> setReleaseMode(String playerId, ReleaseMode releaseMode) async {}

  @override
  Future<void> setSourceBytes(
    String playerId,
    Uint8List bytes, {
    String? mimeType,
  }) async {}

  @override
  Future<int?> getDuration(String playerId) async => null;

  @override
  Future<int?> getCurrentPosition(String playerId) async => null;

  @override
  Future<void> emitLog(String playerId, String message) async {}

  @override
  Future<void> emitError(String playerId, String code, String message) async {}
}

class _FakeGlobalAudioPlatform extends GlobalAudioplayersPlatformInterface {
  @override
  Future<void> init() async {}

  @override
  Future<void> setGlobalAudioContext(AudioContext ctx) async {}

  @override
  Future<void> emitGlobalLog(String message) async {}

  @override
  Future<void> emitGlobalError(String code, String message) async {}

  @override
  Stream<GlobalAudioEvent> getGlobalEventStream() => const Stream.empty();
}

/// path_provider stub pointing at a real temp dir the test controls, so a
/// write failure can be induced deterministically (see [_UnwritableAdapter]).
class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationCachePath() async => dir;
}

/// One clip per call, in order; throws if the queue runs out (a test bug, not
/// a runtime one).
class _ScriptedTtsAdapter extends CloudTtsAdapter {
  _ScriptedTtsAdapter(this._clips);
  final List<CloudAudioClip> _clips;
  int calls = 0;

  @override
  String get id => 'fake';

  @override
  Future<CloudAudioClip> synthesize(
    String text,
    CloudSpeechConfig cfg, {
    CancelSignal? cancel,
    String? instruct,
  }) async => _clips[calls++];
}

class _HeldAdapter extends CloudTtsAdapter {
  final entered = Completer<CancelSignal>();
  final release = Completer<CloudAudioClip>();
  @override
  String get id => 'held';
  @override
  Future<CloudAudioClip> synthesize(
    String text,
    CloudSpeechConfig cfg, {
    CancelSignal? cancel,
    String? instruct,
  }) {
    entered.complete(cancel!);
    return release.future;
  }
}

/// Records each sentence sent for synthesis and fails it, so a run ends
/// without playback. Refused, as a rejected key is: a sentence that may pass
/// would be asked for once more (SPEECH-56 A).
class _RecordingAdapter extends CloudTtsAdapter {
  final texts = <String>[];
  @override
  String get id => 'recording';
  @override
  Future<CloudAudioClip> synthesize(
    String text,
    CloudSpeechConfig cfg, {
    CancelSignal? cancel,
    String? instruct,
  }) async {
    texts.add(text);
    final request = RequestOptions(path: 'https://example.test/v1/audio');
    throw DioException(
      requestOptions: request,
      type: DioExceptionType.badResponse,
      response: Response<void>(requestOptions: request, statusCode: 401),
    );
  }
}

/// Answers every request with [status], as a provider refusing the key,
/// rate-limiting or failing does.
class _RefusingAdapter extends CloudTtsAdapter {
  _RefusingAdapter(this.status);
  final int status;
  int calls = 0;
  @override
  String get id => 'refusing';
  @override
  Future<CloudAudioClip> synthesize(
    String text,
    CloudSpeechConfig cfg, {
    CancelSignal? cancel,
    String? instruct,
  }) async {
    calls++;
    final request = RequestOptions(path: 'https://example.test/v1/audio');
    throw DioException(
      requestOptions: request,
      type: DioExceptionType.badResponse,
      response: Response<void>(requestOptions: request, statusCode: status),
    );
  }
}

CloudSpeechConfig _cfg() => const CloudSpeechConfig(
  baseUrl: 'https://example.test',
  apiKey: 'k',
  apiName: 'model',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeAudioPlatform audio;
  late String tempDir;

  setUp(() {
    audio = _FakeAudioPlatform();
    AudioplayersPlatformInterface.instance = audio;
    GlobalAudioplayersPlatformInterface.instance = _FakeGlobalAudioPlatform();
    tempDir = Directory.systemTemp.createTempSync('cloud_tts_test').path;
    PathProviderPlatform.instance = _FakePathProvider(tempDir);
    // The scavenge sweep is gated to run once per PROCESS (see
    // `_scavengeStaleClips`), so without this reset only the first test in
    // the whole suite would ever actually exercise it.
    CloudTts.resetScavengeForTesting();
  });

  tearDown(() async {
    await deleteBuddyTempDir();
    // Each test creates a REAL directory via `createTempSync`; without this
    // every run of the suite left one more `/tmp/cloud_tts_test*` behind
    // forever (system temp is never swept by the test runner itself).
    final dir = Directory(tempDir);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test(
    'a clip that fails to write to disk emits TtsError, not TtsCompleted',
    () async {
      // Point the temp dir at a path component that is actually a FILE, so
      // `Directory(dir).create(recursive: true)` — the first thing `_playClip`
      // does — throws deterministically, standing in for a disk-full/
      // permission failure.
      final blockedParent = '$tempDir/blocked';
      File(blockedParent).writeAsStringSync('not a directory');
      PathProviderPlatform.instance = _FakePathProvider('$blockedParent/sub');

      final adapter = _ScriptedTtsAdapter([
        CloudAudioClip(Uint8List.fromList([1, 2, 3]), 'audio/wav'),
      ]);
      final tts = CloudTts(
        adapter: adapter,
        config: _cfg(),
        backendId: 'cloud:fake/model',
      );
      addTearDown(tts.dispose);

      final events = await tts.speak('hello world').toList();

      expect(events, contains(isA<TtsError>()));
      expect(events.whereType<TtsError>().single.cause, isNotNull);
      expect(events.whereType<TtsError>().single.cause, isNot(isA<String>()));
      expect(events, isNot(contains(isA<TtsCompleted>())));
    },
  );

  test('a clip that fails to play emits TtsError, not TtsCompleted', () async {
    // audioplayers' `Future.wait` inside `_completePrepared` waits for BOTH
    // the setSource call AND the "prepared" event before surfacing either's
    // error — since our fake never emits "prepared" when setSourceUrl fails,
    // that second future would otherwise only give up after the real 30s
    // `AudioPlayer.preparationTimeout`. Shrink it so the failure surfaces
    // promptly; restored so it can't leak into other tests/files.
    final originalTimeout = AudioPlayer.preparationTimeout;
    AudioPlayer.preparationTimeout = const Duration(milliseconds: 50);
    addTearDown(() => AudioPlayer.preparationTimeout = originalTimeout);

    final adapter = _ScriptedTtsAdapter([
      CloudAudioClip(Uint8List.fromList([1, 2, 3]), 'audio/wav'),
    ]);
    final tts = CloudTts(
      adapter: adapter,
      config: _cfg(),
      backendId: 'cloud:fake/model',
    );
    addTearDown(tts.dispose);

    // setSourceUrl (which AudioPlayer.play funnels DeviceFileSource through)
    // throws for every call in this test, standing in for a broken/absent
    // native player.
    audio.failSetSource = true;

    final events = await tts.speak('hello world').toList();

    expect(events, contains(isA<TtsError>()));
    expect(events.whereType<TtsError>().single.cause, isNotNull);
    expect(events.whereType<TtsError>().single.cause, isNot(isA<String>()));
    expect(events, isNot(contains(isA<TtsCompleted>())));
  });

  test(
    'stop() during playback still emits TtsCancelled, not TtsError',
    () async {
      final adapter = _ScriptedTtsAdapter([
        CloudAudioClip(Uint8List.fromList([1, 2, 3]), 'audio/wav'),
      ]);
      final tts = CloudTts(
        adapter: adapter,
        config: _cfg(),
        backendId: 'cloud:fake/model',
      );
      addTearDown(tts.dispose);

      final events = <TtsEvent>[];
      final done = Completer<void>();
      tts.speak('hello world').listen(events.add, onDone: done.complete);

      // Stop only after the fake confirms playback started, not after an
      // arbitrary delay that can land in filesystem preparation.
      while (!audio.resumed) {
        await Future<void>.delayed(Duration.zero);
      }
      await tts.stop();
      await done.future;

      expect(events, contains(isA<TtsCancelled>()));
      expect(events, isNot(contains(isA<TtsError>())));
      expect(events, isNot(contains(isA<TtsCompleted>())));
    },
  );

  test(
    'late old cloud completion cannot cancel the replacement synthesis',
    () async {
      final adapter = _HeldAdapter();
      final tts = CloudTts(adapter: adapter, config: _cfg(), backendId: 'test');
      final input = StreamController<String>();
      final old = tts.speakStream(input.stream).listen((_) {});
      await pumpEventQueue();
      old.pause();
      final next = tts.speak('Replacement sentence.').listen((_) {});
      final token = await adapter.entered.future;
      old.resume();
      await pumpEventQueue();
      expect(token.isCancelled, isFalse);
      await next.cancel();
      adapter.release.complete(
        CloudAudioClip(Uint8List.fromList([1]), 'audio/wav'),
      );
      await pumpEventQueue();
      await old.cancel();
      await input.close();
      tts.dispose();
    },
  );

  // SPEECH-57 line 5: with the failure count dropped, or a reason swapped, a
  // voice whose every request fails finished "successfully" in silence and
  // no test noticed.
  for (final (status, reason) in [
    (401, 'the API key was rejected'),
    (429, 'the provider rate-limited the request'),
    (503, 'the provider returned a server error (503)'),
  ]) {
    test('every sentence answered $status ends the read with a TtsError '
        'naming "$reason", not TtsCompleted', () async {
      final adapter = _RefusingAdapter(status);
      final tts = CloudTts(adapter: adapter, config: _cfg(), backendId: 'test');
      addTearDown(tts.dispose);

      final events = await tts
          .speak('The first sentence.\n\nThe second sentence.')
          .toList();

      expect(adapter.calls, greaterThan(0));
      expect(events.whereType<TtsCompleted>(), isEmpty, reason: '$events');
      final error = events.whereType<TtsError>().single;
      expect(
        error.message,
        'Cloud voice failed: $reason. '
        'Pick a different read-aloud voice in Settings.',
      );
      expect(error.cause, isA<DioException>());
    });
  }

  test('sends sentences in every script to the cloud voice', () async {
    for (final text in [
      'Доброе утро! Сегодня очень хорошая погода, и мы идём в парк.',
      'यह एक सुंदर दिन है और मैं बहुत खुश हूँ।',
      'صباح الخير، الطقس جميل اليوم.',
      'Καλημέρα, ο καιρός είναι υπέροχος σήμερα.',
      'สวัสดีตอนเช้า วันนี้อากาศดีมาก',
    ]) {
      final adapter = _RecordingAdapter();
      final tts = CloudTts(adapter: adapter, config: _cfg(), backendId: 'test');
      addTearDown(tts.dispose);

      await tts.speak(text).toList();

      expect(adapter.texts, [text]);
    }
    final adapter = _RecordingAdapter();
    final tts = CloudTts(adapter: adapter, config: _cfg(), backendId: 'test');
    addTearDown(tts.dispose);
    final events = await tts.speak('🎉🚀\n\n- …\n- ؟ ، ।').toList();
    expect(adapter.texts, isEmpty);
    expect(events.last, isA<TtsCompleted>());
  });

  test(
    'restart scavenges old private-root clips but preserves fresh, live and linked paths',
    () async {
      // Seed the previous launch BEFORE the current process creates its root.
      final previous = Directory(p.join(tempDir, 'buddy-temp-OLD111'))
        ..createSync();
      final stale = Directory(p.join(previous.path, 'buddy_cloud_tts_111111'))
        ..createSync();
      File(p.join(stale.path, 'clip.wav')).writeAsStringSync('stale');
      File(
        p.join(stale.path, 'clip.wav'),
      ).setLastModifiedSync(DateTime.now().subtract(const Duration(hours: 2)));
      final foreign = Directory(p.join(tempDir, 'unrelated-root'))
        ..createSync();
      final foreignClip = Directory(
        p.join(foreign.path, 'buddy_cloud_tts_foreign'),
      )..createSync();
      final foreignFile = File(p.join(foreignClip.path, 'clip.wav'))
        ..writeAsStringSync('foreign');
      foreignFile.setLastModifiedSync(
        DateTime.now().subtract(const Duration(hours: 2)),
      );
      final linkedRoot = Link(p.join(tempDir, 'buddy-temp-LINK11'));
      final linkedClip = Link(p.join(previous.path, 'buddy_cloud_tts_link'));
      await linkedRoot.create(foreign.path);
      await linkedClip.create(foreignClip.path);
      final mixed = Directory(p.join(previous.path, 'buddy_cloud_tts_mixed'))
        ..createSync();
      File(p.join(mixed.path, 'old.wav'))
        ..writeAsStringSync('old')
        ..setLastModifiedSync(
          DateTime.now().subtract(const Duration(hours: 2)),
        );
      File(p.join(mixed.path, 'fresh.wav')).writeAsStringSync('new');
      Directory? liveClip;
      Process? lockOwner;
      if (Platform.isLinux) {
        final live = Directory(p.join(tempDir, 'buddy-temp-LIVE11'))
          ..createSync();
        liveClip = Directory(p.join(live.path, 'buddy_cloud_tts_live'))
          ..createSync();
        File(p.join(liveClip.path, 'clip.wav'))
          ..writeAsStringSync('still playing')
          ..setLastModifiedSync(
            DateTime.now().subtract(const Duration(hours: 2)),
          );
        lockOwner = await Process.start('dart', [
          'test/support/buddy_temp_lock.dart',
          p.join(live.path, '.buddy-lock'),
        ]);
        await lockOwner.stdout.first;
        addTearDown(() async {
          final owner = lockOwner!;
          owner.stdin.writeln('release');
          await owner.stdin.close();
          await owner.exitCode;
        });
      }
      final buddyTemp = await buddyTempDir();

      // A fresh same-prefix file must survive: it could be another instance's
      // in-flight write, not abandoned litter.
      final fresh = Directory(p.join(buddyTemp.path, 'buddy_cloud_tts_222222'))
        ..createSync();
      File(p.join(fresh.path, 'clip.wav')).writeAsStringSync('fresh');

      // A file the sweep has no business touching — bounded to OUR OWN
      // prefix only, never a blanket "everything old in temp" sweep.
      final unrelated = File(p.join(buddyTemp.path, 'sherpa_tts_333333.wav'))
        ..writeAsStringSync('unrelated');
      unrelated.setLastModifiedSync(
        DateTime.now().subtract(const Duration(hours: 2)),
      );

      final adapter = _ScriptedTtsAdapter([
        CloudAudioClip(Uint8List.fromList([1, 2, 3]), 'audio/wav'),
      ]);
      final tts = CloudTts(
        adapter: adapter,
        config: _cfg(),
        backendId: 'cloud:fake/model',
      );
      addTearDown(tts.dispose);

      final done = Completer<void>();
      final sub = tts.speak('hello world').listen(null, onDone: done.complete);
      // Complete the synthesized clip's playback so the run finishes cleanly.
      while (!audio.resumed) {
        await Future<void>.delayed(Duration.zero);
      }
      audio.completePlayback(audio.lastPlayerId!);
      await done.future;
      await sub.cancel();

      expect(
        stale.existsSync(),
        isFalse,
        reason:
            'crash-abandoned same-prefix clip past the stale age must be '
            'swept',
      );
      expect(
        fresh.existsSync(),
        isTrue,
        reason:
            'a fresh same-prefix file could be a concurrent in-flight '
            'write and must survive',
      );
      expect(
        unrelated.existsSync(),
        isTrue,
        reason: 'the sweep must never touch a file outside its own file prefix',
      );
      expect(await foreignFile.readAsString(), 'foreign');
      expect(await linkedRoot.target(), foreign.path);
      expect(await linkedClip.target(), foreignClip.path);
      expect(mixed.existsSync(), isTrue);
      if (liveClip != null) expect(liveClip.existsSync(), isTrue);
    },
  );
}
