import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/sherpa_onnx_stt.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/stt_backend.dart';
import 'package:buddy/services/speech/stt_isolate.dart';
import 'package:flutter_test/flutter_test.dart';

class _Settings implements SettingsRepo {
  final values = <String, String>{};
  @override
  Future<String?> getString(String key) async => values[key];
  @override
  Future<void> setString(String key, String value) async => values[key] = value;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Audio implements AudioSource {
  StreamController<Uint8List>? pcm;
  @override
  Stream<Uint8List> start({int sampleRate = 16000}) =>
      (pcm = StreamController<Uint8List>.broadcast()).stream;
  @override
  Future<void> stop() async {
    if (pcm case final pcm? when !pcm.isClosed) await pcm.close();
  }

  @override
  Future<void> pause() async {}
  @override
  Future<void> resume() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Resolver implements SpeechBackendResolver {
  _Resolver(this.backend);
  final SttBackend backend;
  @override
  Future<SttBackend?> dictationStt({String? language}) async => backend;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A worker that records the language pins it is sent.
class _Worker extends SttIsolateClient {
  _Worker(SttIsolateConfig config, bool emitPartials)
    : super(config: config, emitPartials: emitPartials);
  final output = StreamController<SttIsoEvent>.broadcast();
  final pins = <String>[];
  bool loaded = false;
  bool disposed = false;
  @override
  bool get isReady => loaded;
  @override
  Stream<SttIsoEvent> get events => output.stream;
  @override
  Future<bool> start() async => loaded = true;
  @override
  void beginSession(int sessionId) {}
  @override
  void setLanguage(String language) => pins.add(language);
  @override
  void sendPcm(Uint8List bytes, int sessionId) {}
  @override
  void finish(int sessionId) =>
      output.add(SttIsoFinal('done', sessionId: sessionId));
  @override
  void reset(int sessionId) {}
  @override
  Future<void> dispose() async {
    disposed = true;
    await output.close();
  }
}

Future<Directory> _modelDir(SherpaSttFamily family) async {
  final dir = await Directory.systemTemp.createTemp('stt-language');
  if (family == SherpaSttFamily.qwen3) {
    for (final name in [
      'conv_frontend.onnx',
      'encoder.int8.onnx',
      'decoder.int8.onnx',
    ]) {
      await File('${dir.path}/$name').writeAsBytes([0]);
    }
    await Directory('${dir.path}/tokenizer').create();
  } else {
    await File('${dir.path}/model.int8.onnx').writeAsBytes([0]);
    await File('${dir.path}/tokens.txt').writeAsString('a 0\n');
  }
  return dir;
}

/// Waits, in real time, for a listen to reach its worker: the backend reads
/// the model folder before it builds or reuses one.
Future<void> until(bool Function() reached) async {
  for (var i = 0; i < 1000 && !reached(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<({SpeechService service, List<_Worker> workers})> setUpBackend(
    SherpaSttFamily family,
  ) async {
    final dir = await _modelDir(family);
    addTearDown(() => dir.delete(recursive: true));
    final workers = <_Worker>[];
    final backend = SherpaOnnxStt(
      modelDir: dir.path,
      family: family,
      createClient: (config, partials) {
        final worker = _Worker(config, partials);
        workers.add(worker);
        return worker;
      },
    );
    addTearDown(backend.dispose);
    final service = SpeechService(
      resolver: _Resolver(backend),
      settings: _Settings(),
      audioSource: _Audio(),
      hasInputDevice: () async => true,
    );
    return (service: service, workers: workers);
  }

  // SPEECH-47: SenseVoice reads its language only from the recognizer's
  // config, so the menu's change has to reach the worker as a language the
  // worker applies in place, and the next dictation in that language keeps
  // the worker.
  test('a mid-session language change is pinned on the SenseVoice worker, '
      'which the next dictation in that language keeps', () async {
    final (:service, :workers) = await setUpBackend(SherpaSttFamily.senseVoice);
    final session = service.listenSession(localeId: 'en');
    final events = session.toList();
    await until(() => workers.isNotEmpty && workers.single.pins.isNotEmpty);
    expect(workers.single.config.language, 'en');

    // The mic button's language menu: pause, choose Chinese, resume.
    await session.pause();
    await session.setLanguage('zh');
    await session.resume();
    await pumpEventQueue();
    expect(workers.single.pins.last, 'zh');
    await session.stop();
    await events;

    final next = service.listenSession(localeId: 'zh');
    final nextEvents = next.toList();
    // The listen pins its language on the worker it keeps, or on a new one.
    await until(() => workers.length > 1 || workers.single.pins.length > 2);
    expect(workers, hasLength(1), reason: 'the worker already decodes zh');
    expect(workers.single.disposed, isFalse);
    expect(workers.single.pins.last, 'zh');
    await next.stop();
    await nextEvents;

    // Another language between dictations still builds a fresh worker.
    final third = service.listenSession(localeId: 'ja');
    final thirdEvents = third.toList();
    await until(() => workers.length > 1 || workers.single.pins.length > 3);
    expect(workers, hasLength(2));
    expect(workers.last.config.language, 'ja');
    await third.stop();
    await thirdEvents;
  });

  test('a Qwen3 worker is kept across a language change, its language '
      'pinned per stream', () async {
    final (:service, :workers) = await setUpBackend(SherpaSttFamily.qwen3);
    final first = service.listenSession(localeId: 'en');
    final firstEvents = first.toList();
    await until(() => workers.isNotEmpty && workers.single.pins.isNotEmpty);
    await first.stop();
    await firstEvents;

    final second = service.listenSession(localeId: 'de');
    final secondEvents = second.toList();
    await until(() => workers.length > 1 || workers.single.pins.length > 1);
    expect(workers, hasLength(1));
    expect(workers.single.disposed, isFalse);
    expect(workers.single.pins.last, 'de');
    await second.stop();
    await secondEvents;
  });

  test('the worker replaces SenseVoice\'s language in its config; Qwen3 '
      'takes the stream option', () {
    const senseVoice = SttIsolateConfig(
      isQwen3: false,
      senseVoiceModel: '/m/model.int8.onnx',
      tokens: '/m/tokens.txt',
      language: 'en',
      numThreads: 3,
    );
    final switched = sttRecognizerConfigForLanguage(senseVoice, 'zh')!;
    final built = sttRecognizerConfigForLanguage(
      senseVoice,
      senseVoice.language,
    )!;
    expect(switched.model.senseVoice.language, 'zh');
    expect(built.model.senseVoice.language, 'en');
    for (final config in [switched, built]) {
      expect(config.model.senseVoice.model, '/m/model.int8.onnx');
      expect(config.model.senseVoice.useInverseTextNormalization, isTrue);
      expect(config.model.tokens, '/m/tokens.txt');
      expect(config.model.modelType, 'sense_voice');
      expect(config.model.numThreads, 3);
    }
    expect(
      sttRecognizerConfigForLanguage(
        const SttIsolateConfig(isQwen3: true, language: 'en'),
        'de',
      ),
      isNull,
    );
  });
}
