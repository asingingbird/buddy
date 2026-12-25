import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_history_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/image/google_image_backend.dart';
import 'package:buddy/services/image/image_backend.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:buddy/services/image/openai_compatible_image_backend.dart';
import 'package:buddy/services/image/openai_image_backend.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/settings/title_model_provider.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Locale;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/fault_injection.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Keys implements SecureKeyStore {
  @override
  Future<String?> read(String keyRef) async => 'key';
  @override
  Future<void> write(String keyRef, String secret) async {}
  @override
  Future<void> delete(String keyRef) async {}
  @override
  Future<bool> has(String keyRef) async => true;
}

class _Images extends ImageService {
  _Images(AppDatabase db, this.store)
    : super(
        backends: {},
        providers: ProviderRepo(db),
        keys: _Keys(),
        attachments: store,
      );
  final AttachmentStore store;
  final requests = <ImageRequest>[];
  Object? failure;
  Completer<ImageCapabilities?>? delayedCaps;
  @override
  Future<ImageCapabilities?> capabilitiesFor(String modelRef) async {
    if (delayedCaps != null) return delayedCaps!.future;
    return modelRef == 'p/other'
        ? const ImageCapabilities(aspectRatios: ['1:1'], maxReferences: 4)
        : const ImageCapabilities(
            sizes: ['1024x1024'],
            qualities: [ImageQuality.auto, ImageQuality.high],
            supportsMask: true,
            maxReferences: 4,
          );
  }

  @override
  Stream<ImageServiceEvent> generate(
    ImageRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    requests.add(req);
    final error = failure;
    if (error is LlmError) {
      yield ImageServiceError(error);
      return;
    }
    if (error != null) throw error;
    final id = await store.save(
      bytes: Uint8List.fromList([9]),
      mime: 'image/png',
    );
    yield ImageSaved(
      SavedImage(fileId: id, mime: 'image/png', index: 0, text: 'Narration'),
    );
  }
}

class _Titles extends Fake implements LlmService {
  final requests = <ChatTurnRequest>[];
  final tokens = <LlmCancelToken?>[];
  bool fail = false;
  Completer<void>? gate;
  final entered = Completer<void>();
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    requests.add(req);
    tokens.add(cancel);
    if (!entered.isCompleted) entered.complete();
    await gate?.future;
    if (fail) {
      yield const StreamError(LlmError(LlmErrorKind.unknown, 'Title failed'));
      return;
    }
    yield const TextDelta('A title');
    yield const StreamDone(FinishReason.stop);
  }
}

