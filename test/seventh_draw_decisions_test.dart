import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart'
    show ChatController, ChatState, chatControllerProvider;
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/draw/draw_thumbnail.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/image/image_provider_error.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:buddy/services/image/openai_image_backend.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/growing_input_field.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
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

/// Every provider has a key except the one whose key reference is `none`.
class _Keys implements SecureKeyStore {
  @override
  Future<String?> read(String keyRef) async => keyRef == 'none' ? null : 'key';
  @override
  Future<void> write(String keyRef, String secret) async {}
  @override
  Future<void> delete(String keyRef) async {}
  @override
  Future<bool> has(String keyRef) async => keyRef != 'none';
}

/// The real service; [gate] holds a capability read open.
class _Images extends ImageService {
  _Images(AppDatabase db, Dio dio)
    : super(
        backends: {ProviderKind.openai: OpenAiImageBackend(dio: dio)},
        providers: ProviderRepo(db),
        keys: _Keys(),
        attachments: AttachmentStore(db),
      );
  Completer<void>? gate;
  @override
  Future<ImageCapabilities?> capabilitiesFor(String modelRef) async {
    await gate?.future;
    return super.capabilitiesFor(modelRef);
  }
}

class _EmptyChat extends ChatController {
  @override
  ChatState build() => const ChatState();
}

final _png = Uint8List.fromList(
  img.encodePng(
    img.Image(width: 8, height: 8)..clear(img.ColorRgb8(40, 90, 160)),
  ),
);
const _prompt = 'The same lighthouse at night, oil painting';

bool _sentModel(RequestOptions request, String model) =>
    (request.data as FormData).fields.any(
      (field) => field.key == 'model' && field.value == model,
    );

/// A real Draw stack (controller, ImageService, OpenAI backend) over a
/// recording HTTP adapter that answers nothing.
class _Env {
  _Env._(this.db, this.root, this.sent, this.images, this.container);

