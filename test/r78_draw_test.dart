// The seventeenth review's Draw lines that need no owner decision and change
// nothing drawn (2026-11-17): DRAW-32 (a reopened session shares each stored
// reference), DRAW-33 line 1 (an answered request never reads "Network
// error"), line 3 (Generate waits for the model's options), line 6 (Retry's
// controller is disposed) and REG-284 line 2 (a shared gateway recovery saves
// its picture once).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/image/image_provider_error.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:buddy/services/image/openai_compatible_image_backend.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/form_dialog.dart';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Keys extends Fake implements SecureKeyStore {
  @override
  Future<String?> read(String keyRef) async => 'test-key';
}

/// Two image models: A answers its options at once, B when [releaseB] does.
class _Images extends Fake implements ImageService {
  final releaseB = Completer<void>();
  final requests = <ImageRequest>[];

  static const caps = ImageCapabilities(
    sizes: ['auto', '1024x1024', '1536x1024'],
    qualities: [ImageQuality.auto, ImageQuality.low, ImageQuality.high],
  );

  @override
  Future<ImageCapabilities?> capabilitiesFor(String modelRef) async {
    if (modelRef == 'p/b') await releaseB.future;
    return caps;
  }

  @override
  Stream<ImageServiceEvent> generate(
    ImageRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    requests.add(req);
    yield const ImageServiceDone();
  }
}

class _Models extends ProvidersController {
  @override
  Future<ProvidersState> build() async => const ProvidersState(
    models: [
      ent.Model(
        id: 'a',
        providerId: 'p',
        apiName: 'a',
        displayName: 'A',
        caps: ent.ModelCapabilities(imageGen: true),
      ),
      ent.Model(
        id: 'b',
        providerId: 'p',
        apiName: 'b',
        displayName: 'B',
        caps: ent.ModelCapabilities(imageGen: true),
      ),
    ],
  );

  @override
  Future<void> markModelUsed(String modelRef) async {}
}

/// Draw with one finished card, so its Retry opens the dialog.
class _Draw extends DrawController {
  final retried = <String>[];

  @override
  DrawState build() => const DrawState(
    attempts: [
      DrawAttempt(
        id: 'att-1',
        request: ImageRequest(
          modelRef: 'openai/dall-e-3',
          prompt: 'A lighthouse at dusk',
        ),
        candidates: [
          DrawCandidate(fileId: 'file-1', mime: 'image/png', index: 0),
        ],
      ),
    ],
  );

  @override
  Future<void> regenerate(
    DrawAttempt attempt, {
    String extraInstruction = '',
  }) async => retried.add(extraInstruction);

  // Retry's check before its dialog (DRAW-RETRY-OWNMODEL B) reads the
  // models; this card can always be retried.
  @override
  Future<bool> retryRefused(DrawAttempt attempt) async => false;
}

