import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers_platform_interface/audioplayers_platform_interface.dart';
import 'package:buddy/core/buddy_temp_dir.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_tts.dart';
import 'package:buddy/services/speech/sherpa_onnx_tts.dart';
import 'package:buddy/services/speech/sherpa_tts_isolate.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// Read-aloud (Chat's Read, Call's tutor, Translate's Read) with a clip that
/// breaks off while it plays: the player reports it on its event stream and
/// no completion follows. The read must end as a finished one does, with a
/// [TtsError] carrying the player's error (which every reader turns into its
/// read-aloud failure notice, and after which Call goes on to the learner's
/// turn), not wait for the clip until Stop. A clip that cannot start is
/// still skipped and the read goes on.
class _Audio extends AudioplayersPlatformInterface {
  final events = StreamController<AudioEvent>.broadcast();
  int plays = 0;
  int stops = 0;

  /// The next clip cannot be opened: the player reports it on its event
  /// stream and it is never prepared, so `play()` throws.
  bool failNextSource = false;

  void breakPlayback() => events.addError(
    PlatformException(code: 'LinuxAudioError', message: 'output went away'),
  );

  void finishPlayback() =>
      events.add(const AudioEvent(eventType: AudioEventType.complete));

  @override
  Stream<AudioEvent> getEventStream(String playerId) => events.stream;

  @override
  Future<void> setSourceUrl(
    String playerId,
    String url, {
    bool? isLocal,
    String? mimeType,
  }) async {
    if (failNextSource) {
      failNextSource = false;
      events.addError(
        PlatformException(code: 'LinuxAudioError', message: 'no decoder'),
      );
      return;
    }
    events.add(
      const AudioEvent(eventType: AudioEventType.prepared, isPrepared: true),
    );
  }

  @override
  Future<void> resume(String playerId) async => plays++;
  @override
  Future<void> stop(String playerId) async => stops++;
  @override
  Future<int?> getDuration(String playerId) async => null;
  @override
  Future<int?> getCurrentPosition(String playerId) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _GlobalAudio extends GlobalAudioplayersPlatformInterface {
  @override
  Stream<GlobalAudioEvent> getGlobalEventStream() => const Stream.empty();
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationCachePath() async => path;
}

/// A local voice whose every sentence synthesizes.
class _Synth extends SherpaTtsSynthesizer {
  final texts = <String>[];
  @override
  Future<SynthResult> synthesize(
    String text, {
    required SynthModelConfig config,
    required int speakerId,
    required double speed,
  }) async {
    texts.add(text);
    return SynthResult(id: 1, samples: Float32List(160), sampleRate: 16000);
  }
}

/// A cloud voice whose every sentence comes back as a clip.
class _Cloud extends CloudTtsAdapter {
  final texts = <String>[];
  @override
  String get id => 'fake';
  @override
  Future<CloudAudioClip> synthesize(
    String text,
    CloudSpeechConfig cfg, {
    CancelSignal? cancel,
    String? instruct,
  }) async {
    texts.add(text);
    return CloudAudioClip(Uint8List.fromList([1, 2, 3]), 'audio/wav');
  }
}

/// Two segments, so a read that went on would play a second clip.
const _twoParagraphs = 'Good morning to you.\n\nSee you again later.';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late _Audio audio;

  setUp(() async {
    audio = _Audio();
    AudioplayersPlatformInterface.instance = audio;
    GlobalAudioplayersPlatformInterface.instance = _GlobalAudio();
    directory = await Directory.systemTemp.createTemp('tts_broke_off_');
    PathProviderPlatform.instance = _Paths(directory.path);
    for (final (name, size) in [
      ('model.onnx', 110000),
      ('tokens.txt', 6),
      ('voices.bin', 6),
    ]) {
      await File('${directory.path}/$name').writeAsBytes(Uint8List(size));
    }
    CloudTts.resetScavengeForTesting();
  });

  tearDown(() async {
    await pumpEventQueue();
    await audio.events.close();
    await deleteBuddyTempDir();
    await directory.delete(recursive: true);
  });

