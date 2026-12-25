import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm_enums.dart' show ImageEndpoint;
import 'package:buddy/features/agents/workshop/chat_evidence.dart';
import 'package:buddy/features/chat/chat_controller.dart'
    show ChatController, ChatState, chatControllerProvider;
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart' hide Provider;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

/// DRAW-41 line 4: Retry on a card whose model was deleted, with a
/// replacement that takes no mask, sends nothing (the edit would be a billed
/// edit of the whole picture) and keeps the replacement selected. AGT-54
/// line 3: the Workshop's line counts the pictures Draw could not store.
const _gpt = 'gpt-image-1';
const _gemini = 'gemini-2.5-flash-image';

/// GPT Image 1 on a gateway whose Image endpoint was set to Chat after the
/// edit (no mask), and an image model whose Image editing was turned off
/// (no reference pictures), and one with both changed: each the card's
/// own model, changed since.
const _chat = 'gpt-on-chat';
const _noEdit = 'gpt-no-edit';
const _neither = 'gpt-on-chat-no-edit';

class _Models extends ProvidersController {
  @override
  Future<ProvidersState> build() async => ProvidersState(
    models: [
      for (final name in [_gpt, _gemini])
        ent.Model(
          id: name,
          providerId: 'p',
          apiName: name,
          displayName: name,
          caps: ent.ModelCapabilities.infer(name),
        ),
      ent.Model(
        id: _chat,
        providerId: 'p',
        apiName: _gpt,
        displayName: 'My image model',
        caps: ent.ModelCapabilities.infer(
          _gpt,
        ).copyWith(imageEndpoint: ImageEndpoint.chat),
      ),
      ent.Model(
        id: _noEdit,
        providerId: 'p',
        apiName: _gpt,
        displayName: 'My other image model',
        caps: ent.ModelCapabilities.infer(_gpt).copyWith(imageEdit: false),
      ),
      ent.Model(
        id: _neither,
        providerId: 'p',
        apiName: _gpt,
        displayName: 'My third image model',
        caps: ent.ModelCapabilities.infer(
          _gpt,
        ).copyWith(imageEndpoint: ImageEndpoint.chat, imageEdit: false),
      ),
    ],
  );
  @override
  Future<void> markModelUsed(String modelRef) async {}
}

