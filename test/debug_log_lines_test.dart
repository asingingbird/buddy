import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:audioplayers_platform_interface/audioplayers_platform_interface.dart';
import 'package:buddy/core/buddy_temp_dir.dart';
import 'package:buddy/core/log.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/sherpa_onnx_tts.dart';
import 'package:buddy/services/speech/sherpa_tts_isolate.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_worker.dart';
import 'package:buddy/services/speech/stt_backend.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// The four debug-only log lines the device checks read their numbers from
/// (owner, 2026-11-30, DEBUG-LOGS A): `[tts] first-audio ms=N` (DC-010),
/// `[call] meter-rms 0.1234` (DC-011, DC-145) and
/// `[speech] worker-shutdown ms=N timedOut=false|true` (DC-143). Each is
/// produced in a debug run and nothing at all in a release build.

class _Audio extends AudioplayersPlatformInterface {
  final events = StreamController<AudioEvent>.broadcast();
  int plays = 0;
  @override
  Stream<AudioEvent> getEventStream(String playerId) => events.stream;
  @override
  Future<void> setSourceUrl(
    String playerId,
    String url, {
    bool? isLocal,
    String? mimeType,
  }) async => events.add(
    const AudioEvent(eventType: AudioEventType.prepared, isPrepared: true),
  );
  @override
  Future<void> resume(String playerId) async => plays++;
  @override
  Future<void> stop(String playerId) async {}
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
  @override
  Future<SynthResult> synthesize(
    String text, {
    required SynthModelConfig config,
    required int speakerId,
    required double speed,
  }) async => SynthResult(id: 1, samples: Float32List(160), sampleRate: 16000);
}

class _Settings implements SettingsRepo {
  @override
  Future<String?> getString(String key) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Mic implements AudioSource {
  final pcm = StreamController<Uint8List>.broadcast();
  @override
  Stream<Uint8List> start({int sampleRate = 16000}) => pcm.stream;
  @override
  Future<void> stop() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Resolver implements SpeechBackendResolver {
  @override
  Future<SttBackend?> dictationStt({String? language}) =>
      Completer<SttBackend?>().future;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void _ackingWorker(SendPort main) {
  final commands = ReceivePort();
  main.send(commands.sendPort);
  commands.listen((message) {
    if (message is SpeechWorkerShutdown) message.reply.send('done');
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<String> printed;
  late DebugPrintCallback originalDebugPrint;

  setUp(() {
    originalDebugPrint = debugPrint;
    printed = <String>[];
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message != null) printed.add(message);
    };
  });
  tearDown(() {
    debugPrint = originalDebugPrint;
    AppLog.debugResetReleaseSimulation();
  });

  List<String> lines(String tag) =>
      printed.where((l) => l.contains('[$tag] ')).toList();

  Future<void> workerShutdown() async {
    final worker = SpeechWorker((_) {});
    await worker.start((port) => Isolate.spawn(_ackingWorker, port));
    await worker.dispose().timeout(const Duration(seconds: 5));
  }

  group('worker shutdown (DC-143)', () {
    test('a debug run logs the milliseconds and the timed-out flag', () async {
      await workerShutdown();
      final shutdown = lines('speech').where(
        (l) => RegExp(
          r'\[speech\] worker-shutdown ms=\d+ timedOut=false$',
        ).hasMatch(l),
      );
      expect(shutdown, hasLength(1));
    });

    test('a release build logs nothing', () async {
      AppLog.debugSimulateRelease = true;
      await workerShutdown();
      expect(printed, isEmpty);
    });
  });

  group('meter (DC-011, DC-145)', () {
    // 17 meter readings of a steady half-scale tone, 1067 samples each.
    Future<void> speak() async {
      final mic = _Mic();
      final service = SpeechService(
        resolver: _Resolver(),
        settings: _Settings(),
        audioSource: mic,
      );
      final session = service.listenSession();
      final sub = session.listen((_) {});
      await pumpEventQueue();
      final tone = Uint8List(1067 * 2);
      final data = ByteData.sublistView(tone);
      for (var i = 0; i < 1067; i++) {
        data.setInt16(i * 2, 16384, Endian.little);
      }
      for (var i = 0; i < 17; i++) {
        mic.pcm.add(tone);
        await pumpEventQueue();
      }
      await session.stop();
      await sub.cancel();
      await mic.pcm.close();
    }

    test('a debug run logs one number about every half second', () async {
      await speak();
      final meter = lines('call');
      expect(meter, hasLength(3), reason: 'readings 1, 9 and 17 of 17');
      for (final line in meter) {
        expect(line, endsWith('[call] meter-rms 0.5000'));
      }
    });

    test('a release build logs nothing', () async {
      AppLog.debugSimulateRelease = true;
      await speak();
      expect(printed, isEmpty);
    });
  });

  group('request to first audio (DC-010)', () {
    late Directory directory;
    late _Audio audio;
    setUp(() async {
      audio = _Audio();
      AudioplayersPlatformInterface.instance = audio;
      GlobalAudioplayersPlatformInterface.instance = _GlobalAudio();
      directory = await Directory.systemTemp.createTemp('debug_log_tts_');
      PathProviderPlatform.instance = _Paths(directory.path);
      for (final (name, size) in [
        ('model.onnx', 110000),
        ('tokens.txt', 6),
        ('voices.bin', 6),
      ]) {
        await File('${directory.path}/$name').writeAsBytes(Uint8List(size));
      }
    });
    tearDown(() async {
      await pumpEventQueue();
      await audio.events.close();
      await deleteBuddyTempDir();
      await directory.delete(recursive: true);
    });

    Future<void> read() async {
      final tts = SherpaOnnxTts(
        modelDir: directory.path,
        synthesizer: _Synth(),
      );
      var ended = false;
      tts
          .speak('Good morning to you.\n\nSee you again later.')
          .listen((_) {}, onDone: () => ended = true);
      for (var i = 0; i < 400 && audio.plays == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(audio.plays, 1);
      audio.events.add(const AudioEvent(eventType: AudioEventType.complete));
      for (var i = 0; i < 400 && audio.plays < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      audio.events.add(const AudioEvent(eventType: AudioEventType.complete));
      for (var i = 0; i < 400 && !ended; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      tts.dispose();
    }

    test('a debug run logs it once per read, not per clip', () async {
      await read();
      final first = lines('tts').where((l) => l.contains('first-audio'));
      expect(first, hasLength(1), reason: 'the second clip adds none');
      expect(first.single, matches(RegExp(r'\[tts\] first-audio ms=\d+$')));
    });

    test('a release build logs nothing', () async {
      AppLog.debugSimulateRelease = true;
      await read();
      expect(printed, isEmpty);
    });
  });
}
