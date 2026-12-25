import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/core/remote_endpoint.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/draw/draw_controller.dart'
    show DrawBackendFailure, drawFailureLabel;
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/image/image_backend.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// path_provider stub so AttachmentStore.save() can write files in tests.
class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

/// A backend that yields one result per requested candidate (honors req.n, so
/// it works whether the service fans out or asks for native n).
class _FakeBackend implements ImageBackend {
  _FakeBackend({this.failWith});
  final LlmError? failWith;
  int generateCalls = 0;
  final List<int> requestedN = [];

  @override
  ProviderKind get kind => ProviderKind.openAiCompatible;

  final List<String> seenModelRefs = [];

  @override
  Stream<ImageGenEvent> generate(
    ImageRequest req,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    generateCalls++;
    requestedN.add(req.n);
    seenModelRefs.add(req.modelRef);
    if (failWith != null) {
      yield ImageGenError(failWith!);
      yield const ImageGenDone();
      return;
    }
    for (var i = 0; i < req.n; i++) {
      yield ImageResult(
        GeneratedImage(bytes: Uint8List.fromList([i + 1]), mime: 'image/png'),
        i,
      );
    }
    yield const ImageGenDone();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late ProviderRepo repo;
  late SecureKeyStore keys;
  late AttachmentStore attachments;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    final dir = Directory.systemTemp.createTempSync('imgsvc');
    addTearDown(() => dir.delete(recursive: true));
    PathProviderPlatform.instance = _FakePathProvider(dir.path);
    db = AppDatabase(NativeDatabase.memory());
    repo = ProviderRepo(db);
    keys = KeyringSecureKeyStore();
    attachments = AttachmentStore(db);
    await repo.upsertProvider(
      const Provider(
        id: 'p1',
        name: 'Gateway',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://gateway.example.com',
        keyRef: 'p1.key',
      ),
    );
    await repo.upsertModel(
      const Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'gateway/google/gemini-3-pro-image-preview',
        displayName: 'Gemini Image',
        // no native batch => service fans out for n.
        caps: ModelCapabilities(
          imageGen: true,
          imageEdit: true,
          imageEndpoint: ImageEndpoint.images,
          imageNativeBatch: false,
        ),
      ),
    );
    await repo.upsertModel(
      const Model(
        id: 'm2',
        providerId: 'p1',
        apiName: 'openai/openai/gpt-image-2',
        displayName: 'GPT Image',
        // native batch => single call with n passed through.
        caps: ModelCapabilities(
          imageGen: true,
          imageEdit: true,
          imageEndpoint: ImageEndpoint.images,
          imageNativeBatch: true,
        ),
      ),
    );
    await keys.write('p1.key', 'sk-test');
  });
  tearDown(() => db.close());

  ImageRequest req({int n = 1, String model = 'p1/m1'}) =>
      ImageRequest(modelRef: model, prompt: 'a cat', n: n);

  for (final url in [
    'HTTP:///evil.example/..',
    'HTTP:///evil.example/../localhost',
  ]) {
    test(
      'REG109 Draw refuses stored poisoned endpoint before calling its backend $url',
      () async {
        await repo.upsertProvider(
          Provider(
            id: 'p1',
            name: 'Gateway',
            kind: ProviderKind.openAiCompatible,
            baseUrl: url,
            keyRef: 'p1.key',
          ),
        );
        final backend = _FakeBackend();
        final service = ImageService(
          backends: {ProviderKind.openAiCompatible: backend},
          providers: repo,
          keys: keys,
          attachments: attachments,
        );
        await expectLater(
          service.generate(req()).toList(),
          throwsA(isA<EndpointSecurityException>()),
        );
        expect(backend.generateCalls, 0);
      },
    );
  }

  test(
    'fans out n parallel calls for a chat-endpoint model; saves each',
    () async {
      final backend = _FakeBackend();
      final service = ImageService(
        backends: {ProviderKind.openAiCompatible: backend},
        providers: repo,
        keys: keys,
        attachments: attachments,
      );

      final events = await service.generate(req(n: 4)).toList();
      final saved = events.whereType<ImageSaved>().toList();

      expect(backend.generateCalls, 4); // fanned out
      expect(backend.requestedN, [1, 1, 1, 1]); // each single-image
      expect(saved.length, 4);
      // candidate indices are re-numbered 0..3 across the fan-out
      expect(saved.map((s) => s.image.index).toSet(), {0, 1, 2, 3});
      // each result was persisted to the attachment store
      for (final s in saved) {
        expect(await attachments.bytesOf(s.image.fileId), isNotNull);
      }
      expect(events.last, isA<ImageServiceDone>());
    },
  );

  test(
    'native n (images endpoint): a single call with n passed through',
    () async {
      final backend = _FakeBackend();
      final service = ImageService(
        backends: {ProviderKind.openAiCompatible: backend},
        providers: repo,
        keys: keys,
        attachments: attachments,
      );

      final events = await service.generate(req(n: 3, model: 'p1/m2')).toList();
      expect(backend.generateCalls, 1); // NOT fanned out
      expect(backend.requestedN, [3]); // n passed through
      expect(events.whereType<ImageSaved>().length, 3);
      // Regression: the backend must receive the resolved API name, NOT the
      // model's DB id. The gateway 401s ("team_model_access_denied ... Tried to
      // access <dbid>") when the numeric id leaks through instead of apiName.
      expect(backend.seenModelRefs.single, 'p1/openai/openai/gpt-image-2');
    },
  );

  test('missing key => authInvalid, no calls', () async {
    await keys.delete('p1.key');
    final backend = _FakeBackend();
    final service = ImageService(
      backends: {ProviderKind.openAiCompatible: backend},
      providers: repo,
      keys: keys,
      attachments: attachments,
    );
    final events = await service.generate(req()).toList();
    expect(
      events.whereType<ImageServiceError>().single.error.kind,
      LlmErrorKind.authInvalid,
    );
    expect(backend.generateCalls, 0);
  });

  test(
    'cleared compatible image destination fails before calling its backend',
    () async {
      await repo.upsertProvider(
        const Provider(
          id: 'p1',
          name: 'Gateway',
          kind: ProviderKind.openAiCompatible,
          baseUrl: '',
          keyRef: 'p1.key',
        ),
      );
      final backend = _FakeBackend();
      final service = ImageService(
        backends: {ProviderKind.openAiCompatible: backend},
        providers: repo,
        keys: keys,
        attachments: attachments,
      );
      final events = await service.generate(req()).toList();
      expect(
        events.whereType<ImageServiceError>().single.error.kind,
        LlmErrorKind.badRequest,
      );
      expect(backend.generateCalls, 0);
    },
  );

  for (final url in ['', 'api.openai.com', 'https://']) {
    test(
      'DRAW26 Generate names a missing or malformed Base URL "$url"',
      () async {
        await repo.upsertProvider(
          Provider(
            id: 'p1',
            name: 'Gateway',
            kind: ProviderKind.openAiCompatible,
            baseUrl: url,
            keyRef: 'p1.key',
          ),
        );
        final backend = _FakeBackend();
        final service = ImageService(
          backends: {ProviderKind.openAiCompatible: backend},
          providers: repo,
          keys: keys,
          attachments: attachments,
        );
        final events = await service.generate(req()).toList();
        final error = events.whereType<ImageServiceError>().single.error;
        expect(error.providerCode, 'invalid_base_url');
        expect(backend.generateCalls, 0);
        for (final language in ['en', 'zh']) {
          final l10n = await AppLocalizations.delegate.load(Locale(language));
          expect(
            drawFailureLabel(l10n, DrawBackendFailure(error)),
            l10n.providerBaseUrlInvalid,
          );
        }
        // Capabilities still load; only a request needs a usable address.
        expect(
          await service.capabilitiesFor('p1/m1'),
          url.isEmpty ? isNull : isNotNull,
        );
      },
    );
  }

  test('no backend for provider kind => badRequest', () async {
    final service = ImageService(
      backends: const {}, // none registered
      providers: repo,
      keys: keys,
      attachments: attachments,
    );
    final events = await service.generate(req()).toList();
    expect(
      events.whereType<ImageServiceError>().single.error.kind,
      LlmErrorKind.badRequest,
    );
  });

  test('backend error is surfaced and terminates', () async {
    final backend = _FakeBackend(
      failWith: const LlmError(LlmErrorKind.rateLimited, 'slow down'),
    );
    final service = ImageService(
      backends: {ProviderKind.openAiCompatible: backend},
      providers: repo,
      keys: keys,
      attachments: attachments,
    );
    final events = await service.generate(req(n: 2)).toList();
    expect(
      events.whereType<ImageServiceError>().first.error.kind,
      LlmErrorKind.rateLimited,
    );
    expect(events.last, isA<ImageServiceDone>());
  });

  test(
    'pre-migration model (empty image params) heals from name inference',
    () async {
      // A model flagged imageGen but with NO stored size/aspect lists — the state
      // of every model saved before those fields existed. capabilitiesFor must
      // still surface the family-default options so the Draw UI is not empty.
      await repo.upsertModel(
        const Model(
          id: 'legacy',
          providerId: 'p1',
          apiName: 'openai/openai/gpt-image-2',
          displayName: 'Legacy GPT Image',
          caps: ModelCapabilities(imageGen: true, imageEdit: true), // no params
        ),
      );
      final service = ImageService(
        backends: {ProviderKind.openAiCompatible: _FakeBackend()},
        providers: repo,
        keys: keys,
        attachments: attachments,
      );
      final caps = await service.capabilitiesFor('p1/legacy');
      expect(caps, isNotNull);
      // gpt-image family heals to Images-API concrete sizes.
      expect(caps!.sizes, contains('1024x1024'));
      expect(caps.nativeMultiN, isTrue);
    },
  );

  test('legacy gemini image model heals to aspect-ratio options', () async {
    await repo.upsertModel(
      const Model(
        id: 'legacygem',
        providerId: 'p1',
        apiName: 'gateway/google/gemini-3-pro-image-preview',
        displayName: 'Legacy Gemini Image',
        caps: ModelCapabilities(imageGen: true, imageEdit: true),
      ),
    );
    final service = ImageService(
      backends: {ProviderKind.openAiCompatible: _FakeBackend()},
      providers: repo,
      keys: keys,
      attachments: attachments,
    );
    final caps = await service.capabilitiesFor('p1/legacygem');
    expect(caps!.usesAspectRatio, isTrue);
    expect(caps.aspectRatios, contains('16:9'));
  });
}
