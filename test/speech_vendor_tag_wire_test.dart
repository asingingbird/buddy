// SPEECH-52 line 2: Settings › Voice saves a voice provider with Buddy's own
// tag in its extra headers ({'x-voice-vendor': vendor}), which picks the
// speech adapter and endpoint. Every speech adapter spread those headers into
// its requests, so each request to the speech service (or the user's relay)
// carried a header no other client sends, marking it as this app's. The tag
// stays local; a user's own extra headers still go.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/services/speech/cloud/adapters/deepgram_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/adapters/elevenlabs_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/adapters/openai_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late HttpServer server;
  final seen = <({String path, Map<String, String> headers})>[];
  setUp(() async {
    seen.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final headers = <String, String>{};
      req.headers.forEach((k, v) => headers[k] = v.join(','));
      seen.add((path: req.uri.path, headers: headers));
      await req.drain<void>();
      req.response.statusCode = 200;
      req.response.headers.contentType = ContentType('audio', 'wav');
      req.response.add(List<int>.filled(64, 1));
      await req.response.close();
    });
  });
  tearDown(() => server.close(force: true));

  // As Settings › Voice saves the provider (cloud_speech_models_section.dart)
  // and the resolver builds its config, with one header of the user's own.
  CloudSpeechConfig configFor(String vendor) => CloudSpeechConfig(
    baseUrl: 'http://127.0.0.1:${server.port}',
    providerKind: ProviderKind.openAiCompatible,
    apiKey: 'k',
    apiName: 'model-x',
    extraHeaders: {kVoiceVendorTag: vendor, 'x-relay-key': 'mine'},
    voice: 'v',
  );

  Future<void> quietly(Future<void> Function() call) async {
    try {
      await call();
    } catch (_) {
      // Only the headers matter here, not what the stand-in server answers.
    }
  }

  for (final vendor in ['deepgram', 'openai', 'elevenlabs']) {
    test('$vendor: read aloud, the model list and the warm-up send no '
        'vendor tag, and the user\'s own header still goes', () async {
      final cfg = configFor(vendor);
      final CloudTtsAdapter adapter = switch (vendor) {
        'deepgram' => DeepgramSpeechAdapter(),
        'openai' => OpenAiSpeechAdapter(),
        _ => ElevenLabsSpeechAdapter(),
      };
      await quietly(() => adapter.synthesize('hello', cfg));
      await quietly(() => adapter.listModels(cfg));
      await quietly(() => adapter.preconnect(cfg));
      if (adapter is DeepgramSpeechAdapter) {
        await quietly(() => adapter.probeCredentials(cfg));
      }
      expect(seen, hasLength(vendor == 'deepgram' ? 4 : 3));
      for (final request in seen) {
        expect(
          request.headers.keys,
          isNot(contains(kVoiceVendorTag)),
          reason: '${request.path}: Buddy\'s own tag stays local',
        );
        expect(request.headers['x-relay-key'], 'mine', reason: request.path);
      }
    });
  }

  test('Deepgram\'s listen socket sends no vendor tag', () async {
    Map<String, String>? sent;
    final adapter = DeepgramSpeechAdapter(
      connect: (uri, headers) async {
        sent = headers;
        throw const SocketException('refused');
      },
    );
    final events = adapter.transcribe(
      const Stream<Uint8List>.empty(),
      configFor('deepgram'),
    );
    await quietly(() => events.drain<void>());
    expect(sent, isNotNull);
    expect(sent!.keys, isNot(contains(kVoiceVendorTag)));
    expect(sent!['x-relay-key'], 'mine');
    expect(sent!['Authorization'], 'Token k');
  });

  test('the tag still picks the vendor\'s own endpoint for a provider with '
      'no address', () {
    const cfg = CloudSpeechConfig(
      baseUrl: '',
      providerKind: ProviderKind.openAiCompatible,
      apiKey: 'k',
      apiName: '',
      extraHeaders: {kVoiceVendorTag: 'openai'},
    );
    expect(
      cfg.endpointOrDefault('https://api.openai.com/v1'),
      'https://api.openai.com/v1',
    );
    expect(cfg.requestHeaders, isEmpty);
  });

  test('the tag is left out whatever its case', () {
    const cfg = CloudSpeechConfig(
      baseUrl: '',
      apiKey: 'k',
      apiName: '',
      extraHeaders: {'X-Voice-Vendor': 'openai', 'x-relay-key': 'mine'},
    );
    expect(cfg.requestHeaders, {'x-relay-key': 'mine'});
  });
}