class _Models extends ProvidersController {
  @override
  Future<ProvidersState> build() async => ProvidersState(
    models: [
      ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'm',
        displayName: 'M',
        caps: const ent.ModelCapabilities(imageGen: true),
      ),
      ent.Model(
        id: 'other',
        providerId: 'p',
        apiName: 'other',
        displayName: 'Other',
        caps: const ent.ModelCapabilities(imageGen: true),
        lastUsedAt: 100,
      ),
    ],
  );
  @override
  Future<void> markModelUsed(String modelRef) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late AppDatabase db;
  late AttachmentStore store;
  late _Images images;
  late _Titles titles;
  late ProviderContainer container;
  setUp(() async {
    root = Directory.systemTemp.createTempSync('draw-owner-');
    PathProviderPlatform.instance = _Paths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    store = AttachmentStore(db);
    images = _Images(db, store);
    titles = _Titles();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        imageServiceProvider.overrideWithValue(images),
        llmServiceProvider.overrideWithValue(titles),
        providersControllerProvider.overrideWith(_Models.new),
      ],
    );
    await container.read(providersControllerProvider.future);
    final providers = container.read(providerRepoProvider);
    await providers.upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'Provider',
        kind: ProviderKind.openai,
        baseUrl: 'https://example.test',
        keyRef: 'k',
      ),
    );
    await providers.upsertModel(
      const ent.Model(
        id: 'title',
        providerId: 'p',
        apiName: 'title',
        displayName: 'Small title model',
      ),
    );
  });
  tearDown(() async {
    await pumpMicrotasks();
    container.dispose();
    await db.close();
    await root.delete(recursive: true);
  });
  DrawController controller() =>
      container.read(drawControllerProvider.notifier);
  Future<void> prepare() async {
    unawaited(controller().setModel('p/m'));
    controller().setPrompt('Visible prompt');
    await pumpMicrotasks();
  }

  for (final background in [false, true]) {
    test('XC-66.5 Draw cancels deleted title background=$background', () async {
      await prepare();
      await container.read(titleModelRefProvider.notifier).set('p/title');
      final gate = titles.gate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      final session = controller().currentSessionId;
      await controller().generate();
      await titles.entered.future.timeout(const Duration(seconds: 5));
      if (background) controller().newCanvas();
      expect(titles.tokens.single!.isCancelled, isFalse);
      final deleting = container
          .read(drawHistoryProvider.notifier)
          .deleteSession(session);
      expect(titles.tokens.single!.isCancelled, isTrue);
      await deleting;
      gate.complete();
      await pumpMicrotasks();
      expect(await DrawingsRepo(db).forSession(session), isEmpty);
    });
  }

  // DRAW-47 A (owner, 2026-11-30): a generation left running names its own
  // drawing when its picture arrives, from that drawing's prompts.
  for (final leave in ['New canvas', 'History']) {
    test('a generation left for $leave names its own drawing', () async {
      await prepare();
      await container.read(titleModelRefProvider.notifier).set('p/title');
      const older = 'older';
      if (leave == 'History') {
        await DrawingsRepo(db).insert(
          const Drawing(
            id: 'older-900.0',
            sessionId: older,
            prompt: 'An older prompt',
            modelRef: 'p/m',
            attachmentId: 'none',
            createdAt: 900,
            size: 'auto',
            request: {'prompt': 'An older prompt', 'n': 1},
            sessionTitle: 'Older title',
          ),
        );
      }
      final session = controller().currentSessionId;
      final generating = controller().generate();
      switch (leave) {
        case 'New canvas':
          controller().newCanvas();
        case 'History':
          await controller().openSession(older);
      }
      await generating;
      await titles.entered.future.timeout(const Duration(seconds: 5));
      await pumpMicrotasks();
      expect(await DrawingsRepo(db).sessionTitle(session), 'A title');
      expect(titles.requests, hasLength(1));
      expect(controller().currentSessionId, isNot(session));
      if (leave == 'History') {
        expect(await DrawingsRepo(db).sessionTitle(older), 'Older title');
      }
    });
  }

  test('XC-66.5 Draw pending delete and Undo do not resume title', () async {
    await prepare();
    await container.read(titleModelRefProvider.notifier).set('p/title');
    final gate = titles.gate = Completer<void>();
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
    });
    final session = controller().currentSessionId;
    await controller().generate();
    await titles.entered.future.timeout(const Duration(seconds: 5));
    (controller() as dynamic).cancelSessionWork(session);
    controller().newCanvas();
    await controller().openSession(session);
    expect(titles.tokens.single!.isCancelled, isTrue);
    gate.complete();
    await pumpMicrotasks();
    expect(await DrawingsRepo(db).sessionTitle(session), isEmpty);
    expect(titles.requests, hasLength(1));
  });

  for (final error in [
    const LlmError(
      LlmErrorKind.authInvalid,
      '{"provider":"secret diagnostic"}',
    ),
    StateError('DioException: private detail'),
    const LlmError(LlmErrorKind.cancelled, 'cancelled by user'),
  ]) {
    test(
      'Draw presents typed or thrown failure safely (${error.runtimeType}: $error)',
      () async {
        await prepare();
        images.failure = error;
        await controller().generate();
        final failure = container
            .read(drawControllerProvider)
            .attempts
            .single
            .failure;
        final l10n = lookupAppLocalizations(const Locale('zh'));
        expect(
          drawFailureLabel(l10n, failure),
          error is LlmError && error.kind == LlmErrorKind.cancelled
              ? null
              : error is LlmError
              ? l10n.errorAuth
              : l10n.errorGeneral,
        );
        expect(container.read(drawControllerProvider).generating, isFalse);
      },
    );
  }

  test(
    'Retry replaces a deleted model and drops incompatible options',
    () async {
      await prepare();
      await controller().generate();
      final original = container.read(drawControllerProvider).attempts.single;
      final removed = original.copyWith(
        request: ImageRequest(
          modelRef: 'deleted/model',
          prompt: original.request.prompt,
          size: '4096x4096',
          quality: ImageQuality.high,
        ),
      );
      controller().state = controller().state.copyWith(attempts: [removed]);
      unawaited(controller().setModel('p/other'));
      await pumpMicrotasks();
      await controller().regenerate(removed);
      expect(images.requests.last.modelRef, 'p/other');
      expect(images.requests.last.size, isNull);
      expect(images.requests.last.mask, isNull);
      expect(images.requests.last.quality, ImageQuality.auto);
      expect(images.requests.last.prompt, original.request.prompt);
      expect(
        container.read(drawControllerProvider).attempts.single.failure,
        isNull,
      );
    },
  );

  ImageRequest removedEdit() => ImageRequest(
    modelRef: 'deleted/model',
    prompt: 'retry',
    quality: ImageQuality.high,
    size: '4096x4096',
    references: [
      for (var i = 0; i < 3; i++)
        ReferenceImage(bytes: Uint8List.fromList([i]), mime: 'image/png'),
    ],
  );

  test('deleted-model retry waits for replacement caps and refuses references '
      'it cannot take', () async {
    await prepare();
    await controller().generate();
    final original = container.read(drawControllerProvider).attempts.single;
    final removed = original.copyWith(request: removedEdit());
    controller().state = controller().state.copyWith(attempts: [removed]);
    images.delayedCaps = Completer<ImageCapabilities?>();
    final retry = controller().regenerate(removed);
    await pumpMicrotasks();
    expect(images.requests, hasLength(1));
    images.delayedCaps!.complete(
      const ImageCapabilities(aspectRatios: ['1:1'], maxReferences: 1),
    );
    await retry;
    final state = container.read(drawControllerProvider);
    expect(images.requests, hasLength(1), reason: 'nothing is sent');
    expect(state.attempts.single.versions, isEmpty, reason: 'no version');
    expect(state.attempts.single.request.references, hasLength(3));
    expect(state.generating, isFalse);
    expect(state.draft.modelRef, 'p/m', reason: 'the replacement stays');
    final errors = container
        .read(notificationServiceProvider)
        .where((notice) => notice.level == NotificationLevel.error);
    // Not the tooltip's "doesn't support": the retry stopped, and what to do
    // (owner requests 2026-11-14 item 2, row 40).
    final l10n = container.read(appLocalizationsProvider);
    expect(errors.map((notice) => notice.message), [
      l10n.drawRetryReferenceUnsupported,
    ]);
  });

  test('deleted-model retry sends every reference to a replacement that edits '
      'and drops stale options', () async {
    await prepare();
    await controller().generate();
    final original = container.read(drawControllerProvider).attempts.single;
    final removed = original.copyWith(request: removedEdit());
    controller().state = controller().state.copyWith(attempts: [removed]);
    images.delayedCaps = Completer<ImageCapabilities?>();
    final retry = controller().regenerate(removed);
    await pumpMicrotasks();
    images.delayedCaps!.complete(
      const ImageCapabilities(aspectRatios: ['1:1'], maxReferences: 4),
    );
    await retry;
    final request = images.requests.last;
    expect(images.requests, hasLength(2));
    expect(request.modelRef, 'p/m');
    expect(request.quality, ImageQuality.auto);
    expect(request.mask, isNull);
    expect(request.references, hasLength(3));
    expect(request.size, isNull);
    expect(request.aspectRatio, isNull);
    expect(request.imageSize, isNull);
  });

  test(
    'changing canvas while replacement caps load prevents retry dispatch',
    () async {
      await prepare();
      await controller().generate();
      final removed = container
          .read(drawControllerProvider)
          .attempts
          .single
          .copyWith(
            request: const ImageRequest(
              modelRef: 'deleted/model',
              prompt: 'retry',
            ),
          );
      controller().state = controller().state.copyWith(attempts: [removed]);
      images.delayedCaps = Completer<ImageCapabilities?>();
      final retry = controller().regenerate(removed);
      await pumpMicrotasks();
      controller().newCanvas();
      images.delayedCaps!.complete(
        const ImageCapabilities(sizes: ['1024x1024']),
      );
      await retry;
      expect(images.requests, hasLength(1));
      expect(container.read(drawControllerProvider).attempts, isEmpty);
    },
  );

  test(
    'Stop during retry preparation prevents late generation dispatch',
    () async {
      await prepare();
      await controller().generate();
      final removed = container
          .read(drawControllerProvider)
          .attempts
          .single
          .copyWith(
            request: const ImageRequest(
              modelRef: 'deleted/model',
              prompt: 'retry',
            ),
          );
      controller().state = controller().state.copyWith(attempts: [removed]);
      images.delayedCaps = Completer<ImageCapabilities?>();
      final retry = controller().regenerate(removed);
      await pumpMicrotasks();
      expect(container.read(drawControllerProvider).generating, isTrue);
      controller().stop();
      images.delayedCaps!.complete(
        const ImageCapabilities(sizes: ['1024x1024']),
      );
      await retry;
      expect(images.requests, hasLength(1));
      expect(container.read(drawControllerProvider).generating, isFalse);
      expect(
        container.read(drawControllerProvider).attempts.single.candidates,
        hasLength(1),
      );
    },
  );

  for (final kind in ['google', 'native', 'compatible']) {
    test(
      'loaded fallback Auto stays off the $kind wire and persisted request',
      () async {
        await prepare();
        await controller().generate();
        final removed = container
            .read(drawControllerProvider)
            .attempts
            .single
            .copyWith(
              request: const ImageRequest(
                modelRef: 'deleted/model',
                prompt: 'retry',
              ),
            );
        controller().state = controller().state.copyWith(attempts: [removed]);
        final ratio = kind == 'google';
        images.delayedCaps = Completer<ImageCapabilities?>()
          ..complete(
            ratio
                ? const ImageCapabilities(
                    aspectRatios: ['1:1'],
                    imageSizes: ['1K'],
                  )
                : const ImageCapabilities(sizes: ['1024x1024']),
          );
        await controller().setModel('p/other');
        await controller().regenerate(removed);
        final request = images.requests.last;
        expect(request.size, isNull);
        expect(request.aspectRatio, isNull);
        expect(request.imageSize, isNull);
        final rows = await DrawingsRepo(
          db,
        ).forSession(controller().currentSessionId);
        final retried = rows.singleWhere((row) => row.parentId != null);
        for (final key in ['size', 'aspectRatio', 'imageSize']) {
          expect(retried.request[key], isNull);
        }
        Map<String, dynamic>? body;
        final dio = Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (o, h) async {
                Object? data = o.data;
                if (data is Stream<List<int>>) {
                  data = utf8.decode(
                    await data.fold<List<int>>([], (a, b) => a..addAll(b)),
                  );
                }
                body = jsonDecode(data as String) as Map<String, dynamic>;
                h.reject(DioException(requestOptions: o, message: 'captured'));
              },
            ),
          );
        final ImageBackend backend = switch (kind) {
          'google' => GoogleImageBackend(dio: dio),
          'native' => OpenAiImageBackend(dio: dio),
          _ => OpenAiCompatibleImageBackend(dio: dio),
        };
        await backend
            .generate(
              request.copyWith(
                endpoint: ImageEndpoint.images,
                paramStyle: ratio
                    ? ImageParamStyle.imageConfig
                    : ImageParamStyle.size,
              ),
              const ProviderCredentials(
                apiKey: 'key',
                baseUrl: 'https://fake.invalid',
              ),
              cancelToken: CancelToken(),
            )
            .toList();
        expect(body, isNotNull);
        expect(body!.containsKey('size'), isFalse);
        expect(body!.containsKey('imageConfig'), isFalse);
        if (ratio) {
          expect(
            (body!['generationConfig'] as Map).containsKey('imageConfig'),
            isFalse,
          );
        }
      },
    );
  }

  test(
    'mask follows the second image and survives removal of another image',
    () async {
      await prepare();
      final first = ReferenceImage(
        bytes: Uint8List.fromList([1]),
        mime: 'image/png',
      );
      final second = ReferenceImage(
        bytes: Uint8List.fromList([2]),
        mime: 'image/png',
      );
      controller().addReference(first);
      controller().addReference(second);
      controller().setMask(Uint8List.fromList([3]), referenceIndex: 1);
      controller().removeReference(0);

      await controller().generate();

      expect(images.requests.single.references.single.bytes, [2]);
      expect(images.requests.single.mask, [3]);
    },
  );

  test('mask image is sent first when several references remain', () async {
    await prepare();
    controller().addReference(
      ReferenceImage(bytes: Uint8List.fromList([1]), mime: 'image/png'),
    );
    controller().addReference(
      ReferenceImage(bytes: Uint8List.fromList([2]), mime: 'image/png'),
    );
    controller().setMask(Uint8List.fromList([3]), referenceIndex: 1);

    await controller().generate();

    expect(images.requests.single.references.map((r) => r.bytes.single), [
      2,
      1,
    ]);
  });

  test(
    'agent snapshot and narration survive reload and retry without polluting visible prompt',
    () async {
      await prepare();
      await container
          .read(agentsProvider.notifier)
          .save(
            const Agent(
              id: 'a',
              name: 'A',
              surface: AgentSurface.draw,
              promptPrefix: 'Instruction',
            ),
          );
      await container.read(drawAgentIdProvider.notifier).set('a');
      await controller().generate();
      final session = controller().currentSessionId;
      controller().newCanvas();
      await controller().openSession(session);
      final attempt = container.read(drawControllerProvider).attempts.single;
      await container.read(agentsProvider.notifier).delete('a');

      await controller().regenerate(attempt);

      expect(images.requests.last.prompt, 'Visible prompt');
      expect(images.requests.last.agentInstruction, 'Instruction');
      expect(attempt.candidates.single.text, 'Narration');
    },
  );

  test(
    'title uses the Title model with reasoning off and a short cap',
    () async {
      await prepare();
      await container.read(titleModelRefProvider.notifier).set('p/title');

      await controller().generate();
      await pumpMicrotasks();

      expect(titles.requests.single.modelRef, 'p/title');
      expect(titles.requests.single.reasoningEnabled, false);
      expect(titles.requests.single.maxOutputTokens, 128);
      expect(
        await DrawingsRepo(db).sessionTitle(controller().currentSessionId),
        'A title',
      );
    },
  );

  test('no Title model skips requests and warns once per new canvas', () async {
    await prepare();
    final first = controller().currentSessionId;
    await controller().generate();
    await pumpMicrotasks();
    await controller().generate();
    await pumpMicrotasks();
    expect(titles.requests, isEmpty);
    expect(await DrawingsRepo(db).sessionTitle(first), isEmpty);
    var notices = container.read(notificationServiceProvider);
    expect(notices, hasLength(1));
    expect(notices.single.level, NotificationLevel.warning);
    expect(notices.single.action, NotificationAction.generalSettings);
    expect(
      container.read(notificationServiceProvider.notifier).pendingToast,
      isNotNull,
    );
    controller().newCanvas();
    controller().setPrompt('Another picture');
    await controller().generate();
    await pumpMicrotasks();
    notices = container.read(notificationServiceProvider);
    expect(notices, hasLength(2));
    expect(notices.map((notice) => notice.dedupeKey).toSet(), hasLength(2));
  });

  test(
    'deleted Title model skips requests and warns once per new canvas',
    () async {
      await prepare();
      await container.read(titleModelRefProvider.notifier).set('p/title');
      await container.read(providerRepoProvider).deleteModel('title');
      await controller().generate();
      await pumpMicrotasks();
      await controller().generate();
      await pumpMicrotasks();
      expect(titles.requests, isEmpty);
      expect(container.read(notificationServiceProvider), hasLength(1));
      controller().newCanvas();
      controller().setPrompt('A new canvas');
      await controller().generate();
      await pumpMicrotasks();
      expect(titles.requests, isEmpty);
      expect(container.read(notificationServiceProvider), hasLength(2));
    },
  );

  test(
    'a failed Draw title is not requested again after later images',
    () async {
      await prepare();
      await container.read(titleModelRefProvider.notifier).set('p/title');
      titles.fail = true;
      await controller().generate();
      await pumpMicrotasks();
      await controller().generate();
      await pumpMicrotasks();
      expect(titles.requests, hasLength(1));
    },
  );

  for (final switchTo in ['New', 'History']) {
    test(
      'a successful pending Draw title survives switching to $switchTo',
      () async {
        await prepare();
        await container.read(titleModelRefProvider.notifier).set('p/title');
        final repo = DrawingsRepo(db);
        if (switchTo == 'History') {
          final file = await store.save(
            bytes: Uint8List.fromList([1]),
            mime: 'image/png',
          );
          await repo.insert(
            Drawing(
              id: 'saved-b.0',
              sessionId: 'saved-b',
              prompt: 'Other canvas',
              modelRef: 'p/m',
              attachmentId: file,
              createdAt: 1,
            ),
          );
        }
        final gate = titles.gate = Completer<void>();
        addTearDown(() {
          if (!gate.isCompleted) gate.complete();
        });
        final original = controller().currentSessionId;
        await controller().generate();
        await titles.entered.future;
        expect(await repo.sessionTitle(original), isEmpty);
        if (switchTo == 'New') {
          controller().newCanvas();
        } else {
          await controller().openSession('saved-b');
        }
        final displayed = controller().currentSessionId;
        expect(displayed, isNot(original));
        gate.complete();
        await pumpMicrotasks();
        expect(await repo.sessionTitle(original), 'A title');
        expect(await repo.sessionTitle(displayed), isEmpty);
        expect(controller().currentSessionId, displayed);
        await controller().openSession(original);
        controller().setPrompt('Another drawing on the original canvas');
        await controller().generate();
        await pumpMicrotasks();
        expect(titles.requests, hasLength(1));
        expect(
          (await repo.forSession(
            original,
          )).map((drawing) => drawing.sessionTitle),
          everyElement('A title'),
        );
      },
    );
  }

  test(
    'an off-canvas title never replaces a manual name made while pending',
    () async {
      await prepare();
      await container.read(titleModelRefProvider.notifier).set('p/title');
      final gate = titles.gate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      final original = controller().currentSessionId;
      await controller().generate();
      await titles.entered.future;
      controller().newCanvas();
      final repo = DrawingsRepo(db);
      await repo.setSessionTitle(original, 'My canvas');
      gate.complete();
      await pumpMicrotasks();
      expect(await repo.sessionTitle(original), 'My canvas');
      expect(await repo.sessionTitle(controller().currentSessionId), isEmpty);
      expect(titles.requests, hasLength(1));
    },
  );

  test('an off-canvas title cannot recreate deleted drawings', () async {
    await prepare();
    await container.read(titleModelRefProvider.notifier).set('p/title');
    final gate = titles.gate = Completer<void>();
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
    });
    final original = controller().currentSessionId;
    await controller().generate();
    await titles.entered.future;
    controller().newCanvas();
    final repo = DrawingsRepo(db);
    await repo.deleteSession(original);
    gate.complete();
    await pumpMicrotasks();
    expect(await repo.forSession(original), isEmpty);
    expect(await repo.sessionTitle(controller().currentSessionId), isEmpty);
    expect(titles.requests, hasLength(1));
  });

  test('setting a Title model can name the current unnamed canvas', () async {
    await prepare();
    await controller().generate();
    await pumpMicrotasks();
    await container.read(titleModelRefProvider.notifier).set('p/title');
    await controller().generate();
    await pumpMicrotasks();
    expect(titles.requests.single.modelRef, 'p/title');
    expect(container.read(notificationServiceProvider), hasLength(1));
  });

  test('model switch clears hidden unsupported options', () async {
    await prepare();
    controller().setQuality(ImageQuality.high);
    controller().setSize('1024x1024');

    unawaited(controller().setModel('p/other'));
    await pumpMicrotasks();

    final draft = container.read(drawControllerProvider).draft;
    expect(draft.quality, ImageQuality.auto);
    expect(draft.size, isNull);
  });

  test(
    'deleted model falls back to a valid recent image model with notice',
    () async {
      await prepare();

      await controller().restoreModel('p/deleted');

      final state = container.read(drawControllerProvider);
      expect(state.draft.modelRef, 'p/m');
      expect(state.modelUnavailable, true);
    },
  );

  test(
    'retry chain is placed by failed first attempt instead of successful retry',
    () async {
      await prepare();
      final repo = DrawingsRepo(db);
      for (final item in [('200', '100', 300), ('150', null, 200)]) {
        final id = await store.save(
          bytes: Uint8List.fromList([1]),
          mime: 'image/png',
        );
        await repo.insert(
          Drawing(
            id: '${item.$1}.0',
            parentId: item.$2,
            sessionId: 'saved',
            prompt: 'visible',
            modelRef: 'p/m',
            attachmentId: id,
            createdAt: item.$3,
          ),
        );
      }

      await controller().openSession('saved');

      expect(container.read(drawControllerProvider).attempts.map((a) => a.id), [
        '100',
        '150',
      ]);
    },
  );

  test(
    'Draw deletion releases only its occurrences after reference recount',
    () async {
      await prepare();
      controller().addReference(
        ReferenceImage(bytes: Uint8List.fromList([1]), mime: 'image/png'),
      );
      await controller().generate();
      final session = controller().currentSessionId;
      final row = (await DrawingsRepo(db).forSession(session)).single;
      final id = (row.request['referenceIds'] as List).single as String;
      await container
          .read(settingsRepoProvider)
          .setString('translate.imageHistory', '[{"att":"$id"}]');
      await store.recountReferences();

      await container.read(drawHistoryProvider.notifier).deleteSession(session);

      expect((await store.metadata(id))?.refCount, 1);
      expect(await store.bytesOf(id), [1]);
    },
  );
}
