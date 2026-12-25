import 'dart:convert';

import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/credentials/provider_credentials_service.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/dio_error_body.dart';
import 'package:buddy/services/llm/google/gemini_mapper.dart';
import 'package:buddy/services/llm/google/google_genai_adapter.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Keys implements SecureKeyStore {
  @override
  Future<String?> read(String keyRef) async => 'invalid-dummy-key';
  @override
  Future<void> write(String keyRef, String secret) async {}
  @override
  Future<void> delete(String keyRef) async {}
  @override
  Future<bool> has(String keyRef) async => true;
}

class _Wire implements HttpClientAdapter {
  _Wire(this.body);
  final Object body;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromString(
    body is String ? body as String : jsonEncode(body),
    400,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );
  @override
  void close({bool force = false}) {}
}

Map<String, Object?> _body(bool invalidKey) => {
  'error': {
    'code': 400,
    'status': 'INVALID_ARGUMENT',
    'message': invalidKey
        ? 'API key not valid. Please pass a valid API key.'
        : 'Request has an invalid model name.',
    'details': [
      {
        '@type': 'type.googleapis.com/google.rpc.ErrorInfo',
        'reason': invalidKey ? 'API_KEY_INVALID' : 'MODEL_INVALID',
        'domain': 'googleapis.com',
      },
    ],
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const provider = ent.Provider(
    id: 'google',
    name: 'Gemini',
    kind: ProviderKind.googleGenAI,
    baseUrl: 'https://example.invalid',
    keyRef: 'key',
  );
  for (final invalidKey in [true, false]) {
    test('Google structured 400 maps Test Browse stream and SSE '
        '(invalid key: $invalidKey)', () async {
      final dio = Dio()..httpClientAdapter = _Wire(_body(invalidKey));
      final adapter = GoogleGenAiAdapter(dio: dio);
      final service = ProviderCredentialsService(_Keys());
      final expected = invalidKey
          ? LlmErrorKind.authInvalid
          : LlmErrorKind.badRequest;
      final errors = <LlmError>[];
      for (final result in [
        await service.probeEdit(
          adapter,
          provider,
          enteredKey: 'dummy',
          baseUrl: provider.baseUrl,
        ),
        await service.probe(adapter, provider),
      ]) {
        expect(result, isA<FailedProviderProbe>());
        errors.add((result as FailedProviderProbe).error);
      }
      try {
        await service.models(adapter, provider);
        fail('Browse must reject the HTTP error');
      } on LlmError catch (error) {
        errors.add(error);
      }
      final stream = await adapter
          .streamChat(
            const LlmRequest(modelApiName: 'model', messages: []),
            ProviderCredentials(apiKey: 'dummy', baseUrl: provider.baseUrl),
            cancelToken: CancelToken(),
          )
          .toList();
      errors.add(stream.whereType<StreamError>().single.error);
      final sse = await mapGeminiSse(
        Stream.value(jsonEncode(_body(invalidKey))),
      ).toList();
      errors.add(sse.whereType<StreamError>().single.error);
      for (final error in errors) {
        expect(error.kind, expected);
        expect(error.httpStatus, 400);
        expect(error.message, (_body(invalidKey)['error'] as Map)['message']);
        for (final language in ['en', 'zh']) {
          final l10n = await AppLocalizations.delegate.load(Locale(language));
          expect(
            describeError(l10n, error, context: ErrorContext.chat),
            invalidKey ? l10n.errorAuth : l10n.errorBadRequest,
          );
          if (invalidKey) {
            expect(
              describeError(l10n, error, context: ErrorContext.chat),
              isNot(l10n.errorBadRequest),
            );
          }
        }
      }
    });
  }

  test('Google still classifies a plain API_KEY_INVALID HTTP body', () async {
    final dio = Dio()..httpClientAdapter = _Wire('API_KEY_INVALID');
    final adapter = GoogleGenAiAdapter(dio: dio);
    final events = await adapter
        .streamChat(
          const LlmRequest(modelApiName: 'model', messages: []),
          const ProviderCredentials(
            apiKey: 'dummy',
            baseUrl: 'https://example.invalid',
          ),
          cancelToken: CancelToken(),
        )
        .toList();
    expect(
      events.whereType<StreamError>().single.error.kind,
      LlmErrorKind.authInvalid,
    );
  });

  test(
    'error extractor retains details only when explicitly requested',
    () async {
      DioException exception() => DioException(
        requestOptions: RequestOptions(),
        response: Response(
          requestOptions: RequestOptions(),
          data: ResponseBody.fromString(jsonEncode(_body(true)), 400),
          statusCode: 400,
        ),
      );
      expect(
        await extractDioErrorBody(exception()),
        'API key not valid. Please pass a valid API key.',
      );
      final raw = await extractDioErrorBody(exception(), preserveDetails: true);
      expect(
        (jsonDecode(raw)['error']['details'] as List).single['reason'],
        'API_KEY_INVALID',
      );
    },
  );
}
