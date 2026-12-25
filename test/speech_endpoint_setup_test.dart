import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/cloud/adapters/deepgram_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/adapters/elevenlabs_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/adapters/openai_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_stt.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

class _Audio extends AudioSource {
  _Audio() {
    pcm = StreamController<Uint8List>(onCancel: () => cancelled = true);
  }
  late final StreamController<Uint8List> pcm;
  bool cancelled = false;
  @override
  Stream<Uint8List> start({int sampleRate = 16000}) => pcm.stream;
  @override
  Future<void> stop() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> resume() async {}
  @override
  Future<bool> hasPermission() async => true;
  @override
  Future<bool> requestPermission() async => true;
}

class _SetupFailure extends CloudSttAdapter {
  _SetupFailure(this.synchronous);
  final bool synchronous;
  CloudSpeechConfig? seen;
  final error = StateError('setup unavailable');
  @override
  String get id => 'test';
  @override
  bool get streaming => true;
  @override
  Stream<SttEvent> transcribe(
    Stream<Uint8List> pcm,
    CloudSpeechConfig cfg, {
    CancelSignal? cancel,
  }) {
    seen = cfg;
    if (synchronous) throw error;
    return Stream<SttEvent>.error(error);
  }
}

void expectTerminalFailure(List<SttEvent> events) {
  expect(events.whereType<SttError>(), hasLength(1));
  expect(events.whereType<SttFinal>().map((e) => e.text), ['']);
  expect((events.last as SttStateChanged).state, SttListenState.done);
}

void main() {
  const compatible = CloudSpeechConfig(
    baseUrl: '',
    apiKey: 'secret',
    apiName: 'model',
    providerKind: ProviderKind.openAiCompatible,
  );
  for (final synchronous in [true, false]) {
    test(
      'cloud STT terminates ${synchronous ? 'synchronous' : 'stream'} setup errors',
      () async {
        final audio = _Audio();
        final adapter = _SetupFailure(synchronous);
        final backend = CloudStt(
          adapter: adapter,
          config: compatible,
          backendId: 'test',
        );
        final events = await backend
            .listen(audioSource: audio)
            .toList()
            .timeout(const Duration(seconds: 2));
        expectTerminalFailure(events);
        expect(events.whereType<SttError>().single.cause, same(adapter.error));
        expect(audio.cancelled, isTrue);
        expect(adapter.seen!.providerKind, ProviderKind.openAiCompatible);
        await audio.pcm.close();
      },
    );
  }

  for (final vendor in ['openai', 'deepgram', 'elevenlabs']) {
    test(
      '$vendor compatible missing endpoint emits error/final/done without a request',
      () async {
        var requests = 0;
        final dio = Dio();
        dio.interceptors.add(
          InterceptorsWrapper(
            onRequest: (request, handler) {
              requests++;
              handler.reject(DioException(requestOptions: request));
            },
          ),
        );
        final CloudSttAdapter adapter = switch (vendor) {
          'openai' => OpenAiSpeechAdapter(dio: dio),
          'deepgram' => DeepgramSpeechAdapter(
            dio: dio,
            connect: (_, _) async {
              requests++;
              throw StateError('must not dial');
            },
          ),
          _ => ElevenLabsSpeechAdapter(dio: dio),
        };
        final events = await adapter
            .transcribe(const Stream<Uint8List>.empty(), compatible)
            .toList()
            .timeout(const Duration(seconds: 2));
        expectTerminalFailure(events);
        expect(events.whereType<SttError>().single.cause, isNotNull);
        expect(requests, 0);
        dio.close();
      },
    );
  }

  test('Deepgram malformed endpoint terminates setup before dialing', () async {
    var dials = 0;
    final adapter = DeepgramSpeechAdapter(
      connect: (_, _) async {
        dials++;
        throw StateError('must not dial');
      },
    );
    final events = await adapter
        .transcribe(
          const Stream<Uint8List>.empty(),
          compatible.copyWith(baseUrl: 'https://['),
        )
        .toList()
        .timeout(const Duration(seconds: 2));
    expectTerminalFailure(events);
    expect(dials, 0);
  });
}
