import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/image/google_image_backend.dart';
import 'package:buddy/services/image/image_backend.dart';
import 'package:buddy/services/image/image_provider_error.dart';
import 'package:buddy/services/image/openai_compatible_image_backend.dart';
import 'package:buddy/services/image/openai_image_backend.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final provider in ['openai', 'google', 'gateway']) {
    for (final sample in [
      (
        400,
        'moderation_blocked',
        'Rejected by our safety system',
        ImageRefusalKind.moderation,
      ),
      (
        403,
        'permission_denied',
        'Your organisation must be verified',
        ImageRefusalKind.access,
      ),
      (400, 'invalid_size', 'Unsupported size', ImageRefusalKind.size),
    ]) {
      test(
        'REG107 $provider structured ${sample.$2} with credential redaction',
        () async {
          final dio = Dio()
            ..interceptors.add(
              InterceptorsWrapper(
                onRequest: (options, handler) {
                  handler.reject(
                    DioException(
                      requestOptions: options,
                      type: DioExceptionType.badResponse,
                      response: Response<Object?>(
                        requestOptions: options,
                        statusCode: sample.$1,
                        data: {
                          'error': {
                            'code': sample.$2,
                            'message':
                                '${sample.$3}; api_key=private-fixture-key',
                          },
                        },
                      ),
                    ),
                  );
                },
              ),
            );
          final ImageBackend backend = switch (provider) {
            'openai' => OpenAiImageBackend(dio: dio),
            'google' => GoogleImageBackend(dio: dio),
            _ => OpenAiCompatibleImageBackend(dio: dio),
          };
          final events = await backend
              .generate(
                const ImageRequest(modelRef: 'p/m', prompt: 'image'),
                const ProviderCredentials(
                  apiKey: 'private-fixture-key',
                  baseUrl: 'https://provider.test',
                ),
                cancelToken: CancelToken(),
              )
              .toList();
          final error = events.whereType<ImageGenError>().single.error;
          expect(error.httpStatus, sample.$1);
          expect(error.providerCode, sample.$2);
          expect(imageRefusalKind(error), sample.$4);
          expect(error.message, contains(sample.$3));
          expect(error.message, isNot(contains('private-fixture-key')));
          expect(error.message, isNot(contains('{')));
        },
      );
    }
  }
}