const _creds = ProviderCredentials(
  apiKey: 'key',
  baseUrl: 'https://fake.invalid',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  late AppDatabase db;
  late AttachmentStore store;
  late Directory root;
  late PathProviderPlatform oldPaths;
  setUp(() {
    oldPaths = PathProviderPlatform.instance;
    root = Directory.systemTemp.createTempSync('r78-draw-');
    PathProviderPlatform.instance = _Paths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    store = AttachmentStore(db);
  });
  tearDown(() async {
    await db.close();
    root.deleteSync(recursive: true);
    PathProviderPlatform.instance = oldPaths;
  });

  group('DRAW-32: a reopened session shares each stored reference', () {
    test('five generations on the same two pictures and mask hold one copy '
        'of each', () async {
      final drawings = DrawingsRepo(db);
      Future<String> saved(int seed) async {
        final id = await store.saveReference(
          bytes: Uint8List.fromList(List<int>.generate(256, (i) => i ^ seed)),
          mime: 'image/png',
        );
        await store.incRef(id);
        return id;
      }

      final photo = await saved(1);
      final sketch = await saved(2);
      final mask = await saved(3);
      for (var g = 1; g <= 5; g++) {
        final out = await saved(10 + g);
        await drawings.insert(
          Drawing(
            id: '${g}00.0',
            sessionId: 's1',
            prompt: 'edit $g',
            modelRef: 'p/m',
            attachmentId: out,
            createdAt: g * 100,
            size: 'auto',
            request: {
              'prompt': 'edit $g',
              'n': 1,
              'referenceIds': [photo, sketch],
              'maskId': mask,
            },
          ),
        );
      }
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);

      await container.read(drawControllerProvider.notifier).openSession('s1');
      await pumpEventQueue();

      final requests = [
        for (final a in container.read(drawControllerProvider).attempts)
          a.request,
      ];
      expect(requests, hasLength(5));
      final references = [for (final r in requests) ...r.references];
      expect(references, hasLength(10));
      expect(
        references.map((r) => r.bytes).toSet(),
        hasLength(2),
        reason: 'each stored picture is read once for the whole open',
      );
      expect(
        references.toSet(),
        hasLength(2),
        reason: 'one reference per stored picture, so a thumbnail decodes once',
      );
      expect(
        requests.map((r) => identityHashCode(r.mask)).toSet(),
        hasLength(1),
        reason: 'the mask is read once too',
      );
      expect(requests.first.mask, await store.bytesOf(mask));
      expect(references.take(2).map((r) => r.bytes), [
        await store.bytesOf(photo),
        await store.bytesOf(sketch),
      ], reason: 'still in the order the prompt was given them');
    });
  });

  group('DRAW-33 line 1: an answered request never reads "Network error"', () {
    Future<LlmError> mapped(int? status, Object? data) {
      final options = RequestOptions(path: '/images');
      return mapImageProviderError(
        status == null
            ? DioException.connectionError(
                requestOptions: options,
                reason: 'Connection refused',
              )
            : DioException(
                requestOptions: options,
                type: DioExceptionType.badResponse,
                response: Response<Object?>(
                  requestOptions: options,
                  statusCode: status,
                  data: data,
                ),
              ),
        _creds,
      );
    }

    const nginx413 =
        '<html><head><title>413 Request Entity Too Large</title></head>'
        '<body><center><h1>413 Request Entity Too Large</h1></center>'
        '<hr><center>nginx</center></body></html>';
    final cases = <String, (int?, Object?, LlmErrorKind)>{
      "nginx's 413 page": (413, nginx413, LlmErrorKind.badRequest),
      'a JSON 413': (
        413,
        jsonEncode({
          'error': {'message': 'Request body too large'},
        }),
        LlmErrorKind.badRequest,
      ),
      "OpenRouter's 402": (
        402,
        jsonEncode({
          'error': {
            'code': 402,
            'message': 'Insufficient credits. Add more using the link.',
          },
        }),
        LlmErrorKind.quotaExceeded,
      ),
      'a 405': (405, 'Method Not Allowed', LlmErrorKind.badRequest),
      'a 409': (409, null, LlmErrorKind.badRequest),
      'a 415': (415, null, LlmErrorKind.badRequest),
      'a 408': (408, null, LlmErrorKind.timeout),
      'no response at all': (null, null, LlmErrorKind.network),
    };
    for (final MapEntry(key: name, value: (status, data, kind))
        in cases.entries) {
      test('$name maps to ${kind.name}, as Draw says in en and zh', () async {
        final error = await mapped(status, data);
        expect(error.kind, kind);
        for (final locale in const [Locale('en'), Locale('zh')]) {
          final l10n = await AppLocalizations.delegate.load(locale);
          final expected = switch (kind) {
            LlmErrorKind.badRequest => l10n.errorBadRequest,
            LlmErrorKind.quotaExceeded => l10n.errorQuota,
            LlmErrorKind.timeout => l10n.errorTimeout,
            _ => l10n.errorNetwork,
          };
          expect(drawFailureLabel(l10n, DrawBackendFailure(error)), expected);
        }
      });
    }
  });

  group("DRAW-33 line 3: Generate waits for a new model's options", () {
    late _Images images;
    late ProviderContainer c;
    late DrawController ctl;
    setUp(() async {
      images = _Images();
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providersControllerProvider.overrideWith(_Models.new),
          imageServiceProvider.overrideWithValue(images),
        ],
      );
      ctl = c.read(drawControllerProvider.notifier);
      await pumpEventQueue(times: 50);
      await ctl.setModel('p/a');
      ctl
        ..setSize('1536x1024')
        ..setQuality(ImageQuality.high)
        ..setPrompt('a fox in the snow');
    });
    tearDown(() async {
      if (!images.releaseB.isCompleted) images.releaseB.complete();
      await pumpEventQueue(times: 20);
      c.dispose();
    });

    test('the request keeps the size and quality once they arrive', () async {
      final switching = ctl.setModel('p/b');
      expect(c.read(drawControllerProvider).capabilitiesLoading, isTrue);
      final generating = ctl.generate();
      await pumpEventQueue(times: 20);
      expect(
        images.requests,
        isEmpty,
        reason: 'nothing is sent while the options are unknown',
      );
      images.releaseB.complete();
      await switching;
      await generating;
      final sent = images.requests.single;
      expect(sent.modelRef, 'p/b');
      expect(sent.size, '1536x1024');
      expect(sent.quality, ImageQuality.high);
    });

    test('a second tap while waiting sends one request', () async {
      unawaited(ctl.setModel('p/b'));
      final first = ctl.generate();
      final second = ctl.generate();
      await pumpEventQueue(times: 20);
      images.releaseB.complete();
      await Future.wait([first, second]);
      expect(images.requests, hasLength(1));
      expect(images.requests.single.size, '1536x1024');
    });

    test('starting a new canvas while waiting sends nothing', () async {
      unawaited(ctl.setModel('p/b'));
      final generating = ctl.generate();
      await pumpEventQueue(times: 20);
      ctl.newCanvas();
      images.releaseB.complete();
      await generating;
      expect(images.requests, isEmpty);
    });
  });

  group("DRAW-33 line 6: Retry's text controller is disposed", () {
    for (final submit in const [false, true]) {
      testWidgets(submit ? 'after Retry' : 'after Cancel', (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final draw = _Draw();
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            drawControllerProvider.overrideWith(() => draw),
          ],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            const DrawScreen(),
            theme: AppTheme.light(),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pump(const Duration(milliseconds: 200));
        final l10n = await AppLocalizations.delegate.load(const Locale('en'));

        final made = <Object>{};
        final disposed = <Object>{};
        void track(ObjectEvent event) {
          if (event.object is! TextEditingController) return;
          if (event is ObjectCreated) made.add(event.object);
          if (event is ObjectDisposed) disposed.add(event.object);
        }

        FlutterMemoryAllocations.instance.addListener(track);
        addTearDown(
          () => FlutterMemoryAllocations.instance.removeListener(track),
        );
        for (var i = 0; i < 3; i++) {
          await tester.tap(findTooltip(l10n.actionRetry).first);
          await tester.pumpAndSettle();
          final field = find.descendant(
            of: find.byType(FormDialog),
            matching: find.byType(TextField),
          );
          expect(find.text(l10n.drawEditHint), findsOneWidget);
          await tester.enterText(field, 'warmer $i');
          // The title also reads Retry; the button is the last.
          await tester.tap(
            find
                .descendant(
                  of: find.byType(FormDialog),
                  matching: find.text(
                    submit ? l10n.actionRetry : l10n.actionCancel,
                  ),
                )
                .last,
          );
          await tester.pumpAndSettle();
          expect(find.byType(FormDialog), findsNothing);
        }
        FlutterMemoryAllocations.instance.removeListener(track);

        expect(made, isNotEmpty, reason: "the dialog's field controller");
        expect(
          made.difference(disposed),
          isEmpty,
          reason: 'each controller the dialog made is disposed',
        );
        expect(
          draw.retried,
          submit ? ['warmer 0', 'warmer 1', 'warmer 2'] : isEmpty,
        );
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('REG-284 line 2: a shared gateway recovery saves its picture once', () {
    final jpeg = Uint8List.fromList(
      img.encodeJpg(img.Image(width: 2, height: 2)),
    );

    Future<({List<ImageServiceEvent> events, int images, int chats, int rows})>
    generate4(Map<String, dynamic> recovered) async {
      final repo = ProviderRepo(db);
      await repo.upsertProvider(
        const ent.Provider(
          id: 'p',
          name: 'Gateway',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://fake.invalid',
          keyRef: 'key',
        ),
      );
      await repo.upsertModel(
        const ent.Model(
          id: 'm',
          providerId: 'p',
          apiName: 'google/gemini-2.5-flash-image',
          displayName: 'Gemini through a gateway',
          caps: ent.ModelCapabilities(
            imageGen: true,
            imageEndpoint: ImageEndpoint.images,
            imageAspectRatios: ['1:1'],
          ),
        ),
      );
      var images = 0;
      var chats = 0;
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (o, h) async {
              if (o.path.endsWith('/chat/completions')) {
                chats++;
                await Future<void>.delayed(const Duration(milliseconds: 50));
                h.resolve(Response(requestOptions: o, data: recovered));
                return;
              }
              images++;
              // The Images route drops a text answer: nothing but `created`.
              h.resolve(
                Response(
                  requestOptions: o,
                  data: {'created': 1, 'data': <Object>[]},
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
        attachments: store,
      );
      final events = await service
          .generate(const ImageRequest(modelRef: 'p/m', prompt: 'draw', n: 4))
          .toList();
      final rows = (await db.select(db.attachments).get()).length;
      return (events: events, images: images, chats: chats, rows: rows);
    }

    test('four fanned-out calls share one recovery and save one '
        'picture', () async {
      final run = await generate4({
        'choices': [
          {
            'message': {
              'content': 'Here it is',
              'images': [
                {
                  'image_url': {
                    'url': 'data:image/jpeg;base64,${base64Encode(jpeg)}',
                  },
                },
              ],
            },
          },
        ],
      });
      expect(run.images, 4);
      expect(run.chats, 1);
      final saved = run.events.whereType<ImageSaved>().toList();
      expect(saved, hasLength(1), reason: 'the recovery returned one picture');
      expect(saved.single.image.index, 0);
      expect(saved.single.image.text, 'Here it is');
      expect(run.rows, 1, reason: 'one attachment written');
      expect(run.events.whereType<ImageServiceError>(), isEmpty);
      expect(run.events.last, isA<ImageServiceDone>());
    });

    test("a text-only recovery still gives every call the model's "
        'words', () async {
      final run = await generate4({
        'choices': [
          {
            'message': {'content': 'I can only describe it.'},
          },
        ],
      });
      expect(run.chats, 1);
      expect(run.events.whereType<ImageSaved>(), isEmpty);
      final errors = run.events.whereType<ImageServiceError>().toList();
      expect(errors, hasLength(4));
      expect(errors.map((e) => e.error.message).toSet(), {
        'draw:text:I can only describe it.',
      });
    });
  });
}
