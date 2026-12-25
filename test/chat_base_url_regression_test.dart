import 'package:buddy/core/remote_endpoint.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/anthropic/anthropic_adapter.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/google/google_genai_adapter.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final kind in [
    ProviderKind.openai,
    ProviderKind.anthropic,
    ProviderKind.googleGenAI,
  ]) {
    APIClient adapter(Dio dio) => switch (kind) {
      ProviderKind.anthropic => AnthropicAdapter(dio: dio),
      ProviderKind.googleGenAI => GoogleGenAiAdapter(dio: dio),
      _ => OpenAiAdapter(dio: dio),
    };
    const request = LlmRequest(
      modelApiName: 'model',
      messages: [
        Message(role: Role.user, parts: [TextPart('hello')]),
      ],
    );

    for (final url in ['https://[bad', 'not a url', 'https://']) {
      test(
        '$kind malformed stored URL yields precise localized remedy: $url',
        () async {
          var contacted = false;
          final dio = Dio()
            ..interceptors.add(
              InterceptorsWrapper(
                onRequest: (options, handler) {
                  contacted = true;
                  handler.reject(DioException(requestOptions: options));
                },
              ),
            );
          final events = await adapter(dio)
              .streamChat(
                request,
                ProviderCredentials(apiKey: 'secret', baseUrl: url),
                cancelToken: CancelToken(),
              )
              .toList();
          expect(events, hasLength(1));
          final error = (events.single as StreamError).error;
          expect(error.kind, LlmErrorKind.badRequest);
          expect(error.providerCode, 'invalid_base_url');
          expect(contacted, isFalse);
          for (final locale in [const Locale('en'), const Locale('zh')]) {
            final l10n = lookupAppLocalizations(locale);
            expect(
              describeError(l10n, error, context: ErrorContext.chat),
              l10n.providerBaseUrlInvalid,
            );
          }
        },
      );
    }

    test(
      '$kind insecure stored URL retains its distinct security refusal',
      () async {
        var contacted = false;
        final dio = Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, handler) {
                contacted = true;
                handler.reject(DioException(requestOptions: options));
              },
            ),
          );
        await expectLater(
          adapter(dio)
              .streamChat(
                request,
                const ProviderCredentials(
                  apiKey: 'secret',
                  baseUrl: 'http://api.example.com',
                ),
                cancelToken: CancelToken(),
              )
              .toList(),
          throwsA(
            isA<EndpointSecurityException>().having(
              (error) => error.reason,
              'security reason',
              EndpointSecurityReason.insecureTransport,
            ),
          ),
        );
        expect(contacted, isFalse);
      },
    );
  }
}
