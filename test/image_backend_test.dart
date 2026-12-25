import 'dart:convert';
import 'dart:typed_data';

import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/image/google_image_backend.dart';
import 'package:buddy/services/image/openai_compatible_image_backend.dart';
import 'package:buddy/services/image/openai_image_backend.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

const _creds = ProviderCredentials(
  apiKey: 'k',
  baseUrl: 'https://gateway.example.com',
);

// A 1x1 PNG, base64 — the value backends decode and we assert round-trips.
const _png1x1 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';

Dio _dioJson(int status, Map<String, dynamic> body) {
  final dio = Dio();
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (o, h) {
        if (status >= 200 && status < 300) {
          h.resolve(
            Response<dynamic>(
              requestOptions: o,
              statusCode: status,
              data: body,
            ),
          );
        } else {
          h.reject(
            DioException(
              requestOptions: o,
              response: Response<dynamic>(
                requestOptions: o,
                statusCode: status,
                data: jsonEncode(body),
              ),
              type: DioExceptionType.badResponse,
            ),
          );
        }
      },
    ),
  );
  return dio;
}

/// Answers each request from [reply], keyed by the request path, so a test can
/// give the Images route and chat/completions different responses. Throwing
/// inside [reply] simulates the call failing outright.
Dio _dioByPath(Map<String, dynamic> Function(String path) reply) {
  final dio = Dio();
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (o, h) {
        try {
          h.resolve(
            Response<dynamic>(
              requestOptions: o,
              statusCode: 200,
              data: reply(o.path),
            ),
          );
        } catch (e) {
          h.reject(DioException(requestOptions: o, error: e));
        }
      },
    ),
  );
  return dio;
}

/// Captures the outgoing request body (JSON only) and stops the call.
class _Capture extends Interceptor {
  Map<String, dynamic>? body;
  String? path;
  @override
  void onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    path = options.path;
    final d = options.data;
    if (d is String) body = jsonDecode(d) as Map<String, dynamic>;
    if (d is Stream<List<int>>) {
      final bytes = await d.fold<List<int>>(
        [],
        (buffer, chunk) => buffer..addAll(chunk),
      );
      body = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    }
    handler.reject(DioException(requestOptions: options, message: 'stop'));
  }
}

Future<List<ImageGenEvent>> _drain(Stream<ImageGenEvent> s) => s.toList();

ImageRequest _gemini({
  List<ReferenceImage> refs = const [],
  String prompt = 'a red circle',
}) => ImageRequest(
  modelRef: 'p/gateway/google/gemini-3-pro-image-preview',
  prompt: prompt,
  endpoint: ImageEndpoint.images,
  paramStyle: ImageParamStyle.imageConfig,
  aspectRatio: '16:9',
  imageSize: '2K',
  references: refs,
);

ImageRequest _gptImage({
  List<ReferenceImage> refs = const [],
  String prompt = 'a red circle',
  int n = 1,
}) => ImageRequest(
  modelRef: 'p/openai/openai/gpt-image-2',
  prompt: prompt,
  endpoint: ImageEndpoint.images,
  paramStyle: ImageParamStyle.size,
  size: '1024x1024',
  n: n,
  references: refs,
);

