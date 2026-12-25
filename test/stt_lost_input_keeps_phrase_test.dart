import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/cloud/adapters/deepgram_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/adapters/elevenlabs_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/adapters/openai_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_stt.dart';
import 'package:buddy/services/speech/sherpa_onnx_stt.dart';
import 'package:buddy/services/speech/speech_worker.dart';
import 'package:buddy/services/speech/stt_backend.dart';
import 'package:buddy/services/speech/stt_isolate.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web_socket_channel/io.dart';

/// REG-314 line 6: since REG-311 a take whose input is gone (no input left,
/// an iPhone interruption, Android's audio-focus loss) ends with
/// AudioSourceUnavailable. That error ends the take's audio, as a stop
/// does, so what was heard since the last pause is still decoded (on
/// device), uploaded (a batch cloud recognizer) or flushed with CloseStream
/// (Deepgram); the take then ends with the capture error, after a final
/// that says the error follows.

const _lost = AudioSourceUnavailable(
  'Microphone capture is unavailable: the microphone was lost (pause).',
);

/// A scripted on-device worker (a real isolate, no native library): it
/// answers each finish with the phrase it was sent.
void _worker(SendPort toMain) {
  final commands = ReceivePort();
  toMain.send(commands.sendPort);
  toMain.send(SttIsolateClient.loadedForTesting);
  commands.listen((command) {
    if (command is SpeechWorkerShutdown) {
      command.reply.send(true);
      commands.close();
      return;
    }
    final session = SttIsolateClient.finishedSessionForTesting(command);
    if (session != null) {
      toMain.send(SttIsoFinal('the phrase in progress', sessionId: session));
    }
  });
}

class _Audio implements AudioSource {
  final pcm = StreamController<Uint8List>.broadcast();
  @override
  Stream<Uint8List> start({int sampleRate = 16000}) => pcm.stream;
  @override
  Future<void> stop() async {
    if (!pcm.isClosed) await pcm.close();
  }

