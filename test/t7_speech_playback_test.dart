import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:audioplayers_platform_interface/audioplayers_platform_interface.dart';
import 'package:buddy/core/buddy_temp_dir.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/services/speech/cloud/cloud_clip_player_io.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/sherpa_onnx_tts.dart';
import 'package:buddy/services/speech/sherpa_tts_isolate.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _AudioPlatform extends AudioplayersPlatformInterface {
  final events = StreamController<AudioEvent>.broadcast();
  int stops = 0;
  int plays = 0;
  String? clipPath;
  @override
  Stream<AudioEvent> getEventStream(String playerId) => events.stream;
  @override
  Future<void> setSourceUrl(
    String playerId,
    String url, {
    bool? isLocal,
    String? mimeType,
  }) async {
    clipPath = url;
    events.add(
      const AudioEvent(eventType: AudioEventType.prepared, isPrepared: true),
    );
  }

  @override
  Future<void> resume(String playerId) async {
    plays++;
  }

  @override
  Future<void> stop(String playerId) async {
    stops++;
  }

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

class _Synth extends SherpaTtsSynthesizer {
  bool fail = false;

  /// Every segment handed to synthesis, in order.
  final texts = <String>[];
  @override
  Future<SynthResult> synthesize(
    String text, {
    required SynthModelConfig config,
    required int speakerId,
    required double speed,
  }) async {
    texts.add(text);
    return fail
        ? const SynthResult(id: 1, error: 'failed')
        : SynthResult(id: 1, samples: Float32List(160), sampleRate: 16000);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late _AudioPlatform audio;
  late _Synth synth;
  late SherpaOnnxTts tts;
  setUp(() async {
    await deleteBuddyTempDir();
    audio = _AudioPlatform();
    AudioplayersPlatformInterface.instance = audio;
    GlobalAudioplayersPlatformInterface.instance = _GlobalAudio();
    directory = await Directory.systemTemp.createTemp('t7_playback_');
    PathProviderPlatform.instance = _Paths(directory.path);
    await File('${directory.path}/model.onnx').writeAsBytes(Uint8List(110000));
    await File('${directory.path}/tokens.txt').writeAsString('tokens');
    await File('${directory.path}/voices.bin').writeAsString('voices');
    synth = _Synth();
    tts = SherpaOnnxTts(modelDir: directory.path, synthesizer: synth);
  });
  tearDown(() async {
    tts.dispose();
    await pumpEventQueue();
    await audio.events.close();
    await deleteBuddyTempDir();
    await directory.delete(recursive: true);
  });

  test('failed synthesis reports error, never successful completion', () async {
    synth.fail = true;
    final events = await tts.speak('A sentence. Another sentence.').toList();
    expect(events.whereType<TtsError>(), hasLength(1));
    expect(events.whereType<TtsCompleted>(), isEmpty);
  });

  test('Kokoro skips and reports scripts it cannot read', () async {
    synth.fail = true;
    final events = await tts
        .speak('Good morning.\n\n- Доброе утро\n- नमस्ते\n\nSee you.')
        .toList();
    // Only the English reaches synthesis; the first other script is reported.
    expect(synth.texts, ['Good morning.', 'See you.']);
    expect(
      events.whereType<TtsUnsupportedScript>().single.script,
      SpeechScript.other,
    );
  });

  // The English phonemizer has no phonemes for these, so a line in one of
  // them used to pass the gate and play nothing, with no warning.
  for (final (name, line) in [
    ('Bengali', 'সুপ্রভাত, আজ আবহাওয়া খুব ভালো'),
    ('Tamil', 'காலை வணக்கம், இன்று வானிலை நன்றாக உள்ளது'),
    ('Gujarati', 'સુપ્રભાત, આજે હવામાન ખૂબ સરસ છે'),
    ('Georgian', 'დილა მშვიდობისა'),
    ('Armenian', 'Բարի լույս'),
    ('Ethiopic', 'እንደምን አደርክ'),
    ('halfwidth katakana', 'ｺﾝﾆﾁﾊ'),
  ]) {
    test(
      'Kokoro reports a line in $name instead of skipping it silently',
      () async {
        synth.fail = true;
        final events = await tts
            .speak('Good morning.\n\n- $line\n\nSee you.')
            .toList();
        expect(synth.texts, ['Good morning.', 'See you.']);
        expect(
          events.whereType<TtsUnsupportedScript>().single.script,
          SpeechScript.other,
        );
      },
    );
  }

  test('Kokoro reads Vietnamese letters with tone marks as Latin', () async {
    synth.fail = true;
    await tts.speak('Nguyễn and Đặng are common names.').toList();
    expect(synth.texts, ['Nguyễn and Đặng are common names.']);
  });

  test('subscription cancellation stops its audible clip', () async {
    final subscription = tts.speak('A sentence.').listen((_) {});
    while (audio.plays == 0) {
      await pumpEventQueue();
    }
    final stops = audio.stops;
    await subscription.cancel();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(audio.stops, greaterThan(stops));
  });

  test('on-device clips are protected by a private directory', () async {
    final subscription = tts.speak('A sentence.').listen((_) {});
    while (audio.plays == 0) {
      await pumpEventQueue();
    }
    final parent = File(audio.clipPath!).parent;
    expect(parent.path, (await buddyTempDir()).path);
    expect(parent.parent.path, directory.path);
    expect(parent.path, isNot('${directory.path}/buddy'));
    if (Platform.isLinux || Platform.isMacOS) {
      expect((await parent.stat()).mode & 0x1ff, 0x1c0);
    }
    await subscription.cancel();
  });

  test('on-device completed clips stop their per-clip polling', () async {
    // While a clip plays, its wait polls every 50 ms; once the clip has
    // ended the polling stops, though the stream stays open for more text.
    var polls = 0;
    final events = <TtsEvent>[];
    final input = StreamController<String>();
    final subscription = runZoned(
      () => tts.speakStream(input.stream).listen(events.add),
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, f) {
          if (duration == const Duration(milliseconds: 50)) polls++;
          return parent.createTimer(zone, duration, f);
        },
      ),
    );
    input.add('A sentence.');
    while (audio.plays == 0) {
      await pumpEventQueue();
    }
    audio.events.add(const AudioEvent(eventType: AudioEventType.complete));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final ended = polls;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(polls, ended, reason: 'still polling a clip that has ended');
    expect(events.whereType<TtsCompleted>(), isEmpty);
    await subscription.cancel();
    await input.close();
  });

  test('cancelling an old subscription does not stop its successor', () async {
    final old = tts.speak('Old sentence.').listen((_) {});
    while (audio.plays == 0) {
      await pumpEventQueue();
    }
    final next = tts.speak('New sentence.').listen((_) {});
    while (audio.plays < 2) {
      await pumpEventQueue();
    }
    final stops = audio.stops;
    await old.cancel();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(audio.stops, stops);
    await next.cancel();
  });

  test('cloud completed clips stop consulting the cancellation poll', () async {
    final player = AudioPlayer();
    addTearDown(player.dispose);
    var polls = 0;
    final played = playCloudClip(
      player: player,
      clip: CloudAudioClip(Uint8List(4), 'audio/wav'),
      isCancelled: () {
        polls++;
        return false;
      },
    );
    while (audio.plays == 0) {
      await pumpEventQueue();
    }
    audio.events.add(const AudioEvent(eventType: AudioEventType.complete));
    expect(await played, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final settled = polls;
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(polls, settled);
  });
}
