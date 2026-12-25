import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/features/chat/chat_controller.dart'
    show ChatController, ChatState, chatControllerProvider;
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_missing_picture.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/draw/draw_thumbnail.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/l10n/app_localizations_zh.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/notification/notification_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' hide Provider;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';

/// DRAW-39 (owner, 2026-11-24, C): a reopened Draw edit whose reference
/// picture or mask file is gone keeps each lost reference's place in its
/// prompt bubble as a missing picture, and Retry refuses, sending nothing,
/// with a sentence that names what is gone and the step that works.
class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

/// GPT Image 1, which edits pictures and takes a mask.
class _Models extends ProvidersController {
  @override
  Future<ProvidersState> build() async => ProvidersState(
    models: [
      ent.Model(
        id: 'gpt',
        providerId: 'p',
        apiName: 'gpt-image-1',
        displayName: 'GPT Image 1',
        caps: ent.ModelCapabilities.infer('gpt-image-1'),
      ),
    ],
  );
  @override
  Future<void> markModelUsed(String modelRef) async {}
}

/// Keeps every request it gets.
class _Images extends Fake implements ImageService {
  final requests = <ImageRequest>[];
  @override
  Future<ImageCapabilities?> capabilitiesFor(String modelRef) async =>
      ImageService.capabilitiesFromConfig(
        ent.ModelCapabilities.infer('gpt-image-1'),
        'gpt-image-1',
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

Uint8List _png(int w, int h, int shade) {
  final image = img.Image(width: w, height: h);
  img.fill(image, color: img.ColorRgb8(shade, shade, shade));
  return Uint8List.fromList(img.encodePng(image));
}

final _en = AppLocalizationsEn();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Retry of a reopened edit', () {
    late Directory root;
    late PathProviderPlatform oldPaths;
    late AppDatabase db;
    late AttachmentStore store;
    late ProviderContainer c;
    late _Images images;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('draw-lost-reference-');
      oldPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(root.path);
      db = AppDatabase(NativeDatabase.memory());
      store = AttachmentStore(db);
      images = _Images();
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          attachmentStoreProvider.overrideWithValue(store),
          imageServiceProvider.overrideWithValue(images),
          providersControllerProvider.overrideWith(_Models.new),
        ],
      );
    });
    tearDown(() async {
      await pumpEventQueue(times: 20);
      c.dispose();
      await db.close();
      PathProviderPlatform.instance = oldPaths;
      await root.delete(recursive: true);
    });

    /// One edit generation as Draw stores it: its references (each its own
    /// picture, the first masked when [mask] is given), the mask, a result.
    Future<(List<String>, String?)> seed({
      required int references,
      bool mask = false,
    }) async {
      final ids = [
        for (var i = 0; i < references; i++)
          await store.saveReference(
            bytes: _png(32 + i, 24, 40 * (i + 1)),
            mime: 'image/png',
          ),
      ];
      final maskId = mask
          ? await store.saveReference(
              bytes: _png(32, 24, 255),
              mime: 'image/png',
            )
          : null;
      final out = await store.save(bytes: _png(16, 16, 9), mime: 'image/png');
      await store.incRef(out);
      await DrawingsRepo(db).insert(
        Drawing(
          id: '1700000000000-a-x.0',
          sessionId: 's1',
          prompt: 'Make the sky purple',
          modelRef: 'p/gpt',
          attachmentId: out,
          createdAt: 1700000000000,
          size: '1024x1024',
          request: {
            'prompt': 'Make the sky purple',
            'agentInstruction': '',
            'size': '1024x1024',
            'quality': 'auto',
            'n': 1,
            'referenceIds': ids,
            'maskId': ?maskId,
          },
        ),
      );
      return (ids, maskId);
    }

    Future<void> lose(String id) async {
      await File((await store.backingPath(id))!).delete();
      expect(await store.bytesOf(id), isNull);
    }

    Future<DrawAttempt> reopen() async {
      await c.read(providersControllerProvider.future);
      await pumpEventQueue(times: 20);
      await c.read(drawControllerProvider.notifier).openSession('s1');
      await pumpEventQueue(times: 20);
      return c.read(drawControllerProvider).attempts.single;
    }

    Future<List<String>> retry(DrawAttempt card) async {
      final before = c.read(notificationServiceProvider).length;
      await c.read(drawControllerProvider.notifier).regenerate(card);
      await pumpEventQueue(times: 20);
      return [
        for (final n in c.read(notificationServiceProvider).skip(before))
          n.message,
      ];
    }

    test('with its pictures here, Retry sends the edit', () async {
      await seed(references: 1, mask: true);
      final card = await reopen();
      expect(card.request.lostPictures, isFalse);
      expect(await retry(card), isEmpty);
      expect(images.requests.single.references, hasLength(1));
      expect(images.requests.single.mask, isNotNull);
    });

    test('its only reference gone: Retry sends nothing and says so', () async {
      final (ids, _) = await seed(references: 1);
      await lose(ids.single);
      final card = await reopen();
      expect(card.request.references, isEmpty);
      expect(card.request.missingReferences, [0]);
      expect(await retry(card), [_en.drawRetryReferenceMissing(1)]);
      expect(images.requests, isEmpty);
      expect(c.read(drawControllerProvider).generating, isFalse);
      expect(
        c.read(drawControllerProvider).attempts.single.versions,
        isEmpty,
        reason: 'no version was started',
      );
    });

    test('the masked reference of two gone: its place is kept and Retry '
        'sends nothing', () async {
      final (ids, _) = await seed(references: 2, mask: true);
      await lose(ids.first);
      final card = await reopen();
      expect(card.request.references, hasLength(1));
      expect(card.request.missingReferences, [0]);
      expect(card.request.maskMissing, isFalse);
      expect(await retry(card), [_en.drawRetryReferenceMissing(1)]);
      expect(images.requests, isEmpty);
    });

    test('two of three references gone: each keeps its place', () async {
      final (ids, _) = await seed(references: 3);
      await lose(ids[1]);
      await lose(ids[2]);
      final card = await reopen();
      expect(card.request.references, hasLength(1));
      expect(card.request.missingReferences, [1, 2]);
      expect(await retry(card), [_en.drawRetryReferenceMissing(2)]);
      expect(images.requests, isEmpty);
    });

    test('only the mask gone: Retry sends nothing rather than edit the '
        'whole picture', () async {
      final (_, maskId) = await seed(references: 1, mask: true);
      await lose(maskId!);
      final card = await reopen();
      expect(card.request.references, hasLength(1));
      expect(card.request.missingReferences, isEmpty);
      expect(card.request.maskMissing, isTrue);
      expect(await retry(card), [_en.drawRetryMaskMissing]);
      expect(images.requests, isEmpty);
    });

    // DRAW-45.1 B (owner, 2026-11-28): an edit whose reference picture and
    // mask are both gone hears of both at once, with the mask's steps,
    // which rebuild the whole edit; the picture's sentence alone sent the
    // user to Add again, then refused again for the mask.
    for (final (lost, both) in [
      (1, 'its masked reference'),
      (2, 'both its references'),
    ]) {
      test('$both and the mask gone: Retry names them all, with the '
          "mask's steps", () async {
        final (ids, maskId) = await seed(references: 2, mask: true);
        for (final id in ids.take(lost)) {
          await lose(id);
        }
        await lose(maskId!);
        final card = await reopen();
        expect(card.request.missingReferences, [
          for (var i = 0; i < lost; i++) i,
        ]);
        expect(card.request.maskMissing, isTrue);
        expect(await retry(card), [_en.drawRetryReferenceAndMaskMissing(lost)]);
        expect(images.requests, isEmpty);
        expect(
          c.read(drawControllerProvider).attempts.single.versions,
          isEmpty,
        );
      });
    }

    test('a picture added again where both were lost leaves the mask, '
        'whose sentence then refuses', () async {
      final (ids, maskId) = await seed(references: 1, mask: true);
      await lose(ids.single);
      await lose(maskId!);
      final card = await reopen();
      expect(await retry(card), [_en.drawRetryReferenceAndMaskMissing(1)]);
      expect(
        c
            .read(drawControllerProvider.notifier)
            .refillReference(
              card.id,
              0,
              ReferenceImage(bytes: _png(32, 24, 7), mime: 'image/png'),
            ),
        isTrue,
      );
      await retry(c.read(drawControllerProvider).attempts.single);
      // The newest notice first.
      expect(
        c.read(notificationServiceProvider).first.message,
        _en.drawRetryMaskMissing,
      );
      expect(images.requests, isEmpty);
    });
  });

  // The owner's DRAW-42 A note (2026-11-27): "we should tell user how to
  // add it, like "tap to add it again", not just "add it again", user
  // doesn't know how". So the refusals name what is gone and say how.
  test('the refusals name what is gone and say how to put it back', () {
    final zh = AppLocalizationsZh();
    expect(
      _en.drawRetryReferenceMissing(1),
      "This edit's reference image is no longer available. Tap the missing "
      'picture to add it again, then tap Retry.',
    );
    expect(
      _en.drawRetryReferenceMissing(2),
      "This edit's reference images are no longer available. Tap the "
      'missing pictures to add them again, then tap Retry.',
    );
    expect(
      _en.drawRetryMaskMissing,
      "This edit's mask is no longer available. Tap Insert under the "
      'prompt, add the picture with +, paint the mask, then tap Generate.',
    );
    expect(
      zh.drawRetryReferenceMissing(1),
      '这次编辑的参考图片已不可用。请点击缺失的图片重新添加，再点击“重试”。',
    );
    expect(zh.drawRetryReferenceMissing(2), zh.drawRetryReferenceMissing(1));
    expect(
      zh.drawRetryMaskMissing,
      '这次编辑的蒙版已不可用。请点击提示词下方的“插入”，用 + 添加图片并绘制蒙版，再点击“生成”。',
    );
    // DRAW-45.1 B (owner, 2026-11-28): the card's words for both lost.
    expect(
      _en.drawRetryReferenceAndMaskMissing(1),
      "This edit's reference image and mask are no longer available. Tap "
      'Insert under the prompt, add the picture with +, paint the mask, then '
      'tap Generate.',
    );
    // DRAW-PLURAL B (owner, 2026-11-29): every lost picture is added again,
    // so the plural says "pictures"; the singular and Chinese are unchanged.
    expect(
      _en.drawRetryReferenceAndMaskMissing(2),
      "This edit's reference images and mask are no longer available. Tap "
      'Insert under the prompt, add the pictures with +, paint the mask, then '
      'tap Generate.',
    );
    expect(
      zh.drawRetryReferenceAndMaskMissing(1),
      '这次编辑的参考图片和蒙版已不可用。请点击提示词下方的“插入”，用 + 添加图片并绘制蒙版，再点击“生成”。',
    );
    expect(
      zh.drawRetryReferenceAndMaskMissing(2),
      zh.drawRetryReferenceAndMaskMissing(1),
    );
    // The controls they name, by the app's own words.
    for (final l10n in [_en, zh]) {
      expect(l10n.drawRetryReferenceMissing(1), contains(l10n.actionRetry));
      for (final steps in [
        l10n.drawRetryMaskMissing,
        l10n.drawRetryReferenceAndMaskMissing(1),
      ]) {
        expect(steps, contains(l10n.actionInsert));
        expect(steps, contains(l10n.actionGenerate));
      }
    }
  });

  // DRAW-45.1 B: DESIGN.md and the Draw guides say which sentence each
  // case gets, in the catalogs' words.
  test('DESIGN.md and the Draw guides give each case its sentence', () {
    String prose(String path) =>
        File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    final zh = AppLocalizationsZh();
    final design = prose('DESIGN.md');
    expect(design, contains(_en.drawRetryReferenceAndMaskMissing(1)));
    expect(design, contains('(owner, 2026-11-28, DRAW-45.1 B)'));
    // DRAW-PLURAL B (owner, 2026-11-29).
    expect(
      design,
      contains(
        '("reference images" and "add the pictures with +" for several, '
        'owner, 2026-11-29, DRAW-PLURAL B)',
      ),
    );
    final en = prose('website/content/en/tools/draw.md');
    for (final sentence in [
      _en.drawRetryReferenceMissing(1),
      _en.drawRetryMaskMissing,
      _en.drawRetryReferenceAndMaskMissing(1),
      _en.drawRetryReferenceAndMaskMissing(2),
    ]) {
      expect(en, contains('“$sentence”'));
    }
    // A quote inside the guide's quote takes ‘ ’ (DOC-AA20).
    final zhGuide = prose('website/content/zh/tools/draw.md');
    for (final sentence in [
      zh.drawRetryReferenceMissing(1),
      zh.drawRetryMaskMissing,
      zh.drawRetryReferenceAndMaskMissing(1),
    ]) {
      expect(
        zhGuide,
        contains('“${sentence.replaceAll('“', '‘').replaceAll('”', '’')}”'),
      );
    }
  });

  testWidgets('a lost reference keeps its place in the prompt bubble as a '
      'missing picture', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final here = _png(40, 30, 120);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        drawControllerProvider.overrideWith(
          () => _Draw(
            DrawAttempt(
              id: 'card',
              request: ImageRequest(
                modelRef: 'p/gpt',
                prompt: 'Make the sky purple',
                references: [ReferenceImage(bytes: here, mime: 'image/png')],
                missingReferences: const [0],
              ),
            ),
          ),
        ),
        chatControllerProvider.overrideWith(_EmptyChat.new),
        providersControllerProvider.overrideWith(_Models.new),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await tester.runAsync(db.close);
    });
    tester.view.physicalSize = const Size(1100, 880);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(l10nProviderHost(container, const DrawScreen()));
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }

    final missing = find.byType(DrawMissingPicture);
    expect(missing, findsOneWidget);
    expect(tester.getSize(missing), const Size(56, 56));
    final thumbnail = find.byWidgetPredicate(
      (w) => w is DrawThumbnail && w.bytes == here,
    );
    expect(thumbnail, findsOneWidget);
    // The lost picture was the first the edit was given.
    expect(
      tester.getTopLeft(missing).dx,
      lessThan(tester.getTopLeft(thumbnail).dx),
    );
    expect(
      tester.getTopLeft(missing).dy,
      tester.getTopLeft(thumbnail).dy,
      reason: 'one row, at reference size',
    );
  });
}

class _EmptyChat extends ChatController {
  @override
  ChatState build() => const ChatState();
}

class _Draw extends DrawController {
  _Draw(this.card);
  final DrawAttempt card;
  @override
  DrawState build() => DrawState(
    draft: const DrawDraft(modelRef: 'p/gpt'),
    capabilities: const ImageCapabilities(maxReferences: 4),
    attempts: [card],
  );
}