  /// Waits, in real time, for [reached].
  Future<void> until(bool Function() reached) async {
    for (var i = 0; i < 400 && !reached(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  /// One read: breaks its first clip once it plays, and returns every event
  /// and whether the read ended (bounded: a read that waits forever fails
  /// rather than hangs the test).
  Future<({List<TtsEvent> events, bool ended, int stopsBefore})> breakFirstClip(
    Stream<TtsEvent> read,
  ) async {
    final events = <TtsEvent>[];
    var ended = false;
    final subscription = read.listen(events.add, onDone: () => ended = true);
    await until(() => audio.plays > 0);
    expect(audio.plays, 1, reason: 'the first clip started');
    final stopsBefore = audio.stops;
    audio.breakPlayback();
    await until(() => ended);
    if (!ended) await subscription.cancel();
    return (events: events, ended: ended, stopsBefore: stopsBefore);
  }

  void expectEndedWithPlayerError(
    ({List<TtsEvent> events, bool ended, int stopsBefore}) run,
  ) {
    expect(run.ended, isTrue, reason: 'the read ends; it does not wait');
    final error = run.events.whereType<TtsError>().single;
    expect(error.cause, isA<PlatformException>());
    expect((error.cause! as PlatformException).message, 'output went away');
    expect(run.events.whereType<TtsCompleted>(), isEmpty);
    expect(run.events.whereType<TtsCancelled>(), isEmpty);
  }

  group('a local voice', () {
    late _Synth synth;
    late SherpaOnnxTts tts;
    setUp(() {
      synth = _Synth();
      tts = SherpaOnnxTts(modelDir: directory.path, synthesizer: synth);
    });
    tearDown(() => tts.dispose());

    test('ends the read when a clip breaks off while it plays', () async {
      final run = await breakFirstClip(tts.speak(_twoParagraphs));
      expectEndedWithPlayerError(run);
      expect(audio.plays, 1, reason: 'the rest of the read is not played');
      expect(
        audio.stops,
        greaterThan(run.stopsBefore),
        reason: 'the broken clip is stopped, so nothing is left playing',
      );
    });

    test('ends a streamed read too, and lets go of its text', () async {
      // The reply is still streaming in when the read ends.
      final input = StreamController<String>();
      input.add('A first sentence. ');
      final run = await breakFirstClip(tts.speakStream(input.stream));
      expectEndedWithPlayerError(run);
      expect(input.hasListener, isFalse, reason: 'the text is let go');
      await input.close();
    });

    test('still skips a clip that cannot start, and reads on', () async {
      audio.failNextSource = true;
      final events = <TtsEvent>[];
      var ended = false;
      tts.speak(_twoParagraphs).listen(events.add, onDone: () => ended = true);
      await until(() => audio.plays > 0);
      audio.finishPlayback();
      await until(() => ended);
      expect(ended, isTrue);
      expect(synth.texts, hasLength(2));
      expect(audio.plays, 1, reason: 'the second sentence played');
      expect(events.whereType<TtsCompleted>(), hasLength(1));
      expect(events.whereType<TtsError>(), isEmpty);
    });
  });

  group('a cloud voice', () {
    late _Cloud cloud;
    late CloudTts tts;
    setUp(() {
      cloud = _Cloud();
      tts = CloudTts(
        adapter: cloud,
        config: const CloudSpeechConfig(
          baseUrl: 'https://example.test',
          apiKey: 'k',
          apiName: 'model',
        ),
        backendId: 'cloud:fake/model',
      );
    });
    tearDown(() => tts.dispose());

    test('ends the read when a clip breaks off while it plays', () async {
      final run = await breakFirstClip(tts.speak(_twoParagraphs));
      expectEndedWithPlayerError(run);
      expect(audio.plays, 1, reason: 'the rest of the read is not played');
      expect(
        audio.stops,
        greaterThan(run.stopsBefore),
        reason: 'the broken clip is stopped, so nothing is left playing',
      );
    });

    test('ends a streamed read too, and lets go of its text', () async {
      final input = StreamController<String>();
      input.add('A first sentence. ');
      final run = await breakFirstClip(tts.speakStream(input.stream));
      expectEndedWithPlayerError(run);
      expect(input.hasListener, isFalse, reason: 'the text is let go');
      await input.close();
    });

    test('still skips a clip that cannot start, and reads on', () async {
      audio.failNextSource = true;
      final events = <TtsEvent>[];
      var ended = false;
      tts.speak(_twoParagraphs).listen(events.add, onDone: () => ended = true);
      await until(() => audio.plays > 0);
      audio.finishPlayback();
      await until(() => ended);
      expect(ended, isTrue);
      expect(audio.plays, 1, reason: 'the second sentence played');
      expect(events.whereType<TtsCompleted>(), hasLength(1));
      expect(events.whereType<TtsError>(), isEmpty);
    });
  });
}
