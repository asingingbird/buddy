import 'dart:convert';

import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/services/speech/cloud/adapters/deepgram_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/adapters/elevenlabs_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/adapters/openai_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

class _CaptureAdapter implements HttpClientAdapter {
  RequestOptions? request;
  Future<void>? cancelFuture;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    request = options;
    this.cancelFuture = cancelFuture;
    return ResponseBody.fromBytes(utf8.encode('{}'), 200);
  }

  @override
  void close({bool force = false}) {}
}

CloudSpeechConfig cfg(String baseUrl) =>
    CloudSpeechConfig(baseUrl: baseUrl, apiKey: 'secret', apiName: 'tts-model');

void main() {
  test(
    'OpenAI preconnect warms the configured origin without synthesis',
    () async {
      final capture = _CaptureAdapter();
      final adapter = OpenAiSpeechAdapter(
        dio: Dio()..httpClientAdapter = capture,
      );

      await adapter.preconnect(cfg('https://voice.example/v1'));

      expect(capture.request!.method, 'GET');
      expect(
        capture.request!.uri,
        Uri.parse('https://voice.example/v1/models'),
      );
      expect(capture.request!.uri.path, isNot(contains('audio/speech')));
    },
  );

  test(
    'ElevenLabs preconnect uses its authenticated models endpoint',
    () async {
      final capture = _CaptureAdapter();
      final adapter = ElevenLabsSpeechAdapter(
        dio: Dio()..httpClientAdapter = capture,
      );

      await adapter.preconnect(cfg('https://eleven.example/custom'));

      expect(
        capture.request!.uri,
        Uri.parse('https://eleven.example/v1/models'),
      );
    },
  );

  test('Deepgram preconnect uses the same address as TTS', () async {
    final capture = _CaptureAdapter();
    final adapter = DeepgramSpeechAdapter(
      dio: Dio()..httpClientAdapter = capture,
    );

    await adapter.preconnect(cfg('https://deepgram.example/proxy'));

    expect(
      capture.request!.uri,
      Uri.parse('https://deepgram.example/proxy/v1/models'),
    );
  });

  for (final vendor in ['deepgram', 'elevenlabs']) {
    test(
      '$vendor malformed override fails at use without contacting default',
      () async {
        final capture = _CaptureAdapter();
        final dio = Dio()..httpClientAdapter = capture;
        final CloudTtsAdapter adapter = vendor == 'deepgram'
            ? DeepgramSpeechAdapter(dio: dio)
            : ElevenLabsSpeechAdapter(dio: dio);
        await expectLater(
          adapter.synthesize('hello', cfg('https://[')),
          throwsFormatException,
        );
        expect(capture.request, isNull);
      },
    );
  }

  for (final vendor in ['openai', 'deepgram', 'elevenlabs']) {
    test(
      '$vendor compatible empty destination fails without contacting the vendor',
      () async {
        final capture = _CaptureAdapter();
        final dio = Dio()..httpClientAdapter = capture;
        final CloudTtsAdapter adapter = switch (vendor) {
          'openai' => OpenAiSpeechAdapter(dio: dio),
          'deepgram' => DeepgramSpeechAdapter(dio: dio),
          _ => ElevenLabsSpeechAdapter(dio: dio),
        };
        await expectLater(
          adapter.synthesize(
            'hello',
            cfg('').copyWith(providerKind: ProviderKind.openAiCompatible),
          ),
          throwsFormatException,
        );
        expect(capture.request, isNull);
      },
    );
  }

  for (final vendor in ['openai', 'deepgram', 'elevenlabs']) {
    test(
      '$vendor first-party empty destination uses its official endpoint',
      () async {
        final capture = _CaptureAdapter();
        final dio = Dio()..httpClientAdapter = capture;
        final CloudTtsAdapter adapter = switch (vendor) {
          'openai' => OpenAiSpeechAdapter(dio: dio),
          'deepgram' => DeepgramSpeechAdapter(dio: dio),
          _ => ElevenLabsSpeechAdapter(dio: dio),
        };
        await adapter.preconnect(cfg(''));
        final host = switch (vendor) {
          'openai' => 'api.openai.com',
          'deepgram' => 'api.deepgram.com',
          _ => 'api.elevenlabs.io',
        };
        expect(capture.request!.uri.host, host);
      },
    );
  }

  test('preconnect is bounded and cancellable', () async {
    final capture = _CaptureAdapter();
    final adapter = OpenAiSpeechAdapter(
      dio: Dio()..httpClientAdapter = capture,
    );
    final cancel = CancelSignal();

    await adapter.preconnect(cfg('https://voice.example/v1'), cancel: cancel);

    expect(capture.request!.receiveTimeout, const Duration(seconds: 3));
    expect(capture.request!.connectTimeout, const Duration(seconds: 3));
    expect(capture.request!.sendTimeout, const Duration(seconds: 3));
    expect(capture.cancelFuture, isNotNull);
  });
}
