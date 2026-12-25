import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/image/google_image_backend.dart';
import 'package:buddy/services/image/image_backend.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/openai_compatible_image_backend.dart';
import 'package:buddy/services/image/openai_image_backend.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:buddy/ui/image_picking.dart';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Keys extends Fake implements SecureKeyStore {
  @override
  Future<String?> read(String keyRef) async => 'test-key';
}

class _FailingSaveStore extends AttachmentStore {
  _FailingSaveStore(super.db);
  @override
  Future<String> save({
    required Uint8List bytes,
    required String mime,
    int? width,
    int? height,
  }) async => throw StateError('private disk path');
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Picker extends ImagePickerPlatform {
  _Picker(this.file);
  final XFile file;
  @override
  Future<List<XFile>> getMultiImageWithOptions({
    MultiImagePickerOptions options = const MultiImagePickerOptions(),
  }) async => [file];
  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async => file;
}

Future<Map<String, dynamic>> _body(Object? data) async {
  if (data is Stream<List<int>>) {
    data = utf8.decode(await data.fold<List<int>>([], (a, b) => a..addAll(b)));
  }
  return data is String
      ? jsonDecode(data) as Map<String, dynamic>
      : data as Map<String, dynamic>;
}

const _creds = ProviderCredentials(
  apiKey: 'key',
  baseUrl: 'https://fake.invalid',
);
final _jpeg = Uint8List.fromList(img.encodeJpg(img.Image(width: 2, height: 2)));
final _webp = base64Decode(
  'UklGRh4AAABXRUJQVlA4TBEAAAAvAAAAAAfQ//73v/+BiOh/AAA=',
);

class _RealHttp extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late ProviderRepo repo;
  late AttachmentStore store;
  late Directory root;
  late PathProviderPlatform oldPaths;
  setUp(() async {
    oldPaths = PathProviderPlatform.instance;
    root = await Directory.systemTemp.createTemp('fx-draw-image-');
    PathProviderPlatform.instance = _Paths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    repo = ProviderRepo(db);
    store = AttachmentStore(db);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'Fake',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://fake.invalid',
        keyRef: 'key',
      ),
    );
  });
  tearDown(() async {
    await db.close();
    await root.delete(recursive: true);
    PathProviderPlatform.instance = oldPaths;
  });

  Future<void> model(String apiName, ent.ModelCapabilities caps) =>
      repo.upsertModel(
        ent.Model(
          id: 'm',
          providerId: 'p',
          apiName: apiName,
          displayName: apiName,
          caps: caps,
        ),
      );
  ImageService images(Dio dio) => ImageService(
    backends: {
      ProviderKind.openAiCompatible: OpenAiCompatibleImageBackend(dio: dio),
    },
    providers: repo,
    keys: _Keys(),
    attachments: store,
  );

  test(
    'REG-121.7 generated-image save failure retains a localized marker',
    () async {
      await model('gpt-image-1', const ent.ModelCapabilities(imageGen: true));
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (o, h) {
              h.resolve(
                Response(
                  requestOptions: o,
                  data: {
                    'data': [
                      {'b64_json': base64Encode(_jpeg)},
                    ],
                  },
                ),
              );
            },
          ),
        );
      final service = ImageService(
        backends: {
          ProviderKind.openAiCompatible: OpenAiCompatibleImageBackend(dio: dio),
        },
        providers: repo,
        keys: _Keys(),
        attachments: _FailingSaveStore(db),
      );
      final events = await service
          .generate(const ImageRequest(modelRef: 'p/m', prompt: 'cat'))
          .toList();
      expect(
        events.whereType<ImageServiceError>().single.error.message,
        'draw:image-save',
      );
    },
  );

  for (final kind in [ProviderKind.openai, ProviderKind.openAiCompatible]) {
    test(
      '$kind Images batch retains candidate positions after malformed middle',
      () async {
        final dio = Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (o, h) {
                h.resolve(
                  Response(
                    requestOptions: o,
                    data: {
                      'data': [
                        {'b64_json': base64Encode(_jpeg)},
                        {'b64_json': 'not base64!'},
                        {'b64_json': base64Encode(_jpeg)},
                      ],
                    },
                  ),
                );
              },
            ),
          );
        final ImageBackend backend = kind == ProviderKind.openai
            ? OpenAiImageBackend(dio: dio)
            : OpenAiCompatibleImageBackend(dio: dio);
        final events = await backend
            .generate(
              const ImageRequest(
                modelRef: 'p/m',
                prompt: 'draw',
                n: 3,
                endpoint: ImageEndpoint.images,
              ),
              _creds,
              cancelToken: CancelToken(),
            )
            .toList();
        expect(events.whereType<ImageResult>().map((e) => e.index), [0, 2]);
        expect(events.whereType<ImageGenError>().single.index, 1);
        expect(events.whereType<ImageGenDone>(), hasLength(1));
      },
    );
  }

  test(
    'all image upload routes scale the text deadline to the original payload',
    () async {
      final reference = ReferenceImage(
        bytes: Uint8List(20 * 1024 * 1024),
        mime: 'image/jpeg',
      );
      for (final route in ['openai', 'compatible', 'chat', 'google']) {
        Duration? timeout;
        final dio = Dio(BaseOptions(sendTimeout: const Duration(seconds: 60)))
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (o, h) {
                timeout = o.sendTimeout;
                h.resolve(
                  Response(
                    requestOptions: o,
                    data: {
                      'data': [
                        {'b64_json': base64Encode(_jpeg)},
                      ],
                      'choices': <Object?>[],
                      'candidates': <Object?>[],
                    },
                  ),
                );
              },
            ),
          );
        final ImageBackend backend = route == 'openai'
            ? OpenAiImageBackend(dio: dio)
            : route == 'google'
            ? GoogleImageBackend(dio: dio)
            : OpenAiCompatibleImageBackend(dio: dio);
        final request = ImageRequest(
          modelRef: 'p/m',
          prompt: 'draw',
          references: [reference],
          endpoint: route == 'chat' ? ImageEndpoint.chat : ImageEndpoint.images,
        );
        await backend
            .generate(request, _creds, cancelToken: CancelToken())
            .toList();
        expect(timeout, imageUploadTimeout(request));
        expect(timeout!.inSeconds, greaterThan(60));
      }
    },
  );

  test(
    'native image upload proceeds on a throttled socket beyond a text deadline',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final serving = server.first.then((request) async {
        await for (final _ in request) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'data': [
              {'b64_json': base64Encode(_jpeg)},
            ],
          }),
        );
        await request.response.close();
      });
      final dio = Dio(
        BaseOptions(sendTimeout: const Duration(microseconds: 1)),
      );
      try {
        final backend = OpenAiImageBackend(dio: dio);
        final events = await HttpOverrides.runWithHttpOverrides(
          () => backend
              .generate(
                ImageRequest(
                  modelRef: 'p/m',
                  prompt: List.filled(2 * 1024 * 1024, 'x').join(),
                ),
                ProviderCredentials(
                  apiKey: 'key',
                  baseUrl: 'http://127.0.0.1:${server.port}',
                ),
                cancelToken: CancelToken(),
              )
              .toList(),
          _RealHttp(),
        );
        expect(events.whereType<ImageResult>(), hasLength(1));
        expect(events.whereType<ImageGenError>(), isEmpty);
        await serving;
      } finally {
        dio.close(force: true);
        await server.close(force: true);
      }
    },
  );
  for (final entry in <String, List<String>>{
    'gemini-2.5-flash-image': [],
    'gemini-3.1-flash-lite-image': ['1K'],
    'gemini-3-pro-image-preview': ['1K', '2K', '4K'],
    'gemini-3.1-flash-image-preview': ['1K', '2K', '4K'],
    'gemini-future-image': [],
  }.entries) {
    test(
      'new and legacy ${entry.key} advertise only supported tiers',
      () async {
        expect(
          ent.ModelCapabilities.infer(entry.key).imageResolutions,
          entry.value,
        );
        await model(entry.key, const ent.ModelCapabilities(imageGen: true));
        final caps = await images(Dio()).capabilitiesFor('p/m');
        expect(caps!.imageSizes, entry.value);
      },
    );
  }

  test(
    'legacy size backfill preserves deliberate resolution override and chat route',
    () async {
      await model(
        'gemini-2.5-flash-image',
        const ent.ModelCapabilities(
          imageGen: true,
          imageEndpoint: ImageEndpoint.chat,
          imageResolutions: ['custom'],
        ),
      );
      final paths = <String>[];
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (o, h) {
              paths.add(o.path);
              h.resolve(
                Response(requestOptions: o, data: {'choices': <Object?>[]}),
              );
            },
          ),
        );
      expect((await images(dio).capabilitiesFor('p/m'))!.imageSizes, [
        'custom',
      ]);
      await images(
        dio,
      ).generate(const ImageRequest(modelRef: 'p/m', prompt: 'draw')).toList();
      expect(paths.single, endsWith('/chat/completions'));
    },
  );

  for (final kind in [ProviderKind.openAiCompatible, ProviderKind.openai]) {
    for (final apiName in ['gpt-image-1', 'dall-e-3']) {
      test(
        'r4 legacy $kind $apiName preserves Images fallback through repository and copyWith',
        () async {
          await repo.upsertProvider(
            ent.Provider(
              id: 'p',
              name: 'Legacy',
              kind: kind,
              baseUrl: 'https://fake.invalid',
              keyRef: 'key',
            ),
          );
          await db
              .into(db.models)
              .insert(
                ModelsCompanion.insert(
                  id: 'm',
                  providerId: 'p',
                  apiName: apiName,
                  displayName: 'Legacy',
                  capabilities: Value(
                    jsonEncode({'imageGen': true, 'imageEdit': true}),
                  ),
                ),
              );
          final loaded = (await repo.modelsFor('p')).single;
          await model(apiName, loaded.caps.copyWith(acceptsTemperature: false));
          final paths = <String>[];
          final dio = Dio()
            ..interceptors.add(
              InterceptorsWrapper(
                onRequest: (o, h) {
                  paths.add(o.path);
                  h.resolve(
                    Response(
                      requestOptions: o,
                      data: {
                        'data': [
                          {'b64_json': base64Encode(_jpeg)},
                        ],
                      },
                    ),
                  );
                },
              ),
            );
          final service = ImageService(
            backends: {
              kind: kind == ProviderKind.openai
                  ? OpenAiImageBackend(dio: dio)
                  : OpenAiCompatibleImageBackend(dio: dio),
            },
            providers: repo,
            keys: _Keys(),
            attachments: store,
          );
          final events = await service
              .generate(const ImageRequest(modelRef: 'p/m', prompt: 'draw'))
              .toList();
          expect(paths.single, endsWith('/images/generations'));
          expect(events.whereType<ImageSaved>(), hasLength(1));
          final caps = (await service.capabilitiesFor('p/m'))!;
          expect(caps.sizes, contains('1024x1024'));
          if (apiName == 'gpt-image-1') {
            expect(caps.supportsMask, isTrue);
            expect(caps.qualities, contains(ImageQuality.high));
          }
          expect(
            (await repo.modelsFor(
              'p',
            )).single.caps.toJson().containsKey('imageEndpoint'),
            isFalse,
          );
        },
      );
    }
  }

  for (final shape in [
    'choices',
    'choices-no-params',
    'choices-with-malformed',
    'images',
    'content',
  ]) {
    test('r4 native chat batch saves every candidate from $shape', () async {
      await model(
        'gemini-3-pro-image',
        ent.ModelCapabilities(
          imageGen: true,
          imageEndpoint: ImageEndpoint.chat,
          imageAspectRatios: shape == 'choices-no-params'
              ? const []
              : const ['1:1'],
          imageNativeBatch: true,
        ),
      );
      final second = Uint8List.fromList(
        img.encodeJpg(img.Image(width: 3, height: 2)),
      );
      Map<String, dynamic> image(Uint8List bytes) => {
        'image_url': {'url': 'data:image/jpeg;base64,${base64Encode(bytes)}'},
      };
      final choices = shape.startsWith('choices')
          ? [
              {
                'message': {
                  'content': 'one',
                  'images': [image(_jpeg)],
                },
              },
              if (shape == 'choices-with-malformed')
                {
                  'message': {
                    'images': [
                      {
                        'image_url': {'url': 'data:image/png;base64,AQI='},
                      },
                    ],
                  },
                },
              {
                'message': {
                  'content': 'two',
                  'images': [image(second)],
                },
              },
            ]
          : [
              {
                'message': shape == 'images'
                    ? {
                        'content': 'both',
                        'images': [image(_jpeg), image(second)],
                      }
                    : {
                        'content': [
                          {'type': 'text', 'text': 'both'},
                          {'type': 'image_url', ...image(_jpeg)},
                          {'type': 'image_url', ...image(second)},
                        ],
                      },
              },
            ];
      var calls = 0;
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (o, h) async {
              calls++;
              expect(o.path, endsWith('/chat/completions'));
              expect((await _body(o.data))['n'], 2);
              h.resolve(
                Response(requestOptions: o, data: {'choices': choices}),
              );
            },
          ),
        );
      final events = await images(dio)
          .generate(const ImageRequest(modelRef: 'p/m', prompt: 'draw', n: 2))
          .toList();
      final saved = events
          .whereType<ImageSaved>()
          .map((event) => event.image)
          .toList();
      expect(calls, 1);
      expect(saved, hasLength(2));
      expect(saved.map((image) => image.index), [0, 1]);
      expect(
        saved.map((image) => image.text),
        shape.startsWith('choices') ? ['one', 'two'] : ['both', 'both'],
      );
      expect(await store.bytesOf(saved[0].fileId), _jpeg);
      expect(await store.bytesOf(saved[1].fileId), second);
      expect(await db.select(db.attachments).get(), hasLength(2));
      if (shape == 'choices-with-malformed') {
        expect(
          events.whereType<ImageServiceError>().single.error.message,
          'draw:output-unreadable',
        );
      } else {
        expect(events.whereType<ImageServiceError>(), isEmpty);
      }
      expect(events.whereType<ImageServiceDone>(), hasLength(1));
      expect(events.last, isA<ImageServiceDone>());
    });
  }

  for (final edit in [false, true]) {
    test(
      'chat-only gateway receives configured initial ${edit ? 'edit' : 'generation'}',
      () async {
        final paths = <String>[];
        Map<String, dynamic>? body;
        final dio = Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (o, h) async {
                paths.add(o.path);
                if (!o.path.endsWith('/chat/completions')) {
                  h.reject(
                    DioException(
                      requestOptions: o,
                      type: DioExceptionType.badResponse,
                      response: Response(requestOptions: o, statusCode: 404),
                    ),
                  );
                  return;
                }
                body = await _body(o.data);
                h.resolve(
                  Response(
                    requestOptions: o,
                    data: {
                      'choices': [
                        {
                          'message': {
                            'content': 'Here is the image',
                            'images': [
                              {
                                'image_url': {
                                  'url':
                                      'data:image/jpeg;base64,${base64Encode(_jpeg)}',
                                },
                              },
                            ],
                          },
                        },
                      ],
                    },
                  ),
                );
              },
            ),
          );
        final events = await OpenAiCompatibleImageBackend(dio: dio)
            .generate(
              ImageRequest(
                modelRef: 'p/google/gemini-image',
                prompt: 'draw',
                agentInstruction: 'Paint carefully',
                endpoint: ImageEndpoint.chat,
                aspectRatio: '16:9',
                imageSize: '1K',
                references: edit
                    ? [ReferenceImage(bytes: _jpeg, mime: 'image/jpeg')]
                    : [],
              ),
              _creds,
              cancelToken: CancelToken(),
            )
            .toList();
        expect(paths, hasLength(1));
        expect(body!['model'], 'google/gemini-image');
        expect(body!['modalities'], ['image', 'text']);
        expect(body!['image_config'], {
          'aspect_ratio': '16:9',
          'image_size': '1K',
        });
        final content = (body!['messages'] as List).single['content'] as List;
        expect(content.first['text'], 'Paint carefully\n\ndraw');
        if (edit) {
          expect(
            content.last['image_url']['url'],
            startsWith('data:image/jpeg;base64,'),
          );
        }
        expect(events.whereType<ImageResult>().single.image.mime, 'image/jpeg');
        expect(
          events.whereType<ImageResult>().single.text,
          'Here is the image',
        );
        expect(events.last, isA<ImageGenDone>());
      },
    );
  }

  for (final format in [
    ('image/jpeg', _jpeg, '.jpg'),
    ('image/webp', _webp, '.webp'),
  ]) {
    for (final metadata in [null, format.$1, 'image/png']) {
      test(
        '${format.$1} output with $metadata metadata stores and reuses actual MIME',
        () async {
          await model(
            'gemini-3-pro-image',
            const ent.ModelCapabilities(
              imageGen: true,
              imageEdit: true,
              imageEndpoint: ImageEndpoint.images,
              imageAspectRatios: ['1:1'],
            ),
          );
          // Recorded here and checked after the edit: an expect thrown in an
          // interceptor becomes a DioException, which the image service
          // turns into an error event, not a failed test.
          final uploads = <MultipartFile>[];
          final dio = Dio()
            ..interceptors.add(
              InterceptorsWrapper(
                onRequest: (o, h) {
                  if (o.path.endsWith('/images/edits')) {
                    uploads.addAll([
                      for (final file in (o.data as FormData).files) file.value,
                    ]);
                  }
                  h.resolve(
                    Response(
                      requestOptions: o,
                      data: {
                        'data': [
                          {
                            'b64_json': base64Encode(format.$2),
                            'media_type': ?metadata,
                          },
                        ],
                      },
                    ),
                  );
                },
              ),
            );
          final service = images(dio);
          final saved =
              (await service
                      .generate(
                        const ImageRequest(modelRef: 'p/m', prompt: 'draw'),
                      )
                      .toList())
                  .whereType<ImageSaved>()
                  .single
                  .image;
          final row = await store.metadata(saved.fileId);
          expect(saved.mime, format.$1);
          expect(row!.mime, format.$1);
          expect(row.path, endsWith(format.$3));
          final edited = await service
              .generate(
                ImageRequest(
                  modelRef: 'p/m',
                  prompt: 'edit',
                  references: [
                    ReferenceImage(
                      bytes: (await store.bytesOf(saved.fileId))!,
                      mime: row.mime,
                    ),
                  ],
                ),
              )
              .toList();
          expect(edited.whereType<ImageServiceError>(), isEmpty);
          expect(edited.whereType<ImageSaved>(), hasLength(1));
          expect(uploads, hasLength(1), reason: 'the edit sends its picture');
          expect(uploads.single.contentType.toString(), format.$1);
          expect(
            uploads.single.filename,
            endsWith(format.$3 == '.jpg' ? '.jpeg' : format.$3),
          );
        },
      );
    }
  }

  for (final variant in [
    (ImageEndpoint.images, false),
    (ImageEndpoint.chat, false),
    (ImageEndpoint.chat, true),
  ]) {
    final endpoint = variant.$1;
    test(
      'declared GIF survives ${endpoint.name} ${variant.$2 ? 'base64 metadata' : 'inline'} output when reference sniffing does not know it',
      () async {
        final gif = Uint8List.fromList(
          img.encodeGif(img.Image(width: 2, height: 2)),
        );
        expect(drawReferenceMime(gif), isNull);
        await model(
          'gemini-3-pro-image',
          ent.ModelCapabilities(
            imageGen: true,
            imageEndpoint: endpoint,
            imageAspectRatios: const ['1:1'],
          ),
        );
        final dio = Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (o, h) {
                final b64 = base64Encode(gif);
                h.resolve(
                  Response(
                    requestOptions: o,
                    data: endpoint == ImageEndpoint.images
                        ? {
                            'data': [
                              {'b64_json': b64, 'media_type': 'image/gif'},
                            ],
                          }
                        : {
                            'choices': [
                              {
                                'message': {
                                  'images': [
                                    variant.$2
                                        ? {
                                            'b64_json': b64,
                                            'media_type': 'image/gif',
                                          }
                                        : {
                                            'image_url': {
                                              'url':
                                                  'data:image/gif;base64,$b64',
                                            },
                                          },
                                  ],
                                },
                              },
                            ],
                          },
                  ),
                );
              },
            ),
          );
        final events = await images(dio)
            .generate(const ImageRequest(modelRef: 'p/m', prompt: 'draw'))
            .toList();
        expect(events.whereType<ImageServiceError>(), isEmpty);
        final saved = events.whereType<ImageSaved>().single.image;
        expect(saved.mime, 'image/gif');
        expect(await store.bytesOf(saved.fileId), gif);
        final row = (await store.metadata(saved.fileId))!;
        expect(row.mime, 'image/gif');
        expect(row.path, endsWith('.gif'));
      },
    );
  }

  test(
    'malformed chat image returns a typed error rather than escaping the stream',
    () async {
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (o, h) {
              h.resolve(
                Response(
                  requestOptions: o,
                  data: {
                    'choices': [
                      {
                        'message': {
                          'images': [
                            {
                              'image_url': {
                                'url': 'data:image/png;base64,AQI=',
                              },
                            },
                          ],
                        },
                      },
                    ],
                  },
                ),
              );
            },
          ),
        );
      final events = await OpenAiCompatibleImageBackend(dio: dio)
          .generate(
            const ImageRequest(
              modelRef: 'p/m',
              prompt: 'draw',
              endpoint: ImageEndpoint.chat,
            ),
            _creds,
            cancelToken: CancelToken(),
          )
          .toList();
      expect(events.whereType<ImageResult>(), isEmpty);
      expect(
        events.whereType<ImageGenError>().single.error.message,
        'draw:output-unreadable',
      );
      expect(events.last, isA<ImageGenDone>());
    },
  );

  test(
    'nonimage base64 output is rejected rather than persisted as PNG',
    () async {
      await model(
        'gemini-3-pro-image',
        const ent.ModelCapabilities(
          imageGen: true,
          imageEndpoint: ImageEndpoint.images,
        ),
      );
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (o, h) {
              h.resolve(
                Response(
                  requestOptions: o,
                  data: {
                    'data': [
                      {
                        'b64_json': base64Encode(utf8.encode('not an image')),
                        'media_type': 'image/png',
                      },
                    ],
                  },
                ),
              );
            },
          ),
        );
      final events = await images(
        dio,
      ).generate(const ImageRequest(modelRef: 'p/m', prompt: 'draw')).toList();
      expect(events.whereType<ImageSaved>(), isEmpty);
      expect(
        events.whereType<ImageServiceError>().single.error.message,
        'draw:output-unreadable',
      );
      expect(await db.select(db.attachments).get(), isEmpty);
    },
  );

  for (final extension in ['png', 'webp']) {
    for (final multiple in [false, true]) {
      test(
        'Android resized .$extension pick sends JPEG through Workshop (multiple=$multiple)',
        () async {
          final oldPicker = ImagePickerPlatform.instance;
          final oldPlatform = debugDefaultTargetPlatformOverride;
          final path = '${root.path}/scaled_source.$extension';
          await File(path).writeAsBytes(_jpeg);
          ImagePickerPlatform.instance = _Picker(XFile(path));
          debugDefaultTargetPlatformOverride = TargetPlatform.android;
          addTearDown(() {
            ImagePickerPlatform.instance = oldPicker;
            debugDefaultTargetPlatformOverride = oldPlatform;
          });
          final picked = (await pickImages(
            lookupAppLocalizations(const Locale('en')),
            settings: null,
            multiple: multiple,
          )).single;
          expect(picked.mime, 'image/jpeg');
          final fileId = await store.save(
            bytes: picked.bytes,
            mime: picked.mime,
          );
          expect((await store.metadata(fileId))!.mime, 'image/jpeg');
          await model(
            'fake-chat',
            const ent.ModelCapabilities(vision: true, tools: true),
          );
          Map<String, dynamic>? sent;
          final dio = Dio()
            ..interceptors.add(
              InterceptorsWrapper(
                onRequest: (o, h) async {
                  sent = await _body(o.data);
                  h.resolve(
                    Response(
                      requestOptions: o,
                      data: ResponseBody.fromString(
                        'data: [DONE]\n\n',
                        200,
                        headers: {
                          Headers.contentTypeHeader: ['text/event-stream'],
                        },
                      ),
                    ),
                  );
                },
              ),
            );
          final llm = LlmService(
            adapters: {
              ProviderKind.openAiCompatible: OpenAiAdapter(
                dio: dio,
                kind: ProviderKind.openAiCompatible,
              ),
            },
            providers: repo,
            keys: _Keys(),
            attachments: store,
          );
          final container = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              llmServiceProvider.overrideWithValue(llm),
            ],
          );
          addTearDown(container.dispose);
          await container.read(providersControllerProvider.future);
          container.listen(workshopControllerProvider, (_, _) {});
          await pumpEventQueue();
          final workshop = container.read(workshopControllerProvider.notifier);
          workshop.start(preferredModel: 'p/m');
          await workshop.send('describe', imageFileIds: [fileId]);
          expect(sent, isNotNull);
          final user = (sent!['messages'] as List).lastWhere(
            (m) => m['role'] == 'user',
          );
          final image = (user['content'] as List).singleWhere(
            (p) => p['type'] == 'image_url',
          );
          expect(
            image['image_url']['url'],
            'data:image/jpeg;base64,${base64Encode(_jpeg)}',
          );
        },
      );
    }
  }
}
