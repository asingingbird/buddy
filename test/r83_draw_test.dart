import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:buddy/services/image/openai_compatible_image_backend.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/config_panel_widgets.dart';
import 'package:buddy/ui/widgets/version_pager.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' hide Provider;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

/// The owner's Draw answers of 2026-11-18: REG-303.19 A and DRAW-38 A.

/// Every picture is one small PNG.
class _Pictures extends AttachmentStore {
  _Pictures(super.db);
  final _png = Uint8List.fromList(
    img.encodePng(img.Image(width: 8, height: 8)),
  );
  @override
  Future<Uint8List?> bytesOf(String id) => SynchronousFuture(_png);
}

DrawAttempt _fox(String id) => DrawAttempt(
  id: id,
  request: const ImageRequest(modelRef: 'p/m', prompt: 'A fox in the snow'),
  candidates: [
    DrawCandidate(fileId: '$id-0', mime: 'image/png', index: 0),
    DrawCandidate(fileId: '$id-1', mime: 'image/png', index: 1),
  ],
);

/// A finished card with pictures, then a failed card with none.
class _Cards extends DrawController {
  _Cards({required this.versions});
  final bool versions;
  @override
  DrawState build() => DrawState(
    draft: const DrawDraft(modelRef: 'p/m'),
    capabilities: const ImageCapabilities(maxReferences: 4),
    attempts: [
      versions
          ? _fox(
              'fox',
            ).copyWith(versions: [_fox('v1'), _fox('v2')], selectedVersion: 1)
          : _fox('fox'),
      const DrawAttempt(
        id: 'failed',
        request: ImageRequest(modelRef: 'p/m', prompt: 'A heron at dawn'),
        failure: DrawInterrupted(),
      ),
    ],
  );
  void busy(bool value) => state = state.copyWith(generating: value);
}

/// Draw with [caps] for its model, as the image service offers them.
class _Options extends DrawController {
  _Options(this.caps);
  final ImageCapabilities caps;
  @override
  DrawState build() => DrawState(
    draft: const DrawDraft(modelRef: 'p/m'),
    capabilities: caps,
  );
}

/// grok-imagine-image, saved with the options Buddy guesses for it.
class _XaiModels extends ProvidersController {
  @override
  Future<ProvidersState> build() async => ProvidersState(
    models: [
      ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'grok-imagine-image',
        displayName: 'Grok Imagine',
        caps: ent.ModelCapabilities.infer('grok-imagine-image'),
      ),
    ],
  );
  @override
  Future<void> markModelUsed(String modelRef) async {}
}

/// GPT Image 1 and Gemini 3 Pro Image, saved with the options Buddy guesses
/// for them.
class _ListedModels extends ProvidersController {
  @override
  Future<ProvidersState> build() async => ProvidersState(
    models: [
      for (final (id, apiName) in [
        ('gpt', 'gpt-image-1'),
        ('gem3', 'gemini-3-pro-image-preview'),
      ])
        ent.Model(
          id: id,
          providerId: 'p',
          apiName: apiName,
          displayName: apiName,
          caps: ent.ModelCapabilities.infer(apiName),
        ),
    ],
  );
  @override
  Future<void> markModelUsed(String modelRef) async {}
}

/// Offers grok-imagine-image's options and keeps each request it gets.
class _XaiImages extends Fake implements ImageService {
  final requests = <ImageRequest>[];
  @override
  Future<ImageCapabilities?> capabilitiesFor(String modelRef) async =>
      ImageService.capabilitiesFromConfig(
        ent.ModelCapabilities.infer('grok-imagine-image'),
        'grok-imagine-image',
      );
  @override
  Stream<ImageServiceEvent> generate(
    ImageRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    requests.add(req);
    yield const ImageServiceDone();
  }
}

/// Offers each [_ListedModels] model's own options, counting each lookup
/// (each reads the provider's key).
class _ListedImages extends _XaiImages {
  int lookups = 0;
  @override
  Future<ImageCapabilities?> capabilitiesFor(String modelRef) async {
    lookups++;
    final apiName = modelRef == 'p/gpt'
        ? 'gpt-image-1'
        : 'gemini-3-pro-image-preview';
    return ImageService.capabilitiesFromConfig(
      ent.ModelCapabilities.infer(apiName),
      apiName,
    );
  }
}

