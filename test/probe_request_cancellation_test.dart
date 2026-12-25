import 'dart:async';
import 'dart:io';

import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/credentials/provider_credentials_service.dart';
import 'package:buddy/services/llm/anthropic/anthropic_adapter.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/google/google_genai_adapter.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:buddy/services/speech/cloud/adapters/elevenlabs_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/adapters/openai_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

class _WaitingClient extends APIClient {
  CancelToken? received;
  @override
  ProviderKind get kind => ProviderKind.openai;
  @override
  Map<String, dynamic>? reasoningProbeRaw() => {'reasoning_effort': 'minimal'};
  @override
  Future<ProviderProbeResult> probe(
    ProviderCredentials creds, {
    CancelToken? cancelToken,
  }) async => const ProviderProbeResult(ok: true);
  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    received = cancelToken;
    await cancelToken.whenCancel;
    yield const StreamError(LlmError(LlmErrorKind.cancelled, 'cancelled'));
  }
}

class _DeferredKeys implements SecureKeyStore {
  final result = Completer<String?>();
  @override
  Future<String?> read(String keyRef) => result.future;
  @override
  Future<void> write(String keyRef, String secret) async {}
  @override
  Future<void> delete(String keyRef) async {}
  @override
  Future<bool> has(String keyRef) async => true;
}

