import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/image/google_image_backend.dart';
import 'package:buddy/services/image/image_backend.dart';
import 'package:buddy/services/image/openai_compatible_image_backend.dart';
import 'package:buddy/services/image/openai_image_backend.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final kind in ['openai', 'google', 'gateway']) {
    test('$kind maps transport cancellation to cancelled', () async {
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.reject(
              DioException(
                requestOptions: options,
                type: DioExceptionType.cancel,
                message: 'cancelled',
              ),
            );
          },
        ),
      );
      final ImageBackend backend = switch (kind) {
        'openai' => OpenAiImageBackend(dio: dio),
        'google' => GoogleImageBackend(dio: dio),
        _ => OpenAiCompatibleImageBackend(dio: dio),
      };

      final events = await backend
          .generate(
            const ImageRequest(modelRef: 'p/model', prompt: 'cat'),
            const ProviderCredentials(
              apiKey: 'key',
              baseUrl: 'https://example.com',
            ),
            cancelToken: CancelToken(),
          )
          .toList();

      expect(
        events.whereType<ImageGenError>().single.error.kind,
        LlmErrorKind.cancelled,
      );
    });
  }
}