class _Keys extends Fake implements SecureKeyStore {
  @override
  Future<String?> read(String keyRef) async => 'test-key';
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

/// xAI's aspect ratios, as docs.x.ai lists them (5:4 and 4:5 are Gemini's).
const _xai = [
  '9:20',
  '9:19.5',
  '1:2',
  '9:16',
  '2:3',
  '3:4',
  '1:1',
  '4:3',
  '3:2',
  '16:9',
  '2:1',
  '19.5:9',
  '20:9',
  '21:9',
  '5:2',
];

/// Gemini's ten, which grok-imagine-image was guessed with before.
const _gemini = [
  '1:1',
  '5:4',
  '4:3',
  '3:2',
  '16:9',
  '21:9',
  '4:5',
  '3:4',
  '2:3',
  '9:16',
];

const _gptSizes = ['1024x1024', '1536x1024', '1024x1536', 'auto'];

const _imageFields = [
  'imageParamStyle',
  'imageSizes',
  'imageAspectRatios',
  'imageResolutions',
  'imageNativeBatch',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => loadRealFonts(materialIcons: true));

  group('REG-303.19 A: Retry while Draw is busy', () {
    for (final versioned in [false, true]) {
      for (final width in [390.0, 320.0]) {
        for (final language in ['en', 'zh']) {
          testWidgets(
            'under pictures Share and Report take its place and come back; '
            'a failed card keeps its space, versions=$versioned '
            '${width.toInt()} px $language',
            (tester) async {
              tester.view
                ..physicalSize = Size(width, 844)
                ..devicePixelRatio = 1;
              addTearDown(tester.view.reset);
              final db = AppDatabase(NativeDatabase.memory());
              final draw = _Cards(versions: versioned);
              final c = ProviderContainer(
                overrides: [
                  appDatabaseProvider.overrideWithValue(db),
                  attachmentStoreProvider.overrideWithValue(_Pictures(db)),
                  drawControllerProvider.overrideWith(() => draw),
                ],
              );
              addTearDown(() async {
                c.dispose();
                await db.close();
              });
              await tester.pumpWidget(
                l10nProviderHost(
                  c,
                  const DrawScreen(),
                  locale: Locale(language),
                ),
              );
              await tester.pumpAndSettle();
              final l10n = AppLocalizations.of(
                tester.element(find.byType(DrawScreen)),
              );
              final footers = find.byWidgetPredicate(
                (w) => w.runtimeType.toString() == '_AttemptFooter',
              );
              expect(footers, findsNWidgets(2));
              final pictures = footers.first;
              final failed = footers.last;
              Finder under(Finder footer, String tooltip) =>
                  find.descendant(of: footer, matching: findTooltip(tooltip));
              final retry = under(pictures, l10n.actionRetry);
              final share = under(pictures, l10n.actionShare);
              final report = under(pictures, l10n.actionReport);
              final idleRetry = tester.getRect(retry);
              final idleShare = tester.getRect(share);
              final idleReport = tester.getRect(report);
              final idlePictures = tester.getRect(pictures);
              final idleFailed = tester.getRect(failed);
              final pager = find.byType(VersionPager);
              final idlePager = versioned ? tester.getRect(pager) : null;
              expect(idleShare.left, greaterThan(idleRetry.left));

              draw.busy(true);
              await tester.pump();
              // Share and Report move into Retry's place (XC-62 A).
              expect(tester.getRect(share).left, idleRetry.left);
              expect(tester.getRect(share).top, idleShare.top);
              expect(tester.getRect(report).left, idleShare.left);
              expect(retry, findsNothing);
              // The row's footprint, its pager and the cards below stay.
              expect(tester.getRect(pictures), idlePictures);
              if (versioned) expect(tester.getRect(pager), idlePager);
              // Alone under the failed card, Retry keeps its space, out of
              // reach (REG-291.15 A).
              expect(tester.getRect(failed), idleFailed);
              final hidden = under(failed, l10n.actionRetry);
              expect(hidden, findsOneWidget);
              expect(hidden.hitTestable(), findsNothing);
              expect(tester.takeException(), isNull);

              draw.busy(false);
              await tester.pumpAndSettle();
              expect(tester.getRect(retry), idleRetry);
              expect(tester.getRect(share), idleShare);
              expect(tester.getRect(report), idleReport);
              expect(tester.getRect(pictures), idlePictures);
              expect(tester.getRect(failed), idleFailed);
              expect(
                under(failed, l10n.actionRetry).hitTestable(),
                findsOneWidget,
              );
            },
          );
        }
      }
    }
  });

