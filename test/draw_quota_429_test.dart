// DRAW-50 line 1, the owner's DRAW-50.1 A (2026-11-30): a 429 that says the
// provider's balance or quota is used up (OpenAI's `insufficient_quota` and
// billing codes, Kimi's `exceeded_current_quota_error`) reads on a Draw card
// as Chat reads it (LLM-42), “This provider's usage limit or quota is used
// up. …”, not “Too many requests. Wait a moment and try again.”; any other
// 429 keeps the wait. Real image backends over a fake that answers 429.
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/image/image_backend.dart';
import 'package:buddy/services/image/openai_compatible_image_backend.dart';
import 'package:buddy/services/image/openai_image_backend.dart';
import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

Dio _answering429(Map<String, Object?> body) => Dio()
  ..interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) => handler.reject(
        DioException(
          requestOptions: options,
          type: DioExceptionType.badResponse,
          response: Response<Object?>(
            requestOptions: options,
            statusCode: 429,
            data: body,
          ),
        ),
      ),
    ),
  );

Future<LlmError> _refused(String backend, Map<String, Object?> body) async {
  final ImageBackend images = backend == 'OpenAI'
      ? OpenAiImageBackend(dio: _answering429(body))
      : OpenAiCompatibleImageBackend(dio: _answering429(body));
  final events = await images
      .generate(
        const ImageRequest(
          modelRef: 'p/gpt-image-2',
          prompt: 'a cat',
          endpoint: ImageEndpoint.images,
          paramStyle: ImageParamStyle.size,
        ),
        const ProviderCredentials(
          apiKey: 'k',
          baseUrl: 'https://provider.test',
        ),
        cancelToken: CancelToken(),
      )
      .toList();
  return events.whereType<ImageGenError>().single.error;
}

Map<String, Object?> _error(Map<String, Object?> fields) => {'error': fields};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final usedUp = {
    // OpenAI's documented billing 429 (its error-codes guide).
    'insufficient_quota': _error({
      'message':
          'You exceeded your current quota, please check your plan and '
          'billing details.',
      'type': 'insufficient_quota',
      'code': 'insufficient_quota',
    }),
    'a billing code': _error({
      'message': 'Your organization has reached its spend limit.',
      'type': 'invalid_request_error',
      'code': 'organization_spend_limit_exceeded',
    }),
    // Kimi's empty balance or token quota (LLM-47 line 2).
    'exceeded_current_quota_error': _error({
      'message':
          'Your account is suspended, please check your plan and billing '
          'details',
      'type': 'exceeded_current_quota_error',
    }),
  };
  final throttled = _error({
    'message': 'Rate limit reached for images per minute.',
    'type': 'requests',
    'code': 'rate_limit_exceeded',
  });

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    for (final backend in ['OpenAI', 'OpenAI-compatible']) {
      for (final MapEntry(key: name, value: body) in usedUp.entries) {
        test('(${locale.languageCode}) $backend: a 429 $name reads as a '
            'used-up quota', () async {
          final error = await _refused(backend, body);
          expect(error.kind, LlmErrorKind.quotaExceeded);
          expect(error.httpStatus, 429);
          expect(
            drawFailureLabel(l10n, DrawBackendFailure(error)),
            l10n.errorQuota,
          );
        });
      }
      test('(${locale.languageCode}) $backend: any other 429 still says to '
          'wait', () async {
        final error = await _refused(backend, throttled);
        expect(error.kind, LlmErrorKind.rateLimited);
        expect(
          drawFailureLabel(l10n, DrawBackendFailure(error)),
          l10n.errorRateLimit,
        );
      });
    }
  }
}