  static Future<_Env> create() async {
    final root = Directory.systemTemp.createTempSync('seventh-draw-');
    PathProviderPlatform.instance = _Paths(root.path);
    final db = AppDatabase(NativeDatabase.memory());
    final sent = <RequestOptions>[];
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            sent.add(options);
            handler.reject(
              DioException(
                requestOptions: options,
                type: DioExceptionType.connectionError,
                message: 'recorded',
              ),
            );
          },
        ),
      );
    final images = _Images(db, dio);
    final repo = ProviderRepo(db);
    for (final (id, keyRef) in [('p', 'k'), ('q', 'none')]) {
      await repo.upsertProvider(
        ent.Provider(
          id: id,
          name: 'OpenAI',
          kind: ProviderKind.openai,
          baseUrl: 'https://api.openai.com',
          keyRef: keyRef,
        ),
      );
    }
    for (final (provider, id, apiName, name, lastUsed) in [
      ('p', 'gpt', 'gpt-image-1', 'GPT Image 1', 10),
      ('p', 'gpt15', 'gpt-image-1.5', 'GPT Image 1.5', 0),
      ('p', 'dalle', 'dall-e-3', 'DALL·E 3', 0),
      ('q', 'keyless', 'gpt-image-1', 'GPT Image 1 (no key)', 0),
    ]) {
      await repo.upsertModel(
        ent.Model(
          id: id,
          providerId: provider,
          apiName: apiName,
          displayName: name,
          caps: ent.ModelCapabilities.infer(apiName),
          lastUsedAt: lastUsed,
        ),
      );
    }
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(_Keys()),
        imageServiceProvider.overrideWithValue(images),
        chatControllerProvider.overrideWith(_EmptyChat.new),
      ],
    );
    return _Env._(db, root, sent, images, container);
  }

  final AppDatabase db;
  final Directory root;
  final List<RequestOptions> sent;
  final _Images images;
  final ProviderContainer container;

  DrawController get draw => container.read(drawControllerProvider.notifier);
  DrawState get state => container.read(drawControllerProvider);

  /// Lets the controller's own start-up model restore (GPT Image 1, the most
  /// recently used) finish first.
  Future<void> settle() async {
    draw;
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (state.capabilities == null && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(state.capabilities, isNotNull);
  }

  /// GPT Image 1 with one reference and a prompt: an edit.
  Future<void> editWithGptImage() async {
    await settle();
    await draw.setModel('p/gpt');
    expect(
      draw.addReference(ReferenceImage(bytes: _png, mime: 'image/png')),
      isTrue,
    );
    draw.setPrompt(_prompt);
  }

  Future<void> dispose() async {
    container.dispose();
    await db.close();
    root.deleteSync(recursive: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DRAW-25 references a model cannot take', () {
    late _Env env;
    setUp(() async => env = await _Env.create());
    tearDown(() async => env.dispose());

    test('switching to DALL·E 3 keeps the reference and sends nothing; '
        'switching back sends the edit', () async {
      await env.editWithGptImage();
      await env.draw.setModel('p/dalle');
      expect(env.state.capabilities!.maxReferences, 0);
      await env.draw.generate();
      expect(env.sent, isEmpty);
      expect(env.state.attempts, isEmpty);
      expect(env.state.draft.references, hasLength(1));
      expect(env.state.draft.prompt, _prompt);

      await env.draw.setModel('p/gpt');
      await env.draw.generate();
      expect(env.sent.single.uri.path, '/v1/images/edits');
      expect(_sentModel(env.sent.single, 'gpt-image-1'), isTrue);
      expect((env.sent.single.data as FormData).files, hasLength(1));
    });

    test(
      'ImageService refuses references the model cannot take, before any request',
      () async {
        final events = await env.images
            .generate(
              ImageRequest(
                modelRef: 'p/dalle',
                prompt: _prompt,
                references: [ReferenceImage(bytes: _png, mime: 'image/png')],
              ),
            )
            .toList();
        expect(env.sent, isEmpty);
        final error = events.whereType<ImageServiceError>().single.error;
        for (final locale in const [Locale('en'), Locale('zh')]) {
          final l10n = lookupAppLocalizations(locale);
          expect(
            drawFailureLabel(l10n, DrawBackendFailure(error)),
            l10n.drawReferenceUnsupported,
          );
        }
        expect(events.last, isA<ImageServiceDone>());
      },
    );

    test(
      'Generate waits for the new model\'s capabilities while references are attached',
      () async {
        await env.editWithGptImage();
        env.images.gate = Completer<void>();
        final switching = env.draw.setModel('p/gpt15');
        await Future<void>.delayed(Duration.zero);
        expect(env.state.capabilities, isNull);
        await env.draw.generate();
        expect(env.sent, isEmpty);
        expect(env.state.attempts, isEmpty);

        env.images.gate!.complete();
        await switching;
        await env.draw.generate();
        expect(env.sent.single.uri.path, '/v1/images/edits');
        expect(_sentModel(env.sent.single, 'gpt-image-1.5'), isTrue);
      },
    );

    test(
      'a model whose capabilities cannot be read still reports its own failure',
      () async {
        await env.editWithGptImage();
        await env.draw.setModel('q/keyless');
        expect(env.state.capabilities, isNull);
        await env.draw.generate();
        expect(env.sent, isEmpty);
        final l10n = lookupAppLocalizations(const Locale('en'));
        expect(
          drawFailureLabel(l10n, env.state.attempts.single.failure),
          l10n.drawMissingApiKey,
        );
      },
    );

    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets(
        'Draw disables Generate and explains the kept references (${locale.languageCode})',
        (tester) async {
          tester.view.physicalSize = const Size(390, 844);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final l10n = lookupAppLocalizations(locale);
          final note = locale.languageCode == 'en'
              ? 'This model does not support reference images. Remove them or choose another model.'
              : '此模型不支持参考图片。请移除参考图片或选择其他模型。';
          await tester.pumpWidget(
            l10nProviderHost(env.container, const DrawScreen(), locale: locale),
          );
          await tester.runAsync(env.settle);
          await tester.runAsync(() => env.draw.setModel('p/gpt'));
          await tester.pump();
          env.draw.addReference(ReferenceImage(bytes: _png, mime: 'image/png'));
          await tester.enterText(
            find.descendant(
              of: find.byType(GrowingInputField),
              matching: find.byType(TextField),
            ),
            _prompt,
          );
          await tester.pump();
          IconButton generate() => tester.widget<IconButton>(
            find.ancestor(
              of: find.byIcon(AppIcons.send),
              matching: find.byType(IconButton),
            ),
          );
          expect(generate().onPressed, isNotNull);
          expect(find.text(note), findsNothing);

          await tester.runAsync(() => env.draw.setModel('p/dalle'));
          await tester.pump();
          expect(generate().onPressed, isNull);
          expect(generate().tooltip, l10n.drawReferenceUnsupported);
          expect(find.text(note), findsOneWidget);
          expect(find.byType(DrawThumbnail), findsOneWidget);

          await tester.tap(findTooltip(l10n.removeImageNumbered(1)));
          await tester.pump();
          expect(generate().onPressed, isNotNull);
          expect(generate().tooltip, l10n.actionGenerate);
          expect(find.text(note), findsNothing);
          expect(env.sent, isEmpty);
          await tester.pumpWidget(const SizedBox());
        },
      );
    }
  });

  test(
    'REG-158.1 listed Portkey routing headers survive; other credential-named headers stay redacted',
    () async {
      final options = RequestOptions(path: '/images/generations');
      final error = await mapImageProviderError(
        DioException(
          requestOptions: options,
          type: DioExceptionType.badResponse,
          response: Response<Object?>(
            requestOptions: options,
            statusCode: 400,
            data: {
              'error': {
                'message':
                    "Invalid size '4096x4096' for gpt-image-1 (api-version "
                    '2025-04-01-preview, resource contoso-images, deployment '
                    'images-prod, regions us-east-1/us-central1, project '
                    'contoso-vertex, trace trace-7f3a, via azure-openai); '
                    'account pk-live-77 deployment-name hidden-deploy '
                    'service svc-hidden.',
              },
            },
          ),
        ),
        const ProviderCredentials(
          apiKey: 'private-key',
          baseUrl: 'https://api.portkey.ai',
          extraHeaders: {
            'x-portkey-provider': 'azure-openai',
            'X-Portkey-Azure-Model-Name': 'gpt-image-1',
            'x-portkey-azure-api-version': '2025-04-01-preview',
            'x-portkey-azure-resource-name': 'contoso-images',
            'x-portkey-azure-deployment-id': 'images-prod',
            'x-portkey-aws-region': 'us-east-1',
            'x-portkey-vertex-region': 'us-central1',
            'x-portkey-vertex-project-id': 'contoso-vertex',
            'x-portkey-trace-id': 'trace-7f3a',
            'x-portkey-api-key': 'pk-live-77',
            'x-portkey-azure-deployment-name': 'hidden-deploy',
            'x-portkey-vertex-service-account-json': 'svc-hidden',
          },
        ),
      );
      expect(
        error.message,
        "Invalid size '4096x4096' for gpt-image-1 (api-version "
        '2025-04-01-preview, resource contoso-images, deployment images-prod, '
        'regions us-east-1/us-central1, project contoso-vertex, trace '
        'trace-7f3a, via azure-openai); account [redacted] deployment-name '
        '[redacted] service [redacted].',
      );
    },
  );
}
