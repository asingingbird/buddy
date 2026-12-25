import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/search/key_health.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:buddy/services/image/openai_image_backend.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/search/engine_health_provider.dart';
import 'package:buddy/services/search/search_service_provider.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/speech/cloud/adapters/elevenlabs_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _FailingRestore extends DrawController {
  @override
  DrawState build() => const DrawState();

  @override
  Future<void> restoreModel(String? preferred) async {
    throw StateError('capability lookup failed');
  }
}

Future<void> _until(bool Function() done) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!done() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(done(), isTrue, reason: 'expected asynchronous outcome within 5s');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late HttpServer server;
  late HttpServer destinationServer;
  late String base;
  late String destination;
  late List<String> requests;
  late int forwarded;
  late AppDatabase db;
  late ProviderContainer scope;
  late Directory root;
  late ImageService images;
  late AppLocalizations l10n;
  late HttpOverrides? previousHttpOverrides;

  setUp(() async {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null; // These tests exercise actual local sockets.
    FlutterSecureStorage.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('review-network-');
    PathProviderPlatform.instance = _Paths(root.path);
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    destinationServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    destination = 'http://127.0.0.1:${destinationServer.port}';
    forwarded = 0;
    requests = [];
    destinationServer.listen((request) async {
      forwarded++;
      await request.response.close();
    });
    server.listen((request) async {
      requests.add(request.uri.path);
      await request.drain<void>();
      if (request.uri.path == '/fallback') {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          '{"web":{"results":[{"title":"Fallback","url":"https://example.com","description":"Result"}]}}',
        );
      } else {
        request.response.statusCode = 302;
        request.response.headers.set(
          'location',
          '$destination/private/path?api_key=hidden',
        );
      }
      await request.response.close();
    });
    db = AppDatabase(NativeDatabase.memory());
    final keys = KeyringSecureKeyStore();
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
    images = ImageService(
      backends: {ProviderKind.openai: OpenAiImageBackend()},
      providers: ProviderRepo(db),
      keys: keys,
      attachments: AttachmentStore(db),
    );
    scope = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(keys),
        appLocalizationsProvider.overrideWithValue(l10n),
        imageServiceProvider.overrideWithValue(images),
      ],
    );
    scope.read(notificationServiceProvider);
    await keys.write('image.key', 'SECRET-KEY');
    await ProviderRepo(db).upsertProvider(
      ent.Provider(
        id: 'p',
        name: 'Images',
        kind: ProviderKind.openai,
        baseUrl: base,
        keyRef: 'image.key',
      ),
    );
    await ProviderRepo(db).upsertModel(
      const ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'gpt-image-1',
        displayName: 'Image',
        caps: ent.ModelCapabilities(
          imageGen: true,
          imageEndpoint: ImageEndpoint.images,
        ),
      ),
    );
  });
  tearDown(() async {
    HttpOverrides.global = previousHttpOverrides;
    scope.dispose();
    await db.close();
    await server.close(force: true);
    await destinationServer.close(force: true);
    await root.delete(recursive: true);
  });

  Future<void> searchConfig() async {
    final config = scope.read(searchConfigRepoProvider);
    await config.setEngineOrder([
      'tavily',
      'brave',
      'exa',
      'parallel',
      'perplexity',
    ]);
    await config.addKey('tavily', 'first-key');
    await config.addKey('tavily', 'second-key');
    await config.addKey('brave', 'fallback-key');
    await config.setBaseUrl('tavily', '$base/redirect');
    await config.setOverrideEnabled('tavily', true);
    await config.setBaseUrl('brave', '$base/fallback');
    await config.setOverrideEnabled('brave', true);
  }

  test(
    'REG167 concurrent redirected search warns once and keeps engine fallback',
    () async {
      await searchConfig();
      final service = scope.read(searchServiceProvider);
      final outcomes = await Future.wait(
        List.generate(3, (_) => service.run('query')),
      );
      expect(
        outcomes.every((outcome) => outcome.ok && outcome.engineId == 'brave'),
        isTrue,
      );
      await _until(() => scope.read(notificationServiceProvider).isNotEmpty);
      final notices = scope.read(notificationServiceProvider);
      expect(notices, hasLength(1));
      expect(notices.single.level, NotificationLevel.warning);
      expect(notices.single.dedupeKey, 'search.endpoint-refused.tavily');
      expect(
        notices.single.message,
        'Tavily: ${l10n.searchRedirectRefused(destination)}',
      );
      expect(notices.single.message, isNot(contains('hidden')));
      expect(notices.single.message, isNot(contains('/private')));
      expect(requests.where((path) => path == '/redirect'), hasLength(3));
      expect(requests.where((path) => path == '/fallback'), hasLength(3));
      expect(forwarded, 0);
    },
  );

  test(
    'LLM-22.3 a keyless engine\'s refused redirect names no API key',
    () async {
      final config = scope.read(searchConfigRepoProvider);
      await config.setEngineOrder([
        'exa',
        'brave',
        'tavily',
        'parallel',
        'perplexity',
      ]);
      await config.addKey('brave', 'fallback-key');
      await config.setBaseUrl('exa', '$base/redirect');
      await config.setOverrideEnabled('exa', true);
      await config.setBaseUrl('brave', '$base/fallback');
      await config.setOverrideEnabled('brave', true);
      final outcome = await scope.read(searchServiceProvider).run('query');
      expect(outcome.ok, isTrue);
      expect(outcome.engineId, 'brave');
      await _until(() => scope.read(notificationServiceProvider).isNotEmpty);
      expect(
        scope.read(notificationServiceProvider).single.message,
        'Exa: ${l10n.searchRedirectRefusedKeyless(destination)}',
      );
      expect(forwarded, 0);
    },
  );

  // LLM-35 line 1: the key check's saved message didn't name the engine,
  // only its toast's short text did; a search's redirect warning names it in
  // both.
  test('REG167 key recheck explains refused redirect, naming the engine, and '
      'restores prior health', () async {
    await searchConfig();
    final health = scope.read(engineHealthProvider.notifier);
    final fp = keyFingerprint('first-key');
    health.report('tavily', fp, SearchErrorKind.authInvalid);
    await health.probeKey('tavily', 'first-key');
    await _until(
      () => scope
          .read(notificationServiceProvider)
          .any((notice) => notice.message.contains(destination)),
    );
    expect(health.healthOf(fp)?.status, KeyHealthStatus.authInvalid);
    final notice = scope.read(notificationServiceProvider).first;
    expect(
      notice.message,
      'Tavily: ${l10n.searchRedirectRefused(destination)}',
    );
    expect(notice.summary, 'Tavily: ${l10n.searchRedirectRefusedShort}');
    expect(forwarded, 0);
  });
  for (final language in ['en', 'zh']) {
    test(
      'REG170 saved refused Draw address stays editable and Generate explains refusal ($language)',
      () async {
        final localized = await AppLocalizations.delegate.load(
          Locale(language),
        );
        await ProviderRepo(db).upsertProvider(
          const ent.Provider(
            id: 'p',
            name: 'Images',
            kind: ProviderKind.openai,
            baseUrl: 'http://192.168.1.10:8080',
            keyRef: 'image.key',
          ),
        );
        await scope
            .read(settingsRepoProvider)
            .setString('draw.modelRef', 'p/m');
        expect(await images.capabilitiesFor('p/m'), isNull);
        final controller = scope.read(drawControllerProvider.notifier);
        await _until(
          () => scope.read(drawControllerProvider).draft.modelRef == 'p/m',
        );
        await controller.setModel('p/m');
        expect(scope.read(drawControllerProvider).capabilities, isNull);
        final store = AttachmentStore(db);
        final file = await store.save(
          bytes: Uint8List.fromList([1]),
          mime: 'image/png',
        );
        await DrawingsRepo(db).insert(
          Drawing(
            id: 'saved.0',
            sessionId: 'saved',
            prompt: 'Saved drawing',
            modelRef: 'p/m',
            attachmentId: file,
            createdAt: 1,
          ),
        );
        await controller.openSession('saved');
        expect(controller.currentSessionId, 'saved');
        expect(scope.read(drawControllerProvider).capabilities, isNull);
        expect(controller.hasPendingOperations, isFalse);
        controller.setPrompt('A new drawing');
        await controller.generate();
        await _until(() => !scope.read(drawControllerProvider).generating);
        expect(controller.hasPendingOperations, isFalse);
        final state = scope.read(drawControllerProvider);
        expect(
          drawFailureLabel(localized, state.attempts.last.failure!),
          localized.endpointInsecureRefused,
        );
        expect(state.draft.prompt, 'A new drawing');
        expect(requests, isEmpty);
      },
    );

    test(
      'REG171 Draw 302 reports origin-only redirect remedy ($language)',
      () async {
        final localized = await AppLocalizations.delegate.load(
          Locale(language),
        );
        await scope.read(providersControllerProvider.future);
        final controller = scope.read(drawControllerProvider.notifier);
        await _until(
          () => scope.read(drawControllerProvider).draft.modelRef == 'p/m',
        );
        await controller.setModel('p/m');
        controller.setPrompt('A drawing');
        await controller.generate();
        await _until(() => !scope.read(drawControllerProvider).generating);
        final failure = scope
            .read(drawControllerProvider)
            .attempts
            .single
            .failure!;
        expect(
          drawFailureLabel(localized, failure),
          localized.endpointRedirectRefused(destination),
        );
        expect(forwarded, 0);
      },
    );
  }

  test(
    'REG171 ElevenLabs voice redirect is an error, not an empty catalog',
    () async {
      await expectLater(
        ElevenLabsSpeechAdapter().listVoices(
          CloudSpeechConfig(
            baseUrl: base,
            apiKey: 'SECRET-KEY',
            apiName: 'eleven_multilingual_v2',
          ),
        ),
        throwsA(
          isA<LlmError>()
              .having(
                (error) => error.providerCode,
                'code',
                'endpoint_redirect',
              )
              .having(
                (error) => error.message,
                'destination origin',
                destination,
              ),
        ),
      );
      expect(requests, hasLength(1));
      expect(forwarded, 0);
    },
  );
  test(
    'REG170 session restore releases its operation when model lookup fails',
    () async {
      final file = await AttachmentStore(
        db,
      ).save(bytes: Uint8List.fromList([1]), mime: 'image/png');
      await DrawingsRepo(db).insert(
        Drawing(
          id: 'failure.0',
          sessionId: 'failure',
          prompt: 'Saved',
          modelRef: 'p/m',
          attachmentId: file,
          createdAt: 1,
        ),
      );
      final failingScope = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          drawControllerProvider.overrideWith(_FailingRestore.new),
        ],
      );
      addTearDown(failingScope.dispose);
      final controller = failingScope.read(drawControllerProvider.notifier);
      await expectLater(controller.openSession('failure'), throwsStateError);
      expect(controller.hasPendingOperations, isFalse);
    },
  );
}