  /// What RecordAudioSource does when its input is gone.
  Future<void> lose() async {
    pcm.addError(_lost);
    await pcm.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Waits, in real time, for [reached] (a worker isolate or a loopback
/// server answers on its own schedule).
Future<void> _until(bool Function() reached) async {
  for (var i = 0; i < 1000 && !reached(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

/// [seconds] of a loud tone: speech to the energy chunker, with no pause.
Uint8List _tone(double seconds) {
  final n = (16000 * seconds).round();
  final out = Uint8List(n * 2);
  final view = ByteData.sublistView(out);
  for (var i = 0; i < n; i++) {
    view.setInt16(
      i * 2,
      (8000 * math.sin(2 * math.pi * 220 * i / 16000)).round(),
      Endian.little,
    );
  }
  return out;
}

/// One take: listens on [stt], sends [pcm] once it listens, then stops it
/// as the user's Stop does or loses the input; returns every event, once
/// the listen ended.
Future<List<SttEvent>> _take(
  SttBackend stt,
  Uint8List pcm, {
  required bool lost,
}) async {
  final audio = _Audio();
  final events = <SttEvent>[];
  var done = false;
  stt
      .listen(localeId: 'en', audioSource: audio)
      .listen(events.add, onDone: () => done = true);
  await _until(
    () =>
        done ||
        events.any(
          (e) => e is SttStateChanged && e.state == SttListenState.listening,
        ),
  );
  for (var at = 0; at < pcm.length; at += 3200) {
    audio.pcm.add(
      Uint8List.sublistView(pcm, at, math.min(at + 3200, pcm.length)),
    );
    await Future<void>.delayed(Duration.zero);
  }
  if (lost) {
    await audio.lose();
  } else {
    await stt.stop();
  }
  await _until(() => done);
  expect(done, isTrue, reason: 'the listen ended');
  return events;
}

/// The end of a take whose input was lost: what was heard, marked as
/// followed by an error, then the capture error, then done.
void _expectHeardThenLost(List<SttEvent> events, String heard) {
  final end = events
      .where(
        (e) =>
            e is SttFinal ||
            e is SttError ||
            (e is SttStateChanged && e.state == SttListenState.done),
      )
      .toList();
  expect(end, hasLength(3), reason: '$end');
  final last = end[0] as SttFinal;
  expect(last.text, heard);
  expect(last.terminalErrorFollows, isTrue);
  final error = end[1] as SttError;
  expect(error.permanent, isTrue);
  expect(error.cause, same(_lost));
  expect((end[2] as SttStateChanged).state, SttListenState.done);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('on device (SenseVoice, Qwen3)', () {
    late Directory dir;
    late SherpaOnnxStt backend;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('stt-lost-input');
      addTearDown(() => dir.delete(recursive: true));
      await File('${dir.path}/model.int8.onnx').writeAsBytes([0]);
      await File('${dir.path}/tokens.txt').writeAsString('a 0\n');
      backend = SherpaOnnxStt(
        modelDir: dir.path,
        family: SherpaSttFamily.senseVoice,
        createClient: (config, emitPartials) => SttIsolateClient(
          config: config,
          emitPartials: emitPartials,
          spawnWorker: (toMain, onExit, onError) => Isolate.spawn(
            _worker,
            toMain,
            errorsAreFatal: false,
            onExit: onExit,
            onError: onError,
          ),
        ),
      );
      addTearDown(backend.dispose);
    });

    test('a stopped take decodes the phrase in progress', () async {
      final events = await _take(backend, Uint8List(6400), lost: false);
      final last = events.whereType<SttFinal>().single;
      expect(last.text, 'the phrase in progress');
      expect(last.terminalErrorFollows, isFalse);
      expect(events.whereType<SttError>(), isEmpty);
    });

    test(
      'a lost input decodes it too, then ends with the capture error',
      () async {
        final events = await _take(backend, Uint8List(6400), lost: true);
        _expectHeardThenLost(events, 'the phrase in progress');
      },
    );

    test('an input lost before any audio ends the take with the error at '
        'once', () async {
      final events = await _take(backend, Uint8List(0), lost: true);
      expect(events.whereType<SttFinal>(), isEmpty);
      final error = events.whereType<SttError>().single;
      expect(error.permanent, isTrue);
      expect(error.cause, same(_lost));
    });
  });

  group('batch cloud recognizers', () {
    late HttpServer server;
    late int uploads;
    // The test binding answers every HTTP request with 400; these talk to
    // a loopback server.
    final previousHttp = HttpOverrides.current;
    setUp(() => HttpOverrides.global = null);
    tearDown(() => HttpOverrides.global = previousHttp);
    setUp(() async {
      uploads = 0;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        await request.drain<void>();
        uploads++;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({'text': 'the phrase in progress'}));
        await request.response.close();
      });
    });

    final adapters = <String, CloudSttAdapter Function()>{
      'OpenAI-compatible': () => OpenAiSpeechAdapter(dio: Dio()),
      'ElevenLabs': () => ElevenLabsSpeechAdapter(dio: Dio()),
    };
    for (final MapEntry(key: name, value: adapter) in adapters.entries) {
      CloudStt stt() => CloudStt(
        adapter: adapter(),
        config: CloudSpeechConfig(
          baseUrl: name == 'ElevenLabs'
              ? 'http://127.0.0.1:${server.port}'
              : 'http://127.0.0.1:${server.port}/v1',
          apiKey: 'k',
          apiName: 'whisper-1',
        ),
        backendId: 'cloud',
      );

      // 1.5 s of speech with no pause: a chunk in progress, shorter than
      // the 2 s a pause needs before it cuts one, so nothing went up yet.
      test('$name: a stopped take uploads the chunk in progress', () async {
        final events = await _take(stt(), _tone(1.5), lost: false);
        expect(uploads, 1);
        final last = events.whereType<SttFinal>().single;
        expect(last.text, 'the phrase in progress');
        expect(last.terminalErrorFollows, isFalse);
        expect(events.whereType<SttError>(), isEmpty);
      });

      test('$name: a lost input uploads it too, then ends with the capture '
          'error', () async {
        final events = await _take(stt(), _tone(1.5), lost: true);
        expect(uploads, 1);
        _expectHeardThenLost(events, 'the phrase in progress');
      });
    }
  });

  group('Deepgram', () {
    String result(String text, {required bool isFinal}) => jsonEncode({
      'type': 'Results',
      'is_final': isFinal,
      'channel': {
        'alternatives': [
          {'transcript': text},
        ],
      },
    });

    late HttpServer server;
    late List<String> controls;
    setUp(() async {
      controls = [];
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      // Answers audio with an interim window; on CloseStream it sends that
      // window as final and closes, as Deepgram documents; on a plain close
      // it just closes.
      server.listen((request) async {
        final wire = await WebSocketTransformer.upgrade(request);
        wire.listen((message) {
          if (message is String) {
            controls.add(message);
            if (message.contains('CloseStream')) {
              wire.add(result('hello there', isFinal: true));
              unawaited(wire.close());
            }
          } else {
            wire.add(result('hello there', isFinal: false));
          }
        }, onDone: () => unawaited(wire.close()));
      });
    });

    CloudStt stt() => CloudStt(
      adapter: DeepgramSpeechAdapter(
        connect: (_, _) async {
          final channel = IOWebSocketChannel.connect(
            'ws://127.0.0.1:${server.port}',
          );
          await channel.ready;
          return channel;
        },
      ),
      config: const CloudSpeechConfig(
        baseUrl: '',
        apiKey: 'k',
        apiName: 'nova-3',
      ),
      backendId: 'cloud',
    );

    Future<List<SttEvent>> take({required bool lost}) async {
      final events = await _take(stt(), Uint8List(3200), lost: lost);
      expect(events.whereType<SttPartial>().first.text, 'hello there');
      return events;
    }

    test('a stopped take sends CloseStream and keeps the words', () async {
      final events = await take(lost: false);
      expect(controls.where((c) => c.contains('CloseStream')), hasLength(1));
      expect(events.whereType<SttFinal>().single.text, 'hello there');
      expect(events.whereType<SttError>(), isEmpty);
    });

    test('a lost input sends CloseStream too, keeps the words on screen, '
        'then ends with the capture error', () async {
      final events = await take(lost: true);
      expect(controls.where((c) => c.contains('CloseStream')), hasLength(1));
      _expectHeardThenLost(events, 'hello there');
    });
  });
}