class _Images extends Fake implements ImageService {
  final requests = <ImageRequest>[];
  @override
  Future<ImageCapabilities?> capabilitiesFor(String modelRef) async {
    final name = modelRef.substring(modelRef.indexOf('/') + 1);
    return ImageService.capabilitiesFromConfig(
      ent.ModelCapabilities.infer(name),
      name,
    );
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

class _EmptyChat extends ChatController {
  @override
  ChatState build() => const ChatState();
}

Uint8List _png(int shade) {
  final image = img.Image(width: 40, height: 30);
  img.fill(image, color: img.ColorRgb8(shade, shade, shade));
  return Uint8List.fromList(img.encodePng(image));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late _Images images;
  late ProviderContainer c;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    images = _Images();
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        imageServiceProvider.overrideWithValue(images),
        providersControllerProvider.overrideWith(_Models.new),
        chatControllerProvider.overrideWith(_EmptyChat.new),
      ],
    );
  });
  tearDown(() async {
    await pumpEventQueue(times: 20);
    c.dispose();
    await db.close();
  });

  DrawController draw() => c.read(drawControllerProvider.notifier);
  DrawState state() => c.read(drawControllerProvider);

  /// A masked edit whose model is gone, retried while [replacement] is the
  /// canvas's model.
  Future<DrawAttempt> deletedMaskedEdit(String replacement) async {
    await c.read(providersControllerProvider.future);
    await pumpEventQueue(times: 20);
    await draw().setModel('p/$replacement');
    final card = DrawAttempt(
      id: 'a1',
      request: ImageRequest(
        modelRef: 'deleted/model',
        prompt: 'Make the sky purple',
        references: [ReferenceImage(bytes: _png(120), mime: 'image/png')],
        mask: _png(255),
      ),
    );
    draw().state = state().copyWith(attempts: [card]);
    return card;
  }

  test('a replacement that takes no mask: nothing is sent, the replacement '
      'stays, and the user is told why', () async {
    final card = await deletedMaskedEdit(_gemini);
    await draw().regenerate(card);
    await pumpEventQueue(times: 20);
    expect(images.requests, isEmpty, reason: 'no billed whole-picture edit');
    expect(state().attempts.single.versions, isEmpty);
    expect(state().attempts.single.request.mask, isNotNull);
    expect(state().generating, isFalse);
    expect(state().draft.modelRef, 'p/$_gemini');
    final l10n = c.read(appLocalizationsProvider);
    expect(
      c
          .read(notificationServiceProvider)
          .where((n) => n.level == NotificationLevel.error)
          .map((n) => n.message),
      [l10n.drawRetryMaskUnsupported],
    );
  });

  test('a replacement that takes a mask sends the masked edit', () async {
    final card = await deletedMaskedEdit(_gpt);
    await draw().regenerate(card);
    await pumpEventQueue(times: 20);
    expect(images.requests.single.modelRef, 'p/$_gpt');
    expect(images.requests.single.mask, isNotNull);
    expect(images.requests.single.references, hasLength(1));
  });

  // DRAW-RETRY-OWNMODEL B (owner, 2026-11-29): the check is asked before
  // Retry's dialog opens, for a deleted model's replacement too.
  test('retryRefused: a replacement that takes no mask refuses, sending '
      'nothing', () async {
    final card = await deletedMaskedEdit(_gemini);
    expect(await draw().retryRefused(card), isTrue);
    await pumpEventQueue(times: 20);
    expect(images.requests, isEmpty);
    expect(state().draft.modelRef, 'p/$_gemini');
    expect(
      c
          .read(notificationServiceProvider)
          .where((n) => n.level == NotificationLevel.error)
          .map((n) => n.message),
      [c.read(appLocalizationsProvider).drawRetryMaskUnsupported],
    );
  });

  test(
    'retryRefused: a replacement that takes a mask lets Retry go on',
    () async {
      final card = await deletedMaskedEdit(_gpt);
      expect(await draw().retryRefused(card), isFalse);
      await pumpEventQueue(times: 20);
      expect(images.requests, isEmpty);
    },
  );

  test(
    'a card without a mask retries on a replacement that takes none',
    () async {
      await c.read(providersControllerProvider.future);
      await pumpEventQueue(times: 20);
      await draw().setModel('p/$_gemini');
      final card = DrawAttempt(
        id: 'a1',
        request: ImageRequest(
          modelRef: 'deleted/model',
          prompt: 'A cat',
          references: [ReferenceImage(bytes: _png(120), mime: 'image/png')],
        ),
      );
      draw().state = state().copyWith(attempts: [card]);
      await draw().regenerate(card);
      await pumpEventQueue(times: 20);
      expect(images.requests.single.modelRef, 'p/$_gemini');
      expect(images.requests.single.mask, isNull);
    },
  );

  // DRAW-45.4 A (owner, 2026-11-28): the card's own model, still there but
  // set since to take no mask (its Image endpoint changed to Chat) or fewer
  // reference pictures, refuses the same way: nothing billed is sent and no
  // failed version is made. DRAW-RETRY-OWNMODEL B (owner, 2026-11-29): Retry
  // then uses the prompt box's model, as after a deleted model, so these
  // keep the prompt box on the card's own model unless [promptBox] says.
  group("the card's own model, changed since", () {
    Future<DrawAttempt> card({
      required String model,
      String? promptBox,
      int references = 1,
      bool mask = true,
    }) async {
      await c.read(providersControllerProvider.future);
      await pumpEventQueue(times: 20);
      await draw().setModel('p/${promptBox ?? model}');
      final card = DrawAttempt(
        id: 'a1',
        request: ImageRequest(
          modelRef: 'p/$model',
          prompt: 'Make the sky purple',
          references: [
            for (var i = 0; i < references; i++)
              ReferenceImage(bytes: _png(120 + i), mime: 'image/png'),
          ],
          mask: mask ? _png(255) : null,
        ),
      );
      draw().state = state().copyWith(attempts: [card]);
      return card;
    }

    List<String> errors() => [
      for (final n in c.read(notificationServiceProvider))
        if (n.level == NotificationLevel.error) n.message,
    ];

    test('a masked edit on a model now set to Chat sends nothing and says '
        'the mask', () async {
      final edit = await card(model: _chat);
      await draw().regenerate(edit);
      await pumpEventQueue(times: 20);
      expect(images.requests, isEmpty, reason: 'no billed whole-picture edit');
      expect(state().attempts.single.versions, isEmpty);
      expect(state().generating, isFalse);
      expect(errors(), [
        c.read(appLocalizationsProvider).drawRetryMaskUnsupported,
      ]);
    });

    test('an edit with more pictures than its model now takes sends nothing '
        'and says the references, with no failed version', () async {
      final edit = await card(model: _noEdit, references: 2, mask: false);
      await draw().regenerate(edit);
      await pumpEventQueue(times: 20);
      expect(images.requests, isEmpty);
      expect(state().attempts.single.versions, isEmpty);
      expect(state().attempts.single.failure, isNull);
      expect(errors(), [
        c.read(appLocalizationsProvider).drawRetryReferenceUnsupported,
      ]);
    });

    test('a masked edit on a model that takes neither now: the references '
        'first, as for a replacement', () async {
      final edit = await card(model: _neither);
      await draw().regenerate(edit);
      await pumpEventQueue(times: 20);
      expect(images.requests, isEmpty);
      expect(errors(), [
        c.read(appLocalizationsProvider).drawRetryReferenceUnsupported,
      ]);
    });

    test(
      'a masked edit on its model that still takes a mask sends it',
      () async {
        final edit = await card(model: _gpt);
        await draw().regenerate(edit);
        await pumpEventQueue(times: 20);
        expect(images.requests.single.modelRef, 'p/$_gpt');
        expect(images.requests.single.mask, isNotNull);
        expect(errors(), isEmpty);
      },
    );

    test('a plain edit on a model now set to Chat still retries', () async {
      final edit = await card(model: _chat, mask: false);
      await draw().regenerate(edit);
      await pumpEventQueue(times: 20);
      expect(images.requests.single.references, hasLength(1));
      expect(images.requests.single.mask, isNull);
    });

    // The refusals' order: what is lost first (DRAW-39 C, DRAW-45.1 B), then
    // what the model can't take, references before the mask.
    // DRAW-RETRY-OWNMODEL B: the refusal's advice works as written.
    test("a masked edit on a model now set to Chat goes to the prompt box's "
        'model, which takes a mask, as a new version', () async {
      final edit = await card(model: _chat, promptBox: _gpt);
      await draw().regenerate(edit);
      await pumpEventQueue(times: 20);
      expect(images.requests.single.modelRef, 'p/$_gpt');
      expect(images.requests.single.mask, isNotNull);
      expect(images.requests.single.references, hasLength(1));
      final versions = state().attempts.single.versions;
      expect(
        [for (final v in versions) v.request.modelRef],
        ['p/$_chat', 'p/$_gpt'],
      );
      expect(state().draft.modelRef, 'p/$_gpt');
      expect(errors(), isEmpty);
    });

    test('an edit with more pictures than its model now takes goes to the '
        "prompt box's editing model", () async {
      final edit = await card(
        model: _noEdit,
        promptBox: _gemini,
        references: 2,
        mask: false,
      );
      await draw().regenerate(edit);
      await pumpEventQueue(times: 20);
      expect(images.requests.single.modelRef, 'p/$_gemini');
      expect(images.requests.single.references, hasLength(2));
      expect(errors(), isEmpty);
    });

    test("the prompt box's model that can't take it either: its words, "
        'nothing sent, and it stays selected', () async {
      final edit = await card(model: _chat, promptBox: _gemini);
      await draw().regenerate(edit);
      await pumpEventQueue(times: 20);
      expect(images.requests, isEmpty);
      expect(state().attempts.single.versions, isEmpty);
      expect(state().generating, isFalse);
      expect(state().draft.modelRef, 'p/$_gemini');
      expect(errors(), [
        c.read(appLocalizationsProvider).drawRetryMaskUnsupported,
      ]);
    });

    test(
      "the prompt box's model that takes neither: the references first",
      () async {
        final edit = await card(model: _chat, promptBox: _neither);
        // The prompt box's own lookup of a model set to take neither.
        draw().state = state().copyWith(
          capabilities: const ImageCapabilities(),
        );
        await draw().regenerate(edit);
        await pumpEventQueue(times: 20);
        expect(images.requests, isEmpty);
        expect(errors(), [
          c.read(appLocalizationsProvider).drawRetryReferenceUnsupported,
        ]);
      },
    );

    // Asked before Retry's dialog opens, so nothing typed there is lost.
    test('retryRefused says why and sends nothing when no model can take '
        'the edit', () async {
      final edit = await card(model: _chat);
      expect(await draw().retryRefused(edit), isTrue);
      await pumpEventQueue(times: 20);
      expect(images.requests, isEmpty);
      expect(state().generating, isFalse);
      expect(errors(), [
        c.read(appLocalizationsProvider).drawRetryMaskUnsupported,
      ]);
    });

    test("retryRefused lets Retry go on, saying nothing, when the prompt box's "
        'model takes the edit', () async {
      final edit = await card(model: _chat, promptBox: _gpt);
      expect(await draw().retryRefused(edit), isFalse);
      await pumpEventQueue(times: 20);
      expect(images.requests, isEmpty, reason: 'nothing sent before Retry');
      expect(state().attempts.single.versions, isEmpty);
      expect(errors(), isEmpty);
    });

    test('retryRefused names a lost picture first, even when the prompt '
        "box's model takes the edit", () async {
      await c.read(providersControllerProvider.future);
      await pumpEventQueue(times: 20);
      await draw().setModel('p/$_gpt');
      final edit = DrawAttempt(
        id: 'a1',
        request: ImageRequest(
          modelRef: 'p/$_neither',
          prompt: 'Make the sky purple',
          references: [ReferenceImage(bytes: _png(120), mime: 'image/png')],
          missingReferences: const [1],
          mask: _png(255),
        ),
      );
      draw().state = state().copyWith(attempts: [edit]);
      expect(await draw().retryRefused(edit), isTrue);
      expect(errors(), [
        c.read(appLocalizationsProvider).drawRetryReferenceMissing(1),
      ]);
    });

    test('a lost picture on such a model is named first', () async {
      await c.read(providersControllerProvider.future);
      await pumpEventQueue(times: 20);
      await draw().setModel('p/$_gpt');
      final edit = DrawAttempt(
        id: 'a1',
        request: ImageRequest(
          modelRef: 'p/$_neither',
          prompt: 'Make the sky purple',
          references: [ReferenceImage(bytes: _png(120), mime: 'image/png')],
          missingReferences: const [1],
          mask: _png(255),
        ),
      );
      draw().state = state().copyWith(attempts: [edit]);
      await draw().regenerate(edit);
      await pumpEventQueue(times: 20);
      expect(images.requests, isEmpty);
      expect(errors(), [
        c.read(appLocalizationsProvider).drawRetryReferenceMissing(1),
      ]);
    });
  });

  test('DESIGN.md and the guides (en, zh) name the refusal', () {
    final l10n = c.read(appLocalizationsProvider);
    expect(
      File('DESIGN.md').readAsStringSync(),
      contains('takes none ("This model'),
    );
    expect(
      File(
        'website/content/en/tools/draw.md',
      ).readAsStringSync().replaceAll('\n', ' '),
      contains(l10n.drawRetryMaskUnsupported),
    );
    final zh = lookupAppLocalizations(const Locale('zh'));
    expect(
      File('website/content/zh/tools/draw.md').readAsStringSync(),
      contains(zh.drawRetryMaskUnsupported),
    );
    // DRAW-45.4 A: the card's own model, changed since; DRAW-RETRY-OWNMODEL
    // B: Retry then uses the prompt box's model, refusing before its dialog.
    String prose(String path) =>
        File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    final design = prose('DESIGN.md');
    expect(design, contains('(owner, 2026-11-28, DRAW-45.4 A;'));
    expect(
      design,
      contains(
        "Retry then uses the prompt box's model, as for a deleted model, with "
        "the prompt box's options, and the new version comes from it",
      ),
    );
    expect(
      design,
      contains(
        "When that model can't take the edit either, or is the card's own, "
        'Retry refuses the same way, with the same words, the references '
        'first',
      ),
    );
    expect(
      design,
      contains(
        "These refusals, as a lost picture's, come before Retry's dialog "
        'opens, so nothing typed there is lost with them (owner, 2026-11-29, '
        'DRAW-RETRY-OWNMODEL B)',
      ),
    );
    expect(
      prose('website/content/en/tools/draw.md'),
      contains(
        "If the card's own model was changed in **Providers & models** after "
        "the edit and no longer takes the card's reference images or its "
        'mask, Retry uses the model chosen in the prompt box instead, as for '
        'a deleted model, and the new version comes from that model. If it '
        "can't take them either, Retry shows the same message and sends "
        'nothing: choose a model that takes them in the prompt box, then tap '
        'Retry again. These messages come at once, before the '
        'optional-instruction dialog opens, so nothing you type is lost.',
      ),
    );
    expect(
      prose('website/content/zh/tools/draw.md'),
      contains(
        '如果卡片自己的模型在编辑之后于**服务商与模型**中被修改，不再接受这张卡片的参考图片或蒙版，'
        '重试会改用提示词框里选的模型（与模型被删除时一样），新版本由该模型生成。'
        '该模型也无法接受时，重试会显示同样的提示，不发送任何请求：'
        '请在提示词框里选择能接受它们的模型，再点击**重试**。'
        '这些提示会立即显示，不会先打开补充指示对话框，因此不会丢失你输入的内容。',
      ),
    );
  });

  group('AGT-54 line 3: the Workshop line counts unstored pictures', () {
    DrawEvidenceCard card(Map<String, dynamic> request) => (
      prompt: 'Edit',
      pictures: 1,
      model: 'Gemini',
      modelRemoved: false,
      request: request,
      notes: const <String>[],
      hidden: false,
    );

    test('one stored and one unstored reference and an unstored mask', () {
      final line = AttachedDrawLine.of(
        card({
          'referenceIds': ['r1'],
          'unstoredReferences': [1],
          'maskUnstored': true,
        }),
      );
      expect(line.references, 2);
      expect(line.mask, isTrue);
    });

    test('a stored edit and a plain one are counted as before', () {
      final whole = AttachedDrawLine.of(
        card({
          'referenceIds': ['r1', 'r2'],
          'maskId': 'm',
        }),
      );
      expect(whole.references, 2);
      expect(whole.mask, isTrue);
      final plain = AttachedDrawLine.of(card({'n': 1}));
      expect(plain.references, 0);
      expect(plain.mask, isFalse);
    });
  });
}