void main() {
  for (final vendor in ['openai', 'google', 'anthropic']) {
    test('$vendor connection probe retains its typed auth failure', () async {
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) => handler.reject(
              DioException(
                requestOptions: options,
                type: DioExceptionType.badResponse,
                response: Response<dynamic>(
                  requestOptions: options,
                  statusCode: 401,
                  data: {
                    'error': {'message': 'raw credential failure'},
                  },
                ),
              ),
            ),
          ),
        );
      final APIClient client = switch (vendor) {
        'openai' => OpenAiAdapter(dio: dio),
        'google' => GoogleGenAiAdapter(dio: dio),
        _ => AnthropicAdapter(dio: dio),
      };
      final result = await client.probe(
        const ProviderCredentials(
          apiKey: 'key',
          baseUrl: 'https://example.com',
        ),
      );
      expect(result, isA<FailedProviderProbe>());
      expect(
        (result as FailedProviderProbe).error.kind,
        LlmErrorKind.authInvalid,
      );
      dio.close(force: true);
    });
  }
  const creds = ProviderCredentials(
    apiKey: 'key',
    baseUrl: 'https://example.com',
  );
  for (final target in [
    ProbeTarget.vision,
    ProbeTarget.documents,
    ProbeTarget.video,
    ProbeTarget.audio,
    ProbeTarget.tools,
    ProbeTarget.temperature,
    ProbeTarget.reasoning,
    ProbeTarget.reasoningOutput,
    ProbeTarget.maxOutput,
  ]) {
    test('$target passes the owner token to the actual request', () async {
      final client = _WaitingClient();
      final token = CancelToken();
      final run = client.probeCapabilities(
        creds,
        'model',
        only: target,
        cancelToken: token,
      );
      final failure = expectLater(run, throwsA(isA<DioException>()));
      await pumpEventQueue();
      final receivedOwner = target == ProbeTarget.reasoning
          ? client.received != null
          : identical(client.received, token);
      token.cancel();
      await pumpEventQueue();
      final cancelledByOwner = client.received?.isCancelled;
      client.received?.cancel();
      await failure.timeout(const Duration(seconds: 5));
      expect(receivedOwner, isTrue);
      expect(cancelledByOwner, isTrue);
    });
  }

  for (final vendor in ['openai', 'google']) {
    test('$vendor image probe cancels an in-flight HTTP request', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final requestArrived = Completer<void>();
      server.listen((request) {
        requestArrived.complete();
      });
      final dio = Dio();
      final APIClient client = vendor == 'openai'
          ? OpenAiAdapter(dio: dio)
          : GoogleGenAiAdapter(dio: dio);
      final token = CancelToken();
      final run = client.probeCapabilities(
        ProviderCredentials(
          apiKey: 'key',
          baseUrl: 'http://127.0.0.1:${server.port}',
        ),
        vendor == 'google' ? 'gemini-3.1-flash-image' : 'image-test',
        only: ProbeTarget.imageGen,
        cancelToken: token,
      );
      final failure = expectLater(run, throwsA(isA<DioException>()));
      await requestArrived.future.timeout(const Duration(seconds: 5));
      token.cancel();
      await failure.timeout(const Duration(seconds: 5));
      dio.close(force: true);
      await server.close(force: true);
    });
  }

  for (final vendor in [
    'openai',
    'google',
    'anthropic',
    'speech',
    'elevenlabs',
  ]) {
    test(
      '$vendor Test or Browse cancels real HTTP before headers arrive',
      () async {
        final previousHttp = HttpOverrides.current;
        HttpOverrides.global = null;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final arrived = Completer<void>();
        server.listen((request) {
          if (!arrived.isCompleted) arrived.complete();
        });
        final dio = Dio();
        final token = CancelToken();
        final base = 'http://127.0.0.1:${server.port}';
        try {
          final credentials = ProviderCredentials(apiKey: 'key', baseUrl: base);
          final Future<Object?> run;
          switch (vendor) {
            case 'speech':
              run = OpenAiSpeechAdapter(dio: dio).listModels(
                CloudSpeechConfig(baseUrl: base, apiKey: 'key', apiName: ''),
                cancelToken: token,
              );
            case 'elevenlabs':
              run = ElevenLabsSpeechAdapter(dio: dio).listModels(
                CloudSpeechConfig(baseUrl: base, apiKey: 'key', apiName: ''),
                cancelToken: token,
              );
            default:
              final APIClient client = switch (vendor) {
                'openai' => OpenAiAdapter(dio: dio),
                'google' => GoogleGenAiAdapter(dio: dio),
                _ => AnthropicAdapter(dio: dio),
              };
              run = client.probe(credentials, cancelToken: token);
          }
          final settled = run.then<Object?>(
            (result) => result,
            onError: (Object error) => error,
          );
          await arrived.future.timeout(const Duration(seconds: 5));
          token.cancel();
          final outcome = await settled.timeout(const Duration(seconds: 5));
          final error = outcome is FailedProviderProbe
              ? outcome.error
              : outcome;
          expect(
            error,
            isA<LlmError>().having(
              (e) => e.kind,
              'kind',
              LlmErrorKind.cancelled,
            ),
          );
        } finally {
          dio.close(force: true);
          await server.close(force: true);
          HttpOverrides.global = previousHttp;
        }
      },
    );
  }

  for (final action in ['test', 'browse', 'capabilities']) {
    test('Stop during $action key preparation never starts HTTP', () async {
      final keys = _DeferredKeys();
      final service = ProviderCredentialsService(keys);
      final dio = Dio();
      var requests = 0;
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            requests++;
            handler.reject(DioException(requestOptions: request));
          },
        ),
      );
      final client = OpenAiAdapter(dio: dio);
      final token = LlmCancelToken();
      const provider = ent.Provider(
        id: 'p',
        name: 'P',
        kind: ProviderKind.openai,
        baseUrl: 'https://example.test',
        keyRef: 'key',
      );
      final Future<Object?> run = switch (action) {
        'test' => service.probeEdit(
          client,
          provider,
          enteredKey: '',
          baseUrl: provider.baseUrl,
          cancelToken: token,
        ),
        'browse' => service.models(client, provider, cancelToken: token),
        _ => service.capabilities(
          client,
          provider,
          'model',
          cancelToken: token,
        ),
      };
      final failure = expectLater(run, throwsA(isA<DioException>()));
      token.cancel();
      keys.result.complete('secret');
      await failure;
      expect(requests, 0);
      dio.close(force: true);
    });
  }
}
