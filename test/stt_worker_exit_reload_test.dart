import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/sherpa_onnx_stt.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_worker.dart';
import 'package:buddy/services/speech/stt_backend.dart';
import 'package:buddy/services/speech/stt_isolate.dart';
import 'package:flutter_test/flutter_test.dart';

/// UNC-44 (CHK-6 step 4): a speech-recognition worker whose isolate exits
/// leaves a client that can never decode again. The next listen must not be
/// told that client is ready: it drops it and loads a fresh worker, warming
/// up as a first listen does. A live worker is still reused.
///
/// The workers here are real isolates running a scripted recognizer (no
/// native library): each hands over its command port and reports its model
/// loaded; a dying one exits at the first command it gets, the others answer
/// each finish with a transcript.
void _scriptedWorker(List<Object?> args) {
  final toMain = args[0]! as SendPort;
  final dies = args[1]! as bool;
  final commands = ReceivePort();
  toMain.send(commands.sendPort);
  toMain.send(SttIsolateClient.loadedForTesting);
  commands.listen((command) {
    if (dies) Isolate.exit();
    if (command is SpeechWorkerShutdown) {
      command.reply.send(true);
      commands.close();
      return;
    }
    final session = SttIsolateClient.finishedSessionForTesting(command);
    if (session != null) {
      toMain.send(SttIsoFinal('Hello again.', sessionId: session));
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

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Waits, in real time, for [reached] (a worker isolate answers on its own
/// schedule).
Future<void> _until(bool Function() reached) async {
  for (var i = 0; i < 1000 && !reached(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

/// SPEECH-57 line 6: dictation through [SpeechService], as the app runs it.
class _NoSettings implements SettingsRepo {
  @override
  Future<String?> getString(String key) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A microphone that counts its stops.
class _CountingMic implements AudioSource {
  int stops = 0;
  @override
  Stream<Uint8List> start({int sampleRate = 16000}) =>
      StreamController<Uint8List>.broadcast().stream;
  @override
  Future<void> stop() async => stops++;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _OneRecognizer implements SpeechBackendResolver {
  _OneRecognizer(this.backend);
  final SttBackend backend;
  @override
  Future<SttBackend?> dictationStt({String? language}) async => backend;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A worker whose native model load fails, as a damaged model file does.
class _FailingLoad extends SttIsolateClient {
  _FailingLoad(SttIsolateConfig config, bool emitPartials)
    : super(config: config, emitPartials: emitPartials);
  final output = StreamController<SttIsoEvent>.broadcast();
  bool disposed = false;
  @override
  bool get isReady => false;
  @override
  Stream<SttIsoEvent> get events => output.stream;
  @override
  Future<bool> start() async => false;
  @override
  void beginSession(int sessionId) {}
  @override
  void setLanguage(String language) {}
  @override
  void sendPcm(Uint8List bytes, int sessionId) {}
  @override
  void finish(int sessionId) {}
  @override
  void reset(int sessionId) {}
  @override
  Future<void> dispose() async {
    disposed = true;
    if (!output.isClosed) await output.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late List<SttIsolateClient> clients;
  late SherpaOnnxStt backend;

  /// A SenseVoice backend whose first [dying] workers exit mid-session.
  void setUpBackend({required int dying}) {
    clients = [];
    backend = SherpaOnnxStt(
      modelDir: dir.path,
      family: SherpaSttFamily.senseVoice,
      createClient: (config, emitPartials) {
        final dies = clients.length < dying;
        final client = SttIsolateClient(
          config: config,
          emitPartials: emitPartials,
          spawnWorker: (toMain, onExit, onError) => Isolate.spawn(
            _scriptedWorker,
            [toMain, dies],
            errorsAreFatal: false,
            onExit: onExit,
            onError: onError,
          ),
        );
        clients.add(client);
        return client;
      },
    );
    addTearDown(backend.dispose);
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('stt-worker-exit');
    addTearDown(() => dir.delete(recursive: true));
    await File('${dir.path}/model.int8.onnx').writeAsBytes([0]);
    await File('${dir.path}/tokens.txt').writeAsString('a 0\n');
  });

  /// One dictation: listens, says something, stops, and returns what the
  /// listen reported (bounded, so a listen that never ends fails the test
  /// rather than hanging it).
  Future<List<SttEvent>> dictate() async {
    final audio = _Audio();
    final events = <SttEvent>[];
    var done = false;
    backend
        .listen(localeId: 'en', audioSource: audio)
        .listen(events.add, onDone: () => done = true);
    await _until(
      () =>
          done ||
          events.any(
            (e) => e is SttStateChanged && e.state == SttListenState.listening,
          ),
    );
    audio.pcm.add(Uint8List(640));
    await backend.stop();
    await _until(() => done);
    return events;
  }

  List<SttListenState> states(List<SttEvent> events) => [
    for (final e in events.whereType<SttStateChanged>()) e.state,
  ];

  test('after the worker exits, the next listen loads a fresh worker and '
      'hears the user', () async {
    setUpBackend(dying: 1);
    final audio = _Audio();
    final first = <SttEvent>[];
    backend.listen(localeId: 'en', audioSource: audio).listen(first.add);
    // The worker loads, then exits mid-session.
    await _until(() => first.whereType<SttError>().isNotEmpty);
    expect(first.whereType<SttError>().single.message, 'speech worker exited');
    await backend.cancel();
    await audio.stop();

    final second = await dictate();
    // Warming up, then listening once the new worker loaded, then the
    // transcript: told ready by a dead worker, the listen never ended.
    expect(states(second), [
      SttListenState.preparing,
      SttListenState.listening,
      SttListenState.done,
    ], reason: 'clients built: ${clients.length}');
    expect(
      clients,
      hasLength(2),
      reason: "the dead worker's client is dropped and a new one built",
    );
    expect(second.whereType<SttFinal>().single.text, 'Hello again.');
    expect(second.whereType<SttError>(), isEmpty);
  });

  // SPEECH-51 line 3: the exit reached the listen as an error that was not
  // permanent, so dictation kept showing it listened and Stop waited for a
  // final the dead worker would never send.
  test('a worker that exits during a listen ends that listen with its '
      'error, with no Stop, and lets the microphone go', () async {
    setUpBackend(dying: 1);
    final audio = _Audio();
    final events = <SttEvent>[];
    var done = false;
    backend
        .listen(localeId: 'en', audioSource: audio)
        .listen(events.add, onDone: () => done = true);
    await _until(() => done);
    expect(done, isTrue, reason: 'the listen ended');
    final error = events.whereType<SttError>().single;
    expect(error.message, 'speech worker exited');
    expect(error.permanent, isTrue);
    expect(events.whereType<SttFinal>(), isEmpty);
    await _until(() => audio.pcm.isClosed);
    expect(audio.pcm.isClosed, isTrue, reason: 'capture stopped');

    // The next listen loads a fresh worker and hears the user.
    final next = await dictate();
    expect(clients, hasLength(2));
    expect(next.whereType<SttFinal>().single.text, 'Hello again.');
  });

  test('a live worker is kept for the next listen', () async {
    setUpBackend(dying: 0);
    final first = await dictate();
    expect(first.whereType<SttFinal>().single.text, 'Hello again.');
    final second = await dictate();
    expect(clients, hasLength(1), reason: 'the warm worker is reused');
    expect(second.whereType<SttFinal>().single.text, 'Hello again.');
  });

  test('a client whose worker exited no longer claims the load it finished '
      'before', () async {
    final errors = <SttIsoEvent>[];
    final client = SttIsolateClient(
      config: const SttIsolateConfig(isQwen3: false),
      emitPartials: false,
      spawnWorker: (toMain, onExit, onError) => Isolate.spawn(
        _scriptedWorker,
        [toMain, true],
        errorsAreFatal: false,
        onExit: onExit,
        onError: onError,
      ),
    );
    addTearDown(client.dispose);
    client.events.listen(errors.add);
    expect(await client.start(), isTrue);
    expect(client.isReady, isTrue);

    client.beginSession(1);
    await _until(() => errors.isNotEmpty);
    expect(
      errors.whereType<SttIsoError>().single.message,
      'speech worker exited',
    );
    expect(client.isReady, isFalse);
    expect(await client.start(), isFalse);
  });

  // SPEECH-57 line 6: with either failure's error and close taken out, the
  // dictation sat on Warming up with the microphone open and every test
  // passed; the only guard read the source text.
  group('a model that cannot be used', () {
    Future<List<SttEvent>> dictateThrough(SpeechService service) => service
        .listenSession(localeId: 'en')
        .toList()
        .timeout(const Duration(seconds: 5));

    test('model files missing: the dictation ends with its error and lets '
        'the microphone go', () async {
      final empty = Directory('${dir.path}/empty')..createSync();
      final missing = SherpaOnnxStt(
        modelDir: empty.path,
        family: SherpaSttFamily.senseVoice,
      );
      addTearDown(missing.dispose);
      final mic = _CountingMic();
      final service = SpeechService(
        resolver: _OneRecognizer(missing),
        settings: _NoSettings(),
        audioSource: mic,
      );

      final events = await dictateThrough(service);

      final error = events.whereType<SttError>().single;
      expect(error.message, 'Failed to locate STT model files');
      expect(error.permanent, isTrue);
      expect(
        events.whereType<SttFinal>().where((f) => f.text.isNotEmpty),
        isEmpty,
      );
      await pumpEventQueue();
      expect(mic.stops, greaterThan(0), reason: 'the microphone is let go');
    });

    test(
      'a model that fails to load: the dictation ends with its error, '
      'lets the microphone go, and the next one loads a new worker',
      () async {
        final failing = <_FailingLoad>[];
        final damaged = SherpaOnnxStt(
          modelDir: dir.path,
          family: SherpaSttFamily.senseVoice,
          createClient: (config, partials) {
            final client = _FailingLoad(config, partials);
            failing.add(client);
            return client;
          },
        );
        addTearDown(damaged.dispose);
        final mic = _CountingMic();
        final service = SpeechService(
          resolver: _OneRecognizer(damaged),
          settings: _NoSettings(),
          audioSource: mic,
        );

        final first = await dictateThrough(service);

        final error = first.whereType<SttError>().single;
        expect(error.message, 'Failed to load STT model');
        expect(error.permanent, isTrue);
        await pumpEventQueue();
        expect(mic.stops, greaterThan(0), reason: 'the microphone is let go');
        expect(failing.single.disposed, isTrue);

        final second = await dictateThrough(service);
        expect(
          second.whereType<SttError>().single.message,
          'Failed to load STT model',
        );
        expect(failing, hasLength(2), reason: 'a failed load is not reused');
      },
    );
  });
}
