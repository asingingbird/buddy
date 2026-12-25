import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/credentials/provider_credentials_service.dart';
import 'package:buddy/services/llm/anthropic/anthropic_adapter.dart';
import 'package:buddy/services/llm/api_client.dart'
    show FailedProviderProbe, buildLlmDio;
import 'package:buddy/services/llm/google/google_genai_adapter.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:buddy/services/search/search_backend.dart';
import 'package:buddy/services/speech/cloud/adapters/deepgram_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/adapters/elevenlabs_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/adapters/openai_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late HttpServer first;
  late HttpServer second;
  late String base;
  late String destination;
  late List<HttpRequest> arrivals;
  late List<HttpRequest> original;
  late int status;
  setUp(() async {
    first = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    second = await HttpServer.bind(InternetAddress('127.0.0.2'), 0);
    base = 'http://127.0.0.1:${first.port}';
    destination = 'http://127.0.0.2:${second.port}';
    status = 302;
    arrivals = [];
    original = [];
    second.listen((request) async {
      arrivals.add(request);
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        '{"data":[],"models":[],"voices":[],"results":[]}',
      );
      await request.response.close();
    });
    first.listen((request) async {
      original.add(request);
      await request.drain<void>();
      request.response.statusCode = status;
      request.response.headers.set(
        'location',
        '$destination/moved?api_key=hidden',
      );
      await request.response.close();
    });
  });
  tearDown(() async {
    await first.close(force: true);
    await second.close(force: true);
  });

  for (final kind in [
    ProviderKind.openai,
    ProviderKind.anthropic,
    ProviderKind.googleGenAI,
  ]) {
    for (final code in [301, 302, 303, 307, 308]) {
      test(
        'LLM18 $kind probe never forwards credentials on HTTP $code',
        () async {
          status = code;
          final adapter = switch (kind) {
            ProviderKind.openai => OpenAiAdapter(),
            ProviderKind.anthropic => AnthropicAdapter(),
            _ => GoogleGenAiAdapter(),
          };
          final result = await adapter.probe(
            ProviderCredentials(apiKey: 'SECRET-KEY', baseUrl: base),
          );
          expect(result.ok, isFalse);
          expect(result.message, destination);
          expect(original, hasLength(1));
          expect(arrivals, isEmpty);
        },
      );
    }
  }

  test(
    'LLM18 HTTPS to HTTP downgrade never forwards any custom key header',
    () async {
      final temp = await Directory.systemTemp.createTemp('buddy-redirect-tls-');
      addTearDown(() => temp.delete(recursive: true));
      final cert = '${temp.path}/cert.pem';
      final key = '${temp.path}/key.pem';
      final generation = await Process.run('openssl', [
        'req',
        '-x509',
        '-newkey',
        'rsa:2048',
        '-nodes',
        '-keyout',
        key,
        '-out',
        cert,
        '-days',
        '1',
        '-subj',
        '/CN=localhost',
      ]);
      expect(generation.exitCode, 0, reason: '${generation.stderr}');
      final context = SecurityContext()
        ..useCertificateChain(cert)
        ..usePrivateKey(key);
      final tls = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        context,
      );
      addTearDown(() => tls.close(force: true));
      final seen = <HttpRequest>[];
      tls.listen((request) async {
        seen.add(request);
        request.response.statusCode = 302;
        request.response.headers.set('location', '$destination/moved');
        await request.response.close();
      });
      final dio = buildLlmDio();
      addTearDown(dio.close);
      dio.httpClientAdapter = IOHttpClientAdapter(
        createHttpClient: () =>
            HttpClient()..badCertificateCallback = (_, _, _) => true,
      ); // Trust only the fixture's self-signed TLS server.
      await expectLater(
        dio.get<Object>(
          'https://127.0.0.1:${tls.port}',
          options: Options(
            headers: {
              'x-api-key': 'ANTHROPIC',
              'x-goog-api-key': 'GEMINI',
              'xi-api-key': 'ELEVEN',
              'X-Subscription-Token': 'BRAVE',
            },
          ),
        ),
        throwsA(isA<DioException>()),
      );
      expect(seen, hasLength(1));
      expect(seen.single.headers.value('x-goog-api-key'), 'GEMINI');
      expect(arrivals, isEmpty);
    },
  );

  test('LLM18 ElevenLabs speech models refuse key-bearing redirects', () async {
    await expectLater(
      ElevenLabsSpeechAdapter().listModels(
        CloudSpeechConfig(
          baseUrl: base,
          apiKey: 'SECRET-KEY',
          apiName: 'eleven_multilingual_v2',
        ),
      ),
      throwsA(
        isA<LlmError>()
            .having((e) => e.providerCode, 'code', 'endpoint_redirect')
            .having((e) => e.message, 'safe destination', destination),
      ),
    );
    expect(original, hasLength(1));
    expect(original.single.headers.value('xi-api-key'), 'SECRET-KEY');
    expect(arrivals, isEmpty);
  });

  test(
    'SET24 Deepgram Test names the refused redirect, not its HTTP status',
    () async {
      final result = await DeepgramSpeechAdapter().probeCredentials(
        CloudSpeechConfig(baseUrl: base, apiKey: 'SECRET-KEY', apiName: ''),
      );
      expect(
        result,
        isA<FailedProviderProbe>()
            .having((r) => r.error.providerCode, 'code', 'endpoint_redirect')
            .having((r) => r.error.message, 'destination', destination),
      );
      expect(original, hasLength(1));
      expect(arrivals, isEmpty);
    },
  );

  test(
    'LLM18 Brave header and Tavily POST 303 do not reach a second origin',
    () async {
      await expectLater(
        BraveSearchBackend().search(
          const SearchQuery('test'),
          apiKey: 'SECRET-KEY',
          baseUrlOverride: base,
        ),
        throwsA(
          isA<SearchException>().having(
            (e) => e.message,
            'destination',
            contains(destination),
          ),
        ),
      );
      status = 303;
      await expectLater(
        TavilySearchBackend().search(
          const SearchQuery('test'),
          apiKey: 'SECRET-KEY',
          baseUrlOverride: base,
        ),
        throwsA(isA<SearchException>()),
      );
      expect(original, hasLength(2));
      expect(
        original.first.headers.value('X-Subscription-Token'),
        'SECRET-KEY',
      );
      expect(original.last.method, 'POST');
      expect(arrivals, isEmpty);
    },
  );

  for (final code in [301, 302, 303, 307, 308]) {
    test(
      'LLM18 Deepgram dictation WebSocket HTTP $code never follows the key',
      () async {
        status = code;
        final events = await DeepgramSpeechAdapter()
            .transcribe(
              const Stream<Uint8List>.empty(),
              CloudSpeechConfig(
                baseUrl: base.replaceFirst('http:', 'ws:'),
                apiKey: 'SECRET-KEY',
                apiName: 'nova-3',
                extraHeaders: const {'x-relay-key': 'RELAY'},
              ),
            )
            .toList()
            .timeout(const Duration(seconds: 5));
        final error = events.whereType<SttError>().single;
        expect(error.permanent, isTrue);
        // Explained as a refused redirect naming where it led, as an HTTP
        // route's redirect is, not as "Something went wrong."
        final en = await AppLocalizations.delegate.load(const Locale('en'));
        expect(
          describeError(en, error.cause, context: ErrorContext.tool),
          en.endpointRedirectRefused(destination),
        );
        expect(original, hasLength(1));
        expect(
          original.single.headers.value('authorization'),
          'Token SECRET-KEY',
        );
        expect(original.single.headers.value('x-relay-key'), 'RELAY');
        expect(arrivals, isEmpty);
      },
    );
  }

  test(
    'LLM18 Deepgram dictation socket stays usable after client cleanup',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        final socket = await WebSocketTransformer.upgrade(request);
        socket.listen((message) {
          if (message is String) {
            unawaited(socket.close());
            return;
          }
          socket.add(
            jsonEncode({
              'type': 'Results',
              'is_final': true,
              'channel': {
                'alternatives': [
                  {'transcript': 'still connected'},
                ],
              },
            }),
          );
        });
      });
      final pcm = StreamController<Uint8List>();
      final events = DeepgramSpeechAdapter()
          .transcribe(
            pcm.stream,
            CloudSpeechConfig(
              baseUrl: 'ws://127.0.0.1:${server.port}',
              apiKey: 'SECRET-KEY',
              apiName: 'nova-3',
            ),
          )
          .toList();
      pcm.add(Uint8List(2));
      unawaited(pcm.close());
      // The no-redirect client closed after the handshake; frames still flow.
      final result = await events.timeout(const Duration(seconds: 5));
      expect(result.whereType<SttError>(), isEmpty);
      expect(result.whereType<SttFinal>().single.text, 'still connected');
    },
  );

  test(
    'LLM18 redirect feedback is bilingual and does not expose URL credentials',
    () async {
      final result = await AnthropicAdapter().probe(
        ProviderCredentials(apiKey: 'SECRET-KEY', baseUrl: base),
      );
      // The server's Location query includes a credential. Only its origin may be displayed.
      final error = (result as FailedProviderProbe).error;
      for (final language in ['en', 'zh']) {
        final l10n = await AppLocalizations.delegate.load(Locale(language));
        expect(
          describeError(l10n, error, context: ErrorContext.tool),
          l10n.endpointRedirectRefused(destination),
        );
        expect(
          describeError(l10n, error, context: ErrorContext.tool),
          isNot(contains('hidden')),
        );
      }
    },
  );

  for (final draft in [
    '',
    'api.openai.com',
    'https://',
    'https:',
    'https://[bad',
  ]) {
    test(
      'REG110 compatible Test and Chat name the invalid Base URL $draft',
      () async {
        final adapter = OpenAiAdapter(kind: ProviderKind.openAiCompatible);
        final credentials = ProviderCredentials(
          apiKey: 'SECRET-KEY',
          baseUrl: draft,
        );
        await expectLater(
          adapter.probe(credentials),
          throwsA(
            isA<LlmError>().having(
              (e) => e.providerCode,
              'code',
              'invalid_base_url',
            ),
          ),
        );
        final events = await adapter
            .streamChat(
              const LlmRequest(modelApiName: 'model', messages: []),
              credentials,
              cancelToken: CancelToken(),
            )
            .toList();
        final error = events.whereType<StreamError>().single.error;
        for (final language in ['en', 'zh']) {
          final l10n = await AppLocalizations.delegate.load(Locale(language));
          expect(
            describeError(l10n, error, context: ErrorContext.chat),
            l10n.providerBaseUrlInvalid,
          );
        }
        expect(original, isEmpty);
        expect(arrivals, isEmpty);
      },
    );
  }

  for (final draft in ['api.example.com', 'https://', 'https:']) {
    test(
      'SET24 speech and voice Tests name the invalid Base URL $draft',
      () async {
        final dio = Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, handler) => fail('dialled ${options.uri}'),
            ),
          );
        FlutterSecureStorage.setMockInitialValues({});
        final service = ProviderCredentialsService(KeyringSecureKeyStore());
        for (final speech in <CloudSpeechAdapter>[
          OpenAiSpeechAdapter(dio: dio),
          ElevenLabsSpeechAdapter(dio: dio),
          DeepgramSpeechAdapter(dio: dio),
        ]) {
          await expectLater(
            service.probeEdit(
              OpenAiAdapter(dio: dio),
              ent.Provider(
                id: 'p',
                name: 'Speech',
                kind: ProviderKind.openAiCompatible,
                baseUrl: draft,
                keyRef: 'p.key',
                extraHeaders: {'x-voice-vendor': speech.id},
              ),
              enteredKey: 'SECRET-KEY',
              baseUrl: draft,
              speechAdapter: speech,
            ),
            throwsA(
              isA<LlmError>().having(
                (e) => e.providerCode,
                'code',
                'invalid_base_url',
              ),
            ),
          );
        }
      },
    );
  }
}
