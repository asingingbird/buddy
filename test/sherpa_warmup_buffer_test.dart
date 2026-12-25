import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/sherpa_onnx_stt.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/stt_backend.dart';
import 'package:buddy/services/speech/stt_isolate.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _Settings implements SettingsRepo {
  @override
  Future<String?> getString(String key) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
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

class _Resolver implements SpeechBackendResolver {
  _Resolver(this.backend);
  final SttBackend backend;
  @override
  Future<SttBackend?> dictationStt({String? language}) async => backend;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Worker extends SttIsolateClient {
  _Worker(SttIsolateConfig config, bool emitPartials)
    : super(config: config, emitPartials: emitPartials);
  final loading = Completer<void>();
  final ready = Completer<bool>();
  final output = StreamController<SttIsoEvent>.broadcast();
  final pcm = BytesBuilder(copy: false);
  int? active;
  String? language;
  bool loaded = false;
  String expectedLanguage = 'en';
  @override
  bool get isReady => loaded;
  @override
  Stream<SttIsoEvent> get events => output.stream;
  @override
  Future<bool> start() async {
    loading.complete();
    return loaded = await ready.future;
  }

  @override
  void beginSession(int sessionId) {
    active = sessionId;
  }

  @override
  void setLanguage(String language) {
    this.language = language;
  }

  @override
  void sendPcm(Uint8List bytes, int sessionId) {
    expect(active, sessionId);
    expect(
      language,
      expectedLanguage,
      reason: 'language is pinned before warming PCM drains',
    );
    pcm.add(bytes);
  }

  @override
  void finish(int sessionId) {
    final bytes = pcm.toBytes();
    // This tiny fake recognizer reads the fixture's beginning/end speech
    // markers. It cannot report the first words if the warm-up ring evicts them.
    final recognized =
        bytes.length == 31 * 16000 * 2 + 4 &&
        bytes.first == 11 &&
        bytes.last == 22;
    output.add(
      SttIsoFinal(
        recognized ? 'First and last words.' : 'Missing words.',
        sessionId: sessionId,
      ),
    );
  }

  @override
  void reset(int sessionId) {}
  @override
  Future<void> dispose() => output.close();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('SPEECH-38.4 German is pinned through the real Qwen3 backend', () async {
    final dir = await Directory.systemTemp.createTemp('qwen-pin');
    addTearDown(() => dir.delete(recursive: true));
    for (final name in [
      'conv_frontend.onnx',
      'encoder.int8.onnx',
      'decoder.int8.onnx',
    ]) {
      await File('${dir.path}/$name').writeAsBytes([0]);
    }
    await Directory('${dir.path}/tokenizer').create();
    late _Worker worker;
    final created = Completer<void>();
    final backend = SherpaOnnxStt(
      modelDir: dir.path,
      family: SherpaSttFamily.qwen3,
      createClient: (config, partials) {
        worker = _Worker(config, partials)..expectedLanguage = 'de';
        created.complete();
        return worker;
      },
    );
    addTearDown(backend.dispose);
    final audio = _Audio();
    final service = SpeechService(
      resolver: _Resolver(backend),
      settings: _Settings(),
      audioSource: audio,
    );
    final session = service.listenSession(localeId: 'de-DE');
    final events = session.toList();
    await created.future;
    await worker.loading.future;
    worker.ready.complete(true);
    audio.pcm.add(Uint8List(640));
    await pumpEventQueue();
    expect(worker.language, 'de');
    await session.stop();
    await events;
  });

  for (final family in [SherpaSttFamily.senseVoice, SherpaSttFamily.qwen3]) {
    test(
      'sherpa $family retains warming speech beyond the old 30 second ring',
      () async {
        final dir = await Directory.systemTemp.createTemp('sherpa-warmup');
        addTearDown(() => dir.delete(recursive: true));
        for (final name in [
          'model.int8.onnx',
          'tokens.txt',
          'conv_frontend.onnx',
          'encoder.int8.onnx',
          'decoder.int8.onnx',
        ]) {
          await File('${dir.path}/$name').writeAsBytes([0]);
        }
        await Directory('${dir.path}/tokenizer').create();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('plugins.flutter.io/path_provider'),
              (_) async => dir.path,
            );
        late _Worker worker;
        final created = Completer<void>();
        final backend = SherpaOnnxStt(
          modelDir: dir.path,
          family: family,
          createClient: (config, emitPartials) {
            worker = _Worker(config, emitPartials);
            created.complete();
            return worker;
          },
        );
        addTearDown(backend.dispose);
        final audio = _Audio();
        final service = SpeechService(
          resolver: _Resolver(backend),
          settings: _Settings(),
          audioSource: audio,
        );
        final events = <SttEvent>[];
        final finished = Completer<void>();
        final session = service.listenSession(localeId: 'en');
        final subscription = session.listen(
          events.add,
          onDone: finished.complete,
        );
        await created.future;
        await worker.loading.future;
        audio.pcm.add(Uint8List.fromList([11, 12]));
        audio.pcm.add(Uint8List(31 * 16000 * 2));
        audio.pcm.add(Uint8List.fromList([21, 22]));
        await pumpEventQueue();
        await session.stop();
        expect(events.whereType<SttStateChanged>().map((e) => e.state), [
          SttListenState.preparing,
        ]);
        worker.ready.complete(true);
        await finished.future.timeout(const Duration(seconds: 5));
        expect(
          events.whereType<SttFinal>().single.text,
          'First and last words.',
        );
        expect(events.whereType<SttStateChanged>().map((e) => e.state), [
          SttListenState.preparing,
          SttListenState.listening,
          SttListenState.done,
        ]);
        await subscription.cancel();
      },
    );
  }
}
