import 'dart:convert';
import 'dart:typed_data';

import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/image/google_image_backend.dart';
import 'package:buddy/services/image/openai_compatible_image_backend.dart';
import 'package:buddy/services/image/openai_image_backend.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

const _webp = 'UklGRh4AAABXRUJQVlA4TBEAAAAvAAAAAAfQ//73v/+BiOh/AAA=';
const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';

const _credentials = ProviderCredentials(
  apiKey: 'key',
  baseUrl: 'https://example.test',
);

Dio _responses(Map<String, dynamic> Function(RequestOptions) respond) =>
    Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.resolve(
              Response<Object?>(
                requestOptions: options,
                statusCode: 200,
                data: respond(options),
              ),
            );
          },
        ),
      );

void main() {
  test(
    'Gemini retains all images and narration when multiple parts arrive',
    () async {
      final backend = GoogleImageBackend(
        dio: _responses(
          (_) => {
            'candidates': [
              {
                'content': {
                  'parts': [
                    {'text': 'Two variations'},
                    {
                      'inlineData': {'mimeType': 'image/png', 'data': _png},
                    },
                    {
                      'inlineData': {'mimeType': 'image/webp', 'data': _webp},
                    },
                  ],
                },
              },
            ],
          },
        ),
      );

      final events = await backend
          .generate(
            const ImageRequest(modelRef: 'p/m', prompt: 'draw'),
            _credentials,
            cancelToken: CancelToken(),
          )
          .toList();

      final images = events.whereType<ImageResult>().toList();
      expect(images.map((image) => image.index), [0, 1]);
      expect(images.map((image) => image.image.bytes), [
        base64Decode(_png),
        base64Decode(_webp),
      ]);
      expect(images.map((image) => image.image.mime), [
        'image/png',
        'image/webp',
      ]);
      expect(events.whereType<ImageGenError>(), isEmpty);
      expect(images.map((image) => image.text), everyElement('Two variations'));
    },
  );

  for (final reason in ['IMAGE_SAFETY', 'NO_IMAGE']) {
    test(
      'Gemini reports a typed failure when finish reason is $reason',
      () async {
        final backend = GoogleImageBackend(
          dio: _responses(
            (_) => {
              'candidates': [
                {'finishReason': reason},
              ],
            },
          ),
        );

        final events = await backend
            .generate(
              const ImageRequest(modelRef: 'p/m', prompt: 'draw'),
              _credentials,
              cancelToken: CancelToken(),
            )
            .toList();

        expect(
          events.whereType<ImageGenError>().single.error.message,
          reason == 'NO_IMAGE' ? 'draw:no-image' : 'draw:safety',
        );
      },
    );
  }

  test(
    'gateway recovers a billed image when the Images route is empty',
    () async {
      final backend = OpenAiCompatibleImageBackend(
        dio: _responses(
          (options) => options.path.endsWith('/chat/completions')
              ? {
                  'choices': [
                    {
                      'message': {
                        'content': 'Here it is',
                        'images': [
                          {
                            'image_url': {
                              'url': 'data:image/webp;base64,$_webp',
                            },
                          },
                        ],
                      },
                    },
                  ],
                }
              : {'data': <Object?>[]},
        ),
      );

      final events = await backend
          .generate(
            const ImageRequest(
              modelRef: 'p/m',
              prompt: 'draw',
              endpoint: ImageEndpoint.images,
            ),
            _credentials,
            cancelToken: CancelToken(),
          )
          .toList();

      final image = events.whereType<ImageResult>().single;
      expect(image.image.bytes, base64Decode(_webp));
      expect(image.image.mime, 'image/webp');
      expect(image.text, 'Here it is');
      expect(events.whereType<ImageGenError>(), isEmpty);
    },
  );

  test(
    'gateway surfaces the response explanation when a request fails',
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
                    statusCode: 400,
                    data: {
                      'error': {'message': 'Unsupported size'},
                    },
                  ),
                ),
              );
            },
          ),
        );
      final backend = OpenAiCompatibleImageBackend(dio: dio);

      final events = await backend
          .generate(
            const ImageRequest(modelRef: 'p/m', prompt: 'draw'),
            _credentials,
            cancelToken: CancelToken(),
          )
          .toList();

      final error = events.whereType<ImageGenError>().single.error;
      expect(error.httpStatus, 400);
      expect(error.message, contains('Unsupported size'));
    },
  );

  for (final gateway in [true, false]) {
    test(
      'multipart keeps JPEG type and agent instruction when gateway=$gateway',
      () async {
        FormData? captured;
        final dio = _responses((options) {
          captured = options.data as FormData;
          return {
            'data': [
              {'b64_json': _webp},
            ],
          };
        });
        final request = ImageRequest(
          modelRef: 'p/m',
          prompt: 'visible',
          agentInstruction: 'saved instruction',
          endpoint: ImageEndpoint.images,
          references: [
            ReferenceImage(
              bytes: Uint8List.fromList([255, 216, 255]),
              mime: 'image/jpeg',
            ),
          ],
        );

        await (gateway
                ? OpenAiCompatibleImageBackend(
                    dio: dio,
                  ).generate(request, _credentials, cancelToken: CancelToken())
                : OpenAiImageBackend(
                    dio: dio,
                  ).generate(request, _credentials, cancelToken: CancelToken()))
            .toList();

        expect(
          captured?.files.single.value.contentType.toString(),
          'image/jpeg',
        );
        expect(
          captured?.fields.singleWhere((field) => field.key == 'prompt').value,
          'saved instruction\n\nvisible',
        );
      },
    );
  }

  test(
    'native Images preserves declared GIF outside the reference sniffer formats',
    () async {
      final gif = base64Decode(
        'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
      );
      expect(drawReferenceMime(gif), isNull);
      final backend = OpenAiImageBackend(
        dio: _responses(
          (_) => {
            'data': [
              {'b64_json': base64Encode(gif), 'media_type': 'image/gif'},
            ],
          },
        ),
      );
      final events = await backend
          .generate(
            const ImageRequest(
              modelRef: 'p/m',
              prompt: 'draw',
              endpoint: ImageEndpoint.images,
            ),
            _credentials,
            cancelToken: CancelToken(),
          )
          .toList();
      final output = events.whereType<ImageResult>().single.image;
      expect(output.bytes, gif);
      expect(output.mime, 'image/gif');
      expect(events.whereType<ImageGenError>(), isEmpty);
    },
  );

  test(
    'Gemini preserves declared GIF outside the reference sniffer formats',
    () async {
      final gif = base64Decode(
        'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
      );
      expect(drawReferenceMime(gif), isNull);
      final backend = GoogleImageBackend(
        dio: _responses(
          (_) => {
            'candidates': [
              {
                'content': {
                  'parts': [
                    {
                      'inlineData': {
                        'mimeType': 'image/gif',
                        'data': base64Encode(gif),
                      },
                    },
                  ],
                },
              },
            ],
          },
        ),
      );
      final events = await backend
          .generate(
            const ImageRequest(modelRef: 'p/m', prompt: 'draw'),
            _credentials,
            cancelToken: CancelToken(),
          )
          .toList();
      final output = events.whereType<ImageResult>().single.image;
      expect(output.bytes, gif);
      expect(output.mime, 'image/gif');
      expect(events.whereType<ImageGenError>(), isEmpty);
    },
  );

  test('reference format uses signatures rather than misleading filenames', () {
    final jpeg = Uint8List.fromList([255, 216, 255, 0]);
    final gif = Uint8List.fromList('GIF89a'.codeUnits);

    final mime = drawReferenceMime(jpeg);

    expect(mime, 'image/jpeg');
    expect(drawReferenceMime(gif), isNull);
  });
}