void main() {
  group('OpenAiCompatibleImageBackend (unified Images endpoints)', () {
    test('decodes data[].b64_json => ImageResult', () async {
      final b = OpenAiCompatibleImageBackend(
        dio: _dioJson(200, {
          'data': [
            {'b64_json': _png1x1},
          ],
        }),
      );
      final events = await _drain(
        b.generate(_gemini(), _creds, cancelToken: CancelToken()),
      );
      final result = events.whereType<ImageResult>().single;
      expect(result.index, 0);
      expect(result.image.bytes, isNotEmpty);
      expect(events.last, isA<ImageGenDone>());
    });

    test(
      'gpt-image (size style) POSTs /images/generations with size',
      () async {
        final cap = _Capture();
        final b = OpenAiCompatibleImageBackend(
          dio: Dio()..interceptors.add(cap),
        );
        await _drain(
          b.generate(_gptImage(), _creds, cancelToken: CancelToken()),
        );
        expect(cap.path, contains('/images/generations'));
        expect(cap.path, isNot(contains('chat/completions')));
        expect(cap.body!['model'], 'openai/openai/gpt-image-2');
        expect(cap.body!['size'], '1024x1024');
        expect(cap.body!.containsKey('imageConfig'), isFalse);
        expect(cap.body!.containsKey('modalities'), isFalse);
      },
    );

    test(
      'gemini (imageConfig style) POSTs /images/generations with imageConfig',
      () async {
        final cap = _Capture();
        final b = OpenAiCompatibleImageBackend(
          dio: Dio()..interceptors.add(cap),
        );
        await _drain(b.generate(_gemini(), _creds, cancelToken: CancelToken()));
        expect(cap.path, contains('/images/generations'));
        expect(cap.path, isNot(contains('chat/completions')));
        expect(cap.body!['imageConfig'], {
          'aspectRatio': '16:9',
          'imageSize': '2K',
        });
        expect(cap.body!.containsKey('size'), isFalse);
        expect(cap.body!.containsKey('modalities'), isFalse);
      },
    );

    test('gpt-image native n=2 passes n through (single request)', () async {
      final cap = _Capture();
      final b = OpenAiCompatibleImageBackend(dio: Dio()..interceptors.add(cap));
      await _drain(
        b.generate(_gptImage(n: 2), _creds, cancelToken: CancelToken()),
      );
      expect(cap.body!['n'], 2);
    });

    test('references route to /images/edits (multipart)', () async {
      final cap = _Capture();
      final b = OpenAiCompatibleImageBackend(dio: Dio()..interceptors.add(cap));
      await _drain(
        b.generate(
          _gptImage(
            refs: [
              ReferenceImage(bytes: Uint8List.fromList([1]), mime: 'image/png'),
            ],
          ),
          _creds,
          cancelToken: CancelToken(),
        ),
      );
      expect(cap.path, contains('/images/edits'));
    });

    test('401 => authInvalid error', () async {
      final b = OpenAiCompatibleImageBackend(
        dio: _dioJson(401, {
          'error': {'message': 'bad key'},
        }),
      );
      final events = await _drain(
        b.generate(_gemini(), _creds, cancelToken: CancelToken()),
      );
      expect(
        events.whereType<ImageGenError>().single.error.kind,
        LlmErrorKind.authInvalid,
      );
    });

    group('the model answered in text instead of drawing', () {
      // Verified against the live gateway: asking a question rather than
      // requesting an edit ("translate this image to chinese", "what colors are
      // in this image?") makes Gemini answer in TEXT. The Images route DISCARDS
      // that answer — the body carries only `created` and a zeroed `usage` — so
      // the backend re-asks on chat/completions to recover what was said.
      final emptyImages = {
        'created': 1786075919,
        'data': <dynamic>[],
        'usage': {'total_tokens': 0, 'output_tokens': 0},
      };

      test(
        'shows the recovered reply under a "No image generated" hint',
        () async {
          var chatCalls = 0;
          final dio = _dioByPath((path) {
            if (path.contains('chat/completions')) {
              chatCalls++;
              return {
                'choices': [
                  {
                    'message': {'content': 'The sign reads 你好.'},
                  },
                ],
              };
            }
            return emptyImages;
          });
          final b = OpenAiCompatibleImageBackend(dio: dio);

          final events = await _drain(
            b.generate(_gemini(), _creds, cancelToken: CancelToken()),
          );

          final err = events.whereType<ImageGenError>().single.error;
          expect(err.kind, LlmErrorKind.badRequest);
          expect(err.message, startsWith('draw:text:'));
          expect(
            err.message,
            contains('The sign reads 你好.'),
            reason: 'the reply the user never saw is the whole point',
          );
          expect(chatCalls, 1);
        },
      );

      test(
        'falls back to the localized no-image marker when nothing can be recovered',
        () async {
          final b = OpenAiCompatibleImageBackend(
            dio: _dioByPath(
              (path) => path.contains('chat/completions')
                  ? {'choices': <dynamic>[]}
                  : emptyImages,
            ),
          );

          final events = await _drain(
            b.generate(_gemini(), _creds, cancelToken: CancelToken()),
          );

          final err = events.whereType<ImageGenError>().single.error;
          expect(err.message, 'draw:no-image');
        },
      );

      test('4 variations share ONE recovery, not four', () async {
        // Gemini rejects n>1, so ImageService fans a 4-variation request out
        // into four parallel calls — all four fail together on a text-answering
        // prompt. Without sharing, the user's one mistake would cost four extra
        // chat requests.
        var chatCalls = 0;
        final b = OpenAiCompatibleImageBackend(
          dio: _dioByPath((path) {
            if (path.contains('chat/completions')) {
              chatCalls++;
              return {
                'choices': [
                  {
                    'message': {'content': 'a reply'},
                  },
                ],
              };
            }
            return emptyImages;
          }),
        );

        // The fan-out: four concurrent single-image calls, same prompt.
        await Future.wait([
          for (var i = 0; i < 4; i++)
            _drain(b.generate(_gemini(), _creds, cancelToken: CancelToken())),
        ]);

        expect(
          chatCalls,
          1,
          reason: 'one shared recovery for the whole fan-out',
        );
      });

      test(
        'a failing recovery never replaces one error with a worse one',
        () async {
          final b = OpenAiCompatibleImageBackend(
            dio: _dioByPath((path) {
              if (path.contains('chat/completions')) throw StateError('boom');
              return emptyImages;
            }),
          );

          final events = await _drain(
            b.generate(_gemini(), _creds, cancelToken: CancelToken()),
          );

          expect(
            events.whereType<ImageGenError>().single.error.message,
            'draw:no-image',
          );
          expect(events.last, isA<ImageGenDone>());
        },
      );
    });
  });

  group('OpenAiImageBackend (native Images API)', () {
    test('decodes data[].b64_json into one ImageResult per entry', () async {
      final b = OpenAiImageBackend(
        dio: _dioJson(200, {
          'data': [
            {'b64_json': _png1x1},
            {'b64_json': _png1x1},
          ],
        }),
      );
      final req = ImageRequest(
        modelRef: 'p/gpt-image-1',
        prompt: 'cat',
        n: 2,
        size: '1024x1024',
      );
      final results = (await _drain(
        b.generate(req, _creds, cancelToken: CancelToken()),
      )).whereType<ImageResult>().toList();
      expect(results.length, 2);
      expect(results[0].index, 0);
      expect(results[1].index, 1);
    });

    test(
      'generation body has model/prompt/size/n; output_format png',
      () async {
        final cap = _Capture();
        final b = OpenAiImageBackend(dio: Dio()..interceptors.add(cap));
        final req = ImageRequest(
          modelRef: 'p/gpt-image-1',
          prompt: 'cat',
          n: 2,
          size: '1024x1024',
          quality: ImageQuality.high,
        );
        await _drain(b.generate(req, _creds, cancelToken: CancelToken()));
        expect(cap.path, contains('/images/generations'));
        expect(cap.body!['model'], 'gpt-image-1');
        expect(cap.body!['prompt'], 'cat');
        expect(cap.body!['n'], 2);
        expect(cap.body!['size'], '1024x1024');
        expect(cap.body!['quality'], 'high');
        expect(cap.body!['output_format'], 'png');
      },
    );

    test('with references routes to /images/edits (multipart)', () async {
      final cap = _Capture();
      final b = OpenAiImageBackend(dio: Dio()..interceptors.add(cap));
      final req = ImageRequest(
        modelRef: 'p/gpt-image-1',
        prompt: 'make it blue',
        references: [
          ReferenceImage(bytes: Uint8List.fromList([1]), mime: 'image/png'),
        ],
      );
      await _drain(b.generate(req, _creds, cancelToken: CancelToken()));
      expect(cap.path, contains('/images/edits'));
    });
  });

  group('GoogleImageBackend (native generateContent)', () {
    test('decodes candidate parts[].inlineData', () async {
      final b = GoogleImageBackend(
        dio: _dioJson(200, {
          'candidates': [
            {
              'content': {
                'parts': [
                  {
                    'inlineData': {'mimeType': 'image/png', 'data': _png1x1},
                  },
                ],
              },
            },
          ],
        }),
      );
      final req = ImageRequest(
        modelRef: 'p/gemini-2.5-flash-image',
        prompt: 'dog',
        aspectRatio: '1:1',
      );
      final result = (await _drain(
        b.generate(req, _creds, cancelToken: CancelToken()),
      )).whereType<ImageResult>().single;
      expect(result.image.bytes, isNotEmpty);
      expect(result.image.mime, 'image/png');
    });

    test(
      'Nano Banana emits only final images and byte-sniffs their MIME',
      () async {
        final backend = GoogleImageBackend(
          dio: _dioJson(200, {
            'candidates': [
              {
                'content': {
                  'parts': [
                    {'text': 'private draft', 'thought': true},
                    {
                      'inlineData': {'data': _png1x1, 'mimeType': 'image/png'},
                      'thought': true,
                    },
                    {'text': 'Finished image'},
                    {
                      'inlineData': {'data': _png1x1, 'mimeType': 'image/jpeg'},
                      'thoughtSignature': 'signed-final',
                    },
                  ],
                },
              },
            ],
          }),
        );
        final events = await backend
            .generate(
              _gemini().copyWith(modelRef: 'p/gemini-nano-banana-2.1'),
              _creds,
              cancelToken: CancelToken(),
            )
            .toList();
        final result = events.whereType<ImageResult>().single;
        expect(result.index, 0);
        expect(result.text, 'Finished image');
        expect(result.image.mime, 'image/png');
        expect(result.image.bytes, base64Decode(_png1x1));
        expect(events.whereType<ImageGenError>(), isEmpty);
      },
    );

    test('body sets responseModalities IMAGE + imageConfig', () async {
      final cap = _Capture();
      final b = GoogleImageBackend(dio: Dio()..interceptors.add(cap));
      final req = ImageRequest(
        modelRef: 'p/gemini-2.5-flash-image',
        prompt: 'dog',
        aspectRatio: '4:3',
        imageSize: '1K',
      );
      await _drain(b.generate(req, _creds, cancelToken: CancelToken()));
      expect(cap.path, contains(':generateContent'));
      final gc = cap.body!['generationConfig'] as Map<String, dynamic>;
      expect(gc['responseModalities'], contains('IMAGE'));
      expect(gc['imageConfig'], {'aspectRatio': '4:3', 'imageSize': '1K'});
    });

    test('no image => error', () async {
      final b = GoogleImageBackend(
        dio: _dioJson(200, {
          'candidates': [
            {
              'content': {
                'parts': [
                  {'text': 'cannot'},
                ],
              },
            },
          ],
        }),
      );
      final req = ImageRequest(
        modelRef: 'p/gemini-2.5-flash-image',
        prompt: 'x',
      );
      final events = await _drain(
        b.generate(req, _creds, cancelToken: CancelToken()),
      );
      expect(
        events.whereType<ImageGenError>().single.error.message,
        contains('cannot'),
      );
    });
  });
}
