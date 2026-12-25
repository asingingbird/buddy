import 'dart:convert';

import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/llm/llm_error.dart';
import 'package:buddy/services/speech/cloud/adapters/openai_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

/// Answers every request with [body] as JSON.
class _JsonAdapter implements HttpClientAdapter {
  _JsonAdapter(this.body, {this.status = 200});
  final Object body;
  final int status;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromString(
    jsonEncode(body),
    status,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );

  @override
  void close({bool force = false}) {}
}

/// Which model ids the voice browser recognises as speech models.
///
/// An "OpenAI-compatible" endpoint may be OpenAI itself, a gateway (OpenRouter,
/// LiteLLM, ...) or a self-hosted server, and each names its speech
/// models differently — so this has to be a general heuristic rather than a
/// list tuned to one provider. A model it fails to recognise is hidden from the
/// browser by default, which is how a usable recogniser goes missing.
void main() {
  ModelKind? kindOf(String id) => OpenAiSpeechAdapter.speechKindOf(id);

  group('recognisers are speech-to-text', () {
    const ids = [
      // Explicit tags.
      'qwen3-asr-flash',
      'vendor/riva-asr-en-us',
      'my-stt-model-v2',
      'some/speech-to-text-v1',
      // Named families.
      'whisper-large-v3',
      'distil-whisper/distil-large-v3',
      'faster-whisper-medium',
      'vendor/parakeet-tdt-0.6b-v2',
      'vendor/canary-1b-flash',
      'sensevoice-small',
      'paraformer-zh',
      'moonshine-tiny',
      'sherpa-onnx-zipformer-en',
      'FunASR/paraformer-large',
      'ibm-granite/granite-speech-3.3-8b',
      // Descriptive names with no tag at all.
      'speech-recognition-v2',
      'audio-to-text-pro',
      'voice-to-text-turbo',
      'auto-caption-model',
      // OpenAI's own.
      'gpt-4o-transcribe',
      'gpt-4o-mini-transcribe',
    ];
    for (final id in ids) {
      test(id, () => expect(kindOf(id), ModelKind.stt));
    }
  });

  group('synthesisers are text-to-speech', () {
    const ids = [
      'openai/gpt-4o-mini-tts',
      'tts-1-hd',
      'vendor/magpie-tts-multilingual-357m',
      'vendor/fastpitch-hifigan-en',
      'eleven_multilingual_v2',
      'deepgram/aura-asteria-en',
      'kokoro-82m',
      'piper-en-amy',
      'coqui/xtts-v2',
      'cosyvoice2-0.5b',
      'styletts2',
      'f5-tts-base',
      'speech-synthesis-v1',
      'neural-voice-emma',
    ];
    for (final id in ids) {
      test(id, () => expect(kindOf(id), ModelKind.tts));
    }
  });

  group('non-speech models are not offered as voices', () {
    const ids = [
      'gpt-5',
      'gemini-3.6-flash',
      'llama-3.3-70b-instruct',
      'claude-opus-5',
      'vendor/chat-4-340b',
      'text-embedding-3-large', // 'embed' guard
      'vendor/riva-translate-4b', // 'translate' guard
      'media-reasoner-7b', // 'dia' only inside a word
      'stable-diffusion-xl',
      'flux-1-dev',
    ];
    for (final id in ids) {
      test(id, () => expect(kindOf(id), isNull));
    }
  });

  group('the STT-before-TTS order is load-bearing', () {
    // The bug this order prevents: the TTS list carries a bare `speech` marker,
    // which also matches plenty of recogniser ids. Whichever list is consulted
    // first claims them, so the specific direction must run first — otherwise
    // every one of these lands in the TTS tab and is unusable as a recogniser.
    const recognisersContainingSpeech = [
      'speech-to-text-v1',
      'speech-recognition-large',
      'granite-speech-3.3-8b',
      'openai/whisper-speech-v3',
    ];
    for (final id in recognisersContainingSpeech) {
      test(id, () => expect(kindOf(id), ModelKind.stt));
    }
  });

  group('speech-to-speech models are neither STT nor TTS', () {
    // Buddy does not use them. Several would otherwise match a speech marker
    // (`voice` → TTS, `nova-` → STT) and show up in both.
    const speechToSpeech = [
      'gpt-realtime',
      'gpt-realtime-mini',
      'gpt-4o-realtime-preview-2024-12-17',
      'openai/gpt-4o-mini-realtime-preview',
      'gpt-4o-audio-preview',
      'grok-voice-latest',
      'grok-voice-realtime',
      'gemini-live-2.5-flash',
      'gemini-2.5-flash-native-audio-preview',
      'amazon.nova-sonic-v1',
    ];
    for (final id in speechToSpeech) {
      test(id, () {
        expect(OpenAiSpeechAdapter.isSpeechToSpeechModelId(id), isTrue);
        expect(kindOf(id), isNull);
      });
    }

    // `live` is matched as a word only, so these recognisers stay STT.
    for (final id in ['deliver-asr-v1', 'listen-pro', 'olive-whisper']) {
      test(id, () {
        expect(OpenAiSpeechAdapter.isSpeechToSpeechModelId(id), isFalse);
        expect(kindOf(id), ModelKind.stt);
      });
    }
  });

  test('a provider\'s speech-to-speech models stay listed for "Show all", '
      'outside the STT and TTS tabs', () async {
    final dio = Dio()
      ..httpClientAdapter = _JsonAdapter({
        'data': [
          {'id': 'gpt-4o-transcribe'},
          {'id': 'gpt-4o-mini-tts'},
          {'id': 'gpt-realtime'},
          {'id': 'grok-voice-realtime'},
        ],
      });
    final models = await OpenAiSpeechAdapter(dio: dio).listModels(
      const CloudSpeechConfig(
        baseUrl: 'https://api.example/v1',
        apiKey: 'k',
        apiName: '',
      ),
    );
    final byId = {for (final m in models) m.apiName: m};

    expect(byId.keys, hasLength(4), reason: 'every model the provider has');
    expect(byId['gpt-4o-transcribe']!.looksLikeSpeech, isTrue);
    expect(byId['gpt-4o-mini-tts']!.looksLikeSpeech, isTrue);
    // Hidden from the tabs by default; "Show all" reveals them.
    expect(byId['gpt-realtime']!.looksLikeSpeech, isFalse);
    expect(byId['grok-voice-realtime']!.looksLikeSpeech, isFalse);
  });

  test('a failed model list throws a typed error, not an empty catalog, so '
      'Browse can say what went wrong (SET-05)', () async {
    final dio = Dio()
      ..httpClientAdapter = _JsonAdapter({
        'error': {'message': 'Incorrect API key provided'},
      }, status: 401);
    await expectLater(
      OpenAiSpeechAdapter(dio: dio).listModels(
        const CloudSpeechConfig(
          baseUrl: 'https://api.example/v1',
          apiKey: 'bad',
          apiName: '',
        ),
      ),
      throwsA(
        isA<LlmError>()
            .having((e) => e.kind, 'kind', LlmErrorKind.authInvalid)
            .having((e) => e.message, 'message', contains('HTTP 401')),
      ),
    );
  });

  test('matching is case-insensitive', () {
    expect(kindOf('Vendor/Parakeet-TDT-0.6B'), ModelKind.stt);
    expect(kindOf('OpenAI/GPT-4o-Mini-TTS'), ModelKind.tts);
  });
}