  group('DRAW-38 A: xAI picture models', () {
    const names = [
      'grok-imagine-image',
      'grok-imagine-image-2.0',
      'grok-2-image',
      'grok-2-image-1212',
      'xai/grok-imagine-image',
      'openrouter/x-ai/grok-2-image',
      'Grok-Imagine-Image',
    ];
    for (final name in names) {
      test('$name offers xAI\'s shapes, no Size, Quality or Resolution, and '
          'Variations in one request', () {
        final caps = ImageService.capabilitiesFromConfig(
          ent.ModelCapabilities.infer(name),
          name,
        );
        expect(caps.aspectRatios, _xai);
        expect(caps.sizes, isEmpty);
        expect(caps.qualities, isEmpty);
        expect(caps.imageSizes, isEmpty);
        expect(caps.supportsMask, isFalse);
        expect(caps.nativeMultiN, isTrue);
      });
    }

    test('other picture models keep their options', () {
      final gpt = ent.ModelCapabilities.infer('gpt-image-1');
      expect(gpt.imageSizes, _gptSizes);
      expect(gpt.imageParamStyle, ImageParamStyle.size);
      final gemini = ent.ModelCapabilities.infer('gemini-2.5-flash-image');
      expect(gemini.imageAspectRatios, _gemini);
      expect(gemini.imageParamStyle, ImageParamStyle.imageConfig);
      expect(gemini.imageNativeBatch, isFalse);
      // "imagine" is not "image": xAI's video model is no picture model.
      expect(
        ent.ModelCapabilities.infer('grok-imagine-video').imageGen,
        isFalse,
      );
    });

    group('requests', () {
      late AppDatabase db;
      late ProviderRepo repo;
      late AttachmentStore store;
      late Directory root;
      late PathProviderPlatform oldPaths;
      late List<Map<String, dynamic>> bodies;
      late List<Map<String, String>> forms;
      late Dio dio;
      final png = base64Encode(img.encodePng(img.Image(width: 2, height: 2)));
      setUp(() async {
        oldPaths = PathProviderPlatform.instance;
        root = await Directory.systemTemp.createTemp('r83-draw-');
        PathProviderPlatform.instance = _Paths(root.path);
        db = AppDatabase(NativeDatabase.memory());
        repo = ProviderRepo(db);
        store = AttachmentStore(db);
        await repo.upsertProvider(
          const ent.Provider(
            id: 'p',
            name: 'xAI',
            kind: ProviderKind.openAiCompatible,
            baseUrl: 'https://api.x.ai/v1',
            keyRef: 'key',
          ),
        );
        bodies = [];
        forms = [];
        dio = Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, handler) {
                final sent = options.data;
                final Map<String, dynamic> body;
                if (sent is FormData) {
                  forms.add({for (final f in sent.fields) f.key: f.value});
                  body = const {};
                } else {
                  body = jsonDecode(sent as String) as Map<String, dynamic>;
                  bodies.add(body);
                }
                handler.resolve(
                  Response(
                    requestOptions: options,
                    data: {
                      'data': [
                        for (var i = 0; i < ((body['n'] as int?) ?? 1); i++)
                          {'b64_json': png},
                      ],
                    },
                  ),
                );
              },
            ),
          );
      });
      tearDown(() async {
        dio.close();
        await db.close();
        PathProviderPlatform.instance = oldPaths;
        await root.delete(recursive: true);
      });
      ImageService images() => ImageService(
        backends: {
          ProviderKind.openAiCompatible: OpenAiCompatibleImageBackend(dio: dio),
        },
        providers: repo,
        keys: _Keys(),
        attachments: store,
      );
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

      for (final name in [
        'grok-imagine-image',
        'grok-2-image-1212',
        'xai/grok-imagine-image-2.0',
      ]) {
        test('$name sends the chosen shape as aspect_ratio and two '
            'Variations as one request', () async {
          await model(name, ent.ModelCapabilities.infer(name));
          final events = await images()
              .generate(
                const ImageRequest(
                  modelRef: 'p/m',
                  prompt: 'a cat',
                  aspectRatio: '16:9',
                  n: 2,
                ),
              )
              .toList();
          expect(events.whereType<ImageServiceError>(), isEmpty);
          expect(events.whereType<ImageSaved>(), hasLength(2));
          expect(bodies, [
            {
              'model': name,
              'prompt': 'a cat',
              'n': 2,
              'response_format': 'b64_json',
              'aspect_ratio': '16:9',
            },
          ]);
        });

        test('$name with Auto sends no shape', () async {
          await model(name, ent.ModelCapabilities.infer(name));
          await images()
              .generate(const ImageRequest(modelRef: 'p/m', prompt: 'a cat'))
              .toList();
          expect(bodies, [
            {'model': name, 'prompt': 'a cat', 'response_format': 'b64_json'},
          ]);
        });
      }

      test(
        'an edit of grok-imagine-image, Image editing turned on by hand, '
        'sends the chosen shape as aspect_ratio, never imageConfig',
        () async {
          await model(
            'grok-imagine-image',
            ent.ModelCapabilities.infer('grok-imagine-image')
                .copyWith(imageEdit: true)
                .stampProvenance({'imageEdit': CapabilitySource.manual}),
          );
          final events = await images()
              .generate(
                ImageRequest(
                  modelRef: 'p/m',
                  prompt: 'a cat',
                  aspectRatio: '16:9',
                  references: [
                    ReferenceImage(
                      bytes: Uint8List.fromList(
                        img.encodePng(img.Image(width: 2, height: 2)),
                      ),
                      mime: 'image/png',
                    ),
                  ],
                ),
              )
              .toList();
          expect(events.whereType<ImageServiceError>(), isEmpty);
          expect(bodies, isEmpty);
          expect(forms.single, {
            'model': 'grok-imagine-image',
            'prompt': 'a cat',
            'aspect_ratio': '16:9',
          });
          expect(forms.single, isNot(contains('imageConfig[aspectRatio]')));
        },
      );

      test('a saved model whose image options mix guesses with one set '
          'another way, or one with no record, keeps them all', () async {
        const old = ent.ModelCapabilities(
          imageGen: true,
          imageEndpoint: ImageEndpoint.images,
          imageParamStyle: ImageParamStyle.imageConfig,
          imageAspectRatios: _gemini,
        );
        for (final odd in _imageFields) {
          for (final source in [CapabilitySource.manual, null]) {
            await repo.upsertModel(
              ent.Model(
                id: '$odd|$source',
                providerId: 'p',
                apiName: 'grok-imagine-image',
                displayName: 'Grok Imagine',
                caps: old.stampProvenance({
                  for (final field in _imageFields)
                    field: ?(field == odd ? source : CapabilitySource.inferred),
                }),
              ),
            );
          }
        }
        final decoded = await repo.allModels();
        expect(decoded, hasLength(_imageFields.length * 2));
        for (final m in decoded) {
          final caps = ImageService.capabilitiesFromConfig(m.caps, m.apiName);
          expect(caps.aspectRatios, _gemini, reason: m.id);
          expect(caps.nativeMultiN, isFalse, reason: m.id);
          expect(m.caps.imageParamStyle, ImageParamStyle.imageConfig);
        }
      });

      test('options Buddy guessed for a saved model are refreshed; ones set '
          'any other way stay', () async {
        final guessedBefore = {
          'grok-imagine-image': const ent.ModelCapabilities(
            imageGen: true,
            imageEndpoint: ImageEndpoint.images,
            imageParamStyle: ImageParamStyle.imageConfig,
            imageAspectRatios: _gemini,
          ),
          'grok-2-image-1212': const ent.ModelCapabilities(
            imageGen: true,
            imageEndpoint: ImageEndpoint.images,
            imageParamStyle: ImageParamStyle.size,
            imageSizes: _gptSizes,
            imageNativeBatch: true,
          ),
        };
        final sources = <String, CapabilitySource?>{};
        for (final MapEntry(key: name, value: old) in guessedBefore.entries) {
          for (final source in [null, ...CapabilitySource.values]) {
            final id = '$name|$source';
            sources[id] = source;
            await repo.upsertModel(
              ent.Model(
                id: id,
                providerId: 'p',
                apiName: name,
                displayName: name,
                caps: old.stampProvenance({
                  for (final field in _imageFields) field: ?source,
                }),
              ),
            );
          }
        }
        final decoded = await repo.allModels();
        expect(decoded, hasLength(sources.length));
        for (final m in decoded) {
          final source = sources[m.id];
          final guessed = source == CapabilitySource.inferred;
          final caps = ImageService.capabilitiesFromConfig(m.caps, m.apiName);
          final old = guessedBefore[m.apiName]!;
          expect(
            caps.aspectRatios,
            guessed ? _xai : old.imageAspectRatios,
            reason: m.id,
          );
          expect(caps.sizes, guessed ? isEmpty : old.imageSizes, reason: m.id);
          expect(
            caps.nativeMultiN,
            guessed || old.imageNativeBatch,
            reason: m.id,
          );
          for (final field in _imageFields) {
            expect(
              m.caps.capabilityProvenance[field]?.source,
              source,
              reason: '${m.id} $field',
            );
          }
          // Saving what was read and reading it again changes nothing more.
          await repo.upsertModel(m);
        }
        final again = await repo.allModels();
        for (final m in again) {
          final first = decoded.singleWhere((d) => d.id == m.id);
          expect(m.caps.toJson(), first.caps.toJson(), reason: m.id);
        }
      });
    });

    group('Retry keeps what its model lists', () {
      final reference = ReferenceImage(
        bytes: Uint8List.fromList([7, 1, 2, 3]),
        mime: 'image/png',
      );
      final mask = Uint8List.fromList(List.filled(11, 255));
      for (final (label, saved) in [
        (
          'a GPT Image edit with its size, quality, two variations, a '
              'reference, a mask, an agent prompt and raw fields',
          ImageRequest(
            modelRef: 'p/gpt',
            prompt: 'A fox in the snow',
            agentInstruction: 'Paint',
            size: '1536x1024',
            quality: ImageQuality.high,
            n: 2,
            references: [reference],
            mask: mask,
            raw: const {'seed': 7},
          ),
        ),
        (
          'a Gemini 3 Pro card with its 16:9 and 2K',
          const ImageRequest(
            modelRef: 'p/gem3',
            prompt: 'A fox in the snow',
            aspectRatio: '16:9',
            imageSize: '2K',
          ),
        ),
      ]) {
        test(label, () async {
          final root = await Directory.systemTemp.createTemp('r83-keep-');
          final oldPaths = PathProviderPlatform.instance;
          PathProviderPlatform.instance = _Paths(root.path);
          final db = AppDatabase(NativeDatabase.memory());
          final images = _ListedImages();
          final c = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              imageServiceProvider.overrideWithValue(images),
              providersControllerProvider.overrideWith(_ListedModels.new),
            ],
          );
          addTearDown(() async {
            await pumpEventQueue(times: 20);
            c.dispose();
            await db.close();
            PathProviderPlatform.instance = oldPaths;
            await root.delete(recursive: true);
          });
          final ctl = c.read(drawControllerProvider.notifier);
          await c.read(providersControllerProvider.future);
          await pumpEventQueue(times: 20);
          final card = DrawAttempt(
            id: 'old',
            request: saved,
            failure: const DrawInterrupted(),
          );
          ctl.state = ctl.state.copyWith(attempts: [card]);
          final lookups = images.lookups;
          await ctl.regenerate(card);
          // Its model's options come from its saved settings: no second key
          // lookup before generate's own.
          expect(images.lookups, lookups);
          final retried = images.requests.single;
          expect(retried.modelRef, saved.modelRef);
          expect(retried.prompt, saved.prompt);
          expect(retried.agentInstruction, saved.agentInstruction);
          expect(retried.size, saved.size);
          expect(retried.aspectRatio, saved.aspectRatio);
          expect(retried.imageSize, saved.imageSize);
          expect(retried.quality, saved.quality);
          expect(retried.n, saved.n);
          expect(retried.references, saved.references);
          expect(retried.mask, saved.mask);
          expect(retried.raw, saved.raw);
        });
      }
    });

    group('Retry of a card made before', () {
      for (final (saved, sent) in [
        ('5:4', null),
        ('4:5', null),
        ('16:9', '16:9'),
        ('9:20', '9:20'),
      ]) {
        test('a card made with $saved retries with ${sent ?? 'no shape'}, '
            'and no size, resolution or quality xAI lacks', () async {
          final root = await Directory.systemTemp.createTemp('r83-retry-');
          final oldPaths = PathProviderPlatform.instance;
          PathProviderPlatform.instance = _Paths(root.path);
          final db = AppDatabase(NativeDatabase.memory());
          final images = _XaiImages();
          final c = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              imageServiceProvider.overrideWithValue(images),
              providersControllerProvider.overrideWith(_XaiModels.new),
            ],
          );
          addTearDown(() async {
            await pumpEventQueue(times: 20);
            c.dispose();
            await db.close();
            PathProviderPlatform.instance = oldPaths;
            await root.delete(recursive: true);
          });
          final ctl = c.read(drawControllerProvider.notifier);
          await c.read(providersControllerProvider.future);
          await pumpEventQueue(times: 20);
          final card = DrawAttempt(
            id: 'old',
            request: ImageRequest(
              modelRef: 'p/m',
              prompt: 'A fox in the snow',
              aspectRatio: saved,
              size: '1024x1024',
              imageSize: '2K',
              quality: ImageQuality.high,
            ),
            failure: const DrawInterrupted(),
          );
          ctl.state = ctl.state.copyWith(attempts: [card]);
          await ctl.regenerate(card);
          final retried = images.requests.single;
          expect(retried.modelRef, 'p/m');
          expect(retried.prompt, 'A fox in the snow');
          expect(retried.aspectRatio, sent);
          expect(retried.size, isNull);
          expect(retried.imageSize, isNull);
          expect(retried.quality, ImageQuality.auto);
        });
      }
    });

    for (final language in ['en', 'zh']) {
      testWidgets('grok-2-image-1212\'s options: Aspect ratio with xAI\'s 16 '
          'and Variations, no Size, Quality or Resolution, $language', (
        tester,
      ) async {
        tester.view
          ..physicalSize = const Size(390, 844)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        const name = 'grok-2-image-1212';
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            drawControllerProvider.overrideWith(
              () => _Options(
                ImageService.capabilitiesFromConfig(
                  ent.ModelCapabilities.infer(name),
                  name,
                ),
              ),
            ),
          ],
        );
        addTearDown(() async {
          c.dispose();
          await db.close();
        });
        await tester.pumpWidget(
          l10nProviderHost(c, const DrawScreen(), locale: Locale(language)),
        );
        await tester.pumpAndSettle();
        final l10n = AppLocalizations.of(
          tester.element(find.byType(DrawScreen)),
        );
        await tester.tap(find.byIcon(AppIcons.modelSettings));
        await tester.pumpAndSettle();
        Finder section(String label) => find.byWidgetPredicate(
          (w) => w is SettingsSectionLabel && w.label == label,
        );
        expect(section(l10n.drawAspectRatio), findsOneWidget);
        expect(section(l10n.drawVariations), findsOneWidget);
        expect(section(l10n.drawSize), findsNothing);
        expect(section(l10n.drawQuality), findsNothing);
        expect(section(l10n.drawResolution), findsNothing);
        final picker = find.byType(PanelDropdown<String>);
        expect(picker, findsOneWidget);
        final options = tester.widget<PanelDropdown<String>>(picker).options;
        expect(options, [kAutoImageOption, ..._xai]);
        await tester.tap(picker);
        await tester.pumpAndSettle();
        final list = find.byKey(const ValueKey('panel-dropdown-list'));
        expect(
          find.descendant(of: list, matching: find.text(l10n.levelAuto)),
          findsOneWidget,
        );
        expect(
          find.descendant(of: list, matching: find.text('9:20')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      });
    }
  });
}
