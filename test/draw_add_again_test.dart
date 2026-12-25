import 'dart:io';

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
import 'package:buddy/features/draw/annotation_editor.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_missing_picture.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/draw/draw_thumbnail.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/file_drop_target.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodCall, MethodChannel;
import 'package:flutter_riverpod/flutter_riverpod.dart' hide Provider;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/hidden_details_samples.dart';
import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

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

/// Keeps every request it gets; given a [store], each makes a picture.
class _Images extends Fake implements ImageService {
  AttachmentStore? store;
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
    if (store case final store?) {
      final id = await store.save(bytes: _png(16, 16, 9), mime: 'image/png');
      yield ImageSaved(SavedImage(fileId: id, mime: 'image/png', index: 0));
    }
    yield const ImageServiceDone();
  }
}

/// A computer's open dialog that hands back [picked].
class _OpenDialog extends FileSelectorPlatform {
  _OpenDialog(this.picked);
  final XFile? picked;
  var opened = 0;

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    opened++;
    return picked;
  }
}

/// A phone's photo library and camera, each handing back [picked].
class _Picker extends ImagePickerPlatform {
  _Picker(this.picked);
  final XFile? picked;
  final sources = <ImageSource>[];
  final options = <ImagePickerOptions>[];

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    sources.add(source);
    this.options.add(options);
    return picked;
  }
}

Uint8List _png(int w, int h, int shade) {
  final image = img.Image(width: w, height: h);
  img.fill(image, color: img.ColorRgb8(shade, shade, shade));
  return Uint8List.fromList(img.encodePng(image));
}

final _en = lookupAppLocalizations(const Locale('en'));
final _zh = lookupAppLocalizations(const Locale('zh'));

/// The card's result, there.
class _Results extends AttachmentStore {
  _Results(super.db);
  static final result = _png(64, 64, 90);
  @override
  Future<Uint8List?> bytesOf(String id) async => id == 'out' ? result : null;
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
    capabilities: const ImageCapabilities(maxReferences: 4, supportsMask: true),
    attempts: [card],
  );
}

/// DRAW-REREF A (owner, 2026-11-27): a reopened Draw edit whose reference
/// picture is gone can have it added again in place. Its missing-picture
/// tile in the prompt is a button, Add again; the picture picked (the photo
/// library on a phone, a file on a computer, with no Photo / Camera sheet:
/// REREF-SHEET B; or dropped on the tile on a computer) takes that place,
/// and Retry then sends the edit with it, the same prompt, other references
/// and mask. Retry's refusal before that is a saved notice whose pop-up
/// keeps only ✕ (REREF-TOAST B).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Retry after Add again', () {
    late Directory root;
    late PathProviderPlatform oldPaths;
    late AppDatabase db;
    late AttachmentStore store;
    late ProviderContainer c;
    late _Images images;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('draw-add-again-');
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
          appLocalizationsProvider.overrideWithValue(_en),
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

    /// One edit as Draw stores it: [references] pictures, the first masked
    /// when [mask] is given.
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
    }

    DrawController draw() => c.read(drawControllerProvider.notifier);
    DrawAttempt card() => c.read(drawControllerProvider).attempts.single;

    Future<void> reopen() async {
      await c.read(providersControllerProvider.future);
      await pumpEventQueue(times: 20);
      await draw().openSession('s1');
      await pumpEventQueue(times: 20);
    }

    test('the masked one of two added again: Retry sends it in its place, '
        'with the other and the mask', () async {
      final (ids, _) = await seed(references: 2, mask: true);
      await lose(ids.first);
      await reopen();
      expect(card().request.missingReferences, [0]);
      final second = card().request.references.single.bytes;
      // At the size the mask was painted on (DRAW-45.5 A).
      final again = _png(32, 24, 7);
      // As the card was drawn before the picture went back.
      final before = card();

      expect(
        draw().refillReference(
          card().id,
          0,
          ReferenceImage(bytes: again, mime: 'image/png'),
        ),
        isTrue,
      );
      expect(card().request.missingReferences, isEmpty);
      expect(card().request.lostPictures, isFalse);

      await draw().regenerate(before);
      await pumpEventQueue(times: 20);
      final sent = images.requests.single;
      expect(sent.prompt, 'Make the sky purple');
      expect([for (final r in sent.references) r.bytes], [again, second]);
      expect(sent.mask, isNotNull);
      expect(c.read(notificationServiceProvider), isEmpty);
    });

    test(
      'a lost middle place takes the picture there, not at the end',
      () async {
        final (ids, _) = await seed(references: 3);
        await lose(ids[1]);
        await reopen();
        final [first, third] = [
          for (final r in card().request.references) r.bytes,
        ];
        final again = _png(40, 30, 7);
        expect(
          draw().refillReference(
            card().id,
            1,
            ReferenceImage(bytes: again, mime: 'image/png'),
          ),
          isTrue,
        );
        // A place that isn't lost takes nothing.
        expect(
          draw().refillReference(
            card().id,
            1,
            ReferenceImage(bytes: again, mime: 'image/png'),
          ),
          isFalse,
        );
        await draw().regenerate(card());
        await pumpEventQueue(times: 20);
        expect(
          [for (final r in images.requests.single.references) r.bytes],
          [first, again, third],
        );
      },
    );

    test("Retry's refusal is a saved notice whose pop-up has no action, "
        'for a lost picture and mask, and a lost mask', () async {
      final (ids, maskId) = await seed(references: 2, mask: true);
      await lose(ids.last);
      await lose(maskId!);
      await reopen();
      final service = c.read(notificationServiceProvider.notifier);

      await draw().regenerate(card());
      expect(images.requests, isEmpty);
      final both = service.pendingToast!;
      // Both named at once (owner, 2026-11-28, DRAW-45.1 B).
      expect(both.notice.message, _en.drawRetryReferenceAndMaskMissing(1));
      expect(both.saved, isTrue);
      expect(both.action, isNull);

      draw().refillReference(
        card().id,
        1,
        ReferenceImage(bytes: _png(8, 8, 1), mime: 'image/png'),
      );
      await draw().regenerate(card());
      final mask = service.pendingToast!;
      expect(mask.notice.message, _en.drawRetryMaskMissing);
      expect(mask.action, isNull);
      expect(images.requests, isEmpty);
    });

    // DRAW-45.5 A (owner, 2026-11-28): the mask was painted on the edit's
    // first picture, at its size, and the provider needs the two to match,
    // so Add again in that place takes only a picture of the mask's size.
    test(
      'the masked place refuses a picture of another size with a '
      "passing warning; the mask's size is taken, and Retry sends both",
      () async {
        final (ids, _) = await seed(references: 1, mask: true);
        await lose(ids.single);
        await reopen();
        expect(card().request.missingReferences, [0]);
        expect(card().request.mask, isNotNull);
        final service = c.read(notificationServiceProvider.notifier);

        // A smaller copy (the mask is 32 x 24).
        expect(
          draw().refillReference(
            card().id,
            0,
            ReferenceImage(bytes: _png(16, 12, 7), mime: 'image/png'),
          ),
          isFalse,
        );
        expect(card().request.missingReferences, [0]);
        expect(card().request.references, isEmpty);
        final warning = service.pendingToast!;
        expect(warning.notice.message, _en.drawAddAgainMaskSize);
        expect(warning.notice.level, NotificationLevel.warning);
        expect(warning.saved, isFalse, reason: 'a passing warning');
        expect(c.read(notificationServiceProvider), isEmpty);

        // The same picture at its original size.
        final again = _png(32, 24, 7);
        expect(
          draw().refillReference(
            card().id,
            0,
            ReferenceImage(bytes: again, mime: 'image/png'),
          ),
          isTrue,
        );
        await draw().regenerate(card());
        await pumpEventQueue(times: 20);
        final sent = images.requests.single;
        expect(sent.references.single.bytes, again);
        expect(sent.mask, isNotNull);
      },
    );

    test('a JPEG turned by its EXIF orientation is measured as Buddy shows '
        'it, as the mask was painted on it', () async {
      final (ids, _) = await seed(references: 1, mask: true);
      await lose(ids.single);
      await reopen();
      // Stored 24 x 32, shown turned a quarter (orientation 6): 32 x 24.
      final turned = img.Image(width: 24, height: 32);
      turned.exif.imageIfd.orientation = 6;
      final jpeg = Uint8List.fromList(img.encodeJpg(turned));
      expect(
        draw().refillReference(
          card().id,
          0,
          ReferenceImage(bytes: jpeg, mime: 'image/jpeg'),
        ),
        isTrue,
      );
    });

    test('another place of a masked edit, and the first of an edit whose '
        'mask is lost, take a picture of any size', () async {
      final (ids, maskId) = await seed(references: 2, mask: true);
      await lose(ids.last);
      await reopen();
      expect(
        draw().refillReference(
          card().id,
          1,
          ReferenceImage(bytes: _png(64, 48, 7), mime: 'image/png'),
        ),
        isTrue,
      );

      await lose(ids.first);
      await lose(maskId!);
      draw().newCanvas();
      await pumpEventQueue(times: 20);
      await reopen();
      expect(card().request.missingReferences, [0, 1]);
      expect(card().request.maskMissing, isTrue);
      expect(
        draw().refillReference(
          card().id,
          0,
          ReferenceImage(bytes: _png(64, 48, 7), mime: 'image/png'),
        ),
        isTrue,
      );
      expect(c.read(notificationServiceProvider.notifier).pendingToast, isNull);
    });

    // REREF-RESTART A (owner, 2026-11-27): the picture added again is
    // saved when Retry makes a picture, and only then (DRAW-45 line 7).
    for (final makesPicture in [false, true]) {
      test(
        makesPicture
            ? 'a Retry that makes a picture saves the picture added again '
                  'with the edit'
            : 'a Retry that makes no picture saves nothing: another canvas '
                  'and back, the missing picture is there again',
        () async {
          if (makesPicture) images.store = store;
          final (ids, _) = await seed(references: 1);
          await lose(ids.single);
          await reopen();
          expect(card().request.missingReferences, [0]);
          expect(
            draw().refillReference(
              card().id,
              0,
              ReferenceImage(bytes: _png(40, 30, 7), mime: 'image/png'),
            ),
            isTrue,
          );
          await draw().regenerate(card());
          await pumpEventQueue(times: 20);
          expect(images.requests, hasLength(1));
          final again = images.requests.single.references.single.bytes;

          // Another canvas, then this drawing again: what was saved.
          draw().newCanvas();
          await pumpEventQueue(times: 20);
          await draw().openSession('s1');
          await pumpEventQueue(times: 20);
          expect(
            card().request.missingReferences,
            makesPicture ? isEmpty : [0],
          );
          expect([
            for (final r in card().request.references) r.bytes,
          ], makesPicture ? [again] : isEmpty);
        },
      );
    }
  });

  test('the Draw guides say a picture added again is saved once Retry '
      'makes a picture, and lost again before then (DRAW-45 line 7)', () {
    String prose(String path) =>
        File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    final en = prose('website/content/en/tools/draw.md');
    final zh = prose('website/content/zh/tools/draw.md');
    expect(
      en,
      contains(
        'What you add is saved with the edit once Retry makes a picture. '
        'Until then it is kept only on the card: after closing Buddy or '
        'switching to another canvas, the edit shows the missing picture '
        'again.',
      ),
    );
    expect(en, isNot(contains('saved with the edit when you retry')));
    expect(
      zh,
      contains(
        '重新添加的图片会在重试生成出图片后随编辑一起保存。在此之前，它只保留在卡片上：'
        '关闭 Buddy 或切换到另一张画布后，这次编辑会再次显示缺失的图片。',
      ),
    );
    expect(zh, isNot(contains('在重试时随编辑一起保存')));
  });

  test('DESIGN.md and the Draw guides say Retry refuses a lost picture at '
      'once, with no dialog (DRAW-45.3 A)', () {
    String prose(String path) =>
        File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    expect(
      prose('DESIGN.md'),
      contains(
        'Retry on such an edit refuses at once, before its dialog '
        '("Anything to change? (optional)" / "想改点什么？（可选）") opens',
      ),
    );
    expect(prose('DESIGN.md'), contains('(owner, 2026-11-28, DRAW-45.3 A)'));
    expect(
      prose('website/content/en/tools/draw.md'),
      contains(
        'Retry says so at once, without opening the optional-instruction '
        'dialog, so nothing you type is lost.',
      ),
    );
    expect(
      prose('website/content/zh/tools/draw.md'),
      contains('点击**重试**会立即显示这些提示，不会先打开补充指示对话框，因此不会丢失你输入的内容。'),
    );
  });

  test('DESIGN.md and the Draw guides say a masked place takes only the '
      "mask's size, in the catalogs' words (DRAW-45.5 A)", () {
    String prose(String path) =>
        File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    final design = prose('DESIGN.md');
    expect(design, contains(_en.drawAddAgainMaskSize));
    expect(design, contains('(owner, 2026-11-28, DRAW-45.5 A)'));
    expect(
      prose('website/content/en/tools/draw.md'),
      contains(
        'If the edit had a mask, its first picture is the one the mask was '
        'painted on: add that picture again at its original size. A picture '
        "of another size, such as a smaller copy, isn't taken, and Buddy "
        'shows “${_en.drawAddAgainMaskSize}”',
      ),
    );
    expect(
      prose('website/content/zh/tools/draw.md'),
      contains(
        '如果这次编辑带有蒙版，它的第一张图片就是绘制蒙版时的那张：请按原始尺寸重新添加这张图片。'
        '尺寸不同的图片（例如较小的副本）不会被接受，Buddy 会提示“${_zh.drawAddAgainMaskSize}”',
      ),
    );
  });

  group('the lost picture in the prompt', () {
    late AppDatabase db;

    setUp(() => db = AppDatabase(NativeDatabase.memory()));

    Future<ProviderContainer> show(
      WidgetTester tester, {
      required ImageRequest request,
      Locale locale = const Locale('en'),
    }) async {
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          attachmentStoreProvider.overrideWithValue(_Results(db)),
          drawControllerProvider.overrideWith(
            () => _Draw(
              DrawAttempt(
                id: 'card',
                request: request,
                candidates: const [
                  DrawCandidate(fileId: 'out', mime: 'image/png', index: 0),
                ],
              ),
            ),
          ),
          chatControllerProvider.overrideWith(_EmptyChat.new),
          providersControllerProvider.overrideWith(_Models.new),
          appLocalizationsProvider.overrideWithValue(
            lookupAppLocalizations(locale),
          ),
        ],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        container.dispose();
        await tester.runAsync(db.close);
      });
      tester.view.physicalSize = const Size(1100, 880);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(container, const DrawScreen(), locale: locale),
      );
      await settle(tester);
      return container;
    }

    final here = _png(40, 30, 120);
    ImageRequest oneLost({bool maskMissing = false}) => ImageRequest(
      modelRef: 'p/gpt',
      prompt: 'Make the sky purple',
      references: [ReferenceImage(bytes: here, mime: 'image/png')],
      missingReferences: maskMissing ? const [] : const [0],
      maskMissing: maskMissing,
    );

    ImageRequest requestOf(ProviderContainer c) =>
        c.read(drawControllerProvider).attempts.single.request;

    for (final (locale, l10n) in [
      (const Locale('en'), _en),
      (const Locale('zh'), _zh),
    ]) {
      testWidgets('the missing tile is a button, ${l10n.drawAddAgain} '
          '(${locale.languageCode})', (tester) async {
        await show(tester, request: oneLost(), locale: locale);
        expect(
          l10n.drawAddAgain,
          locale.languageCode == 'en' ? 'Add again' : '重新添加',
        );
        final tile = findTooltip(l10n.drawAddAgain);
        expect(tile, findsOneWidget);
        expect(
          find.descendant(of: tile, matching: find.byType(DrawMissingPicture)),
          findsOneWidget,
        );
        final handle = tester.ensureSemantics();
        // Named Add again, then what the tile shows.
        final node = tester.getSemantics(
          find.bySemanticsLabel(RegExp('^${l10n.drawAddAgain}')),
        );
        expect(node.label, contains(l10n.translateImageMissing));
        expect(node.flagsCollection.isButton, isTrue);
        handle.dispose();
      });
    }

    testWidgets('on a computer, Add again opens a file and puts it in the '
        'lost place', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final old = FileSelectorPlatform.instance;
      final again = _png(44, 30, 7);
      final dialog = _OpenDialog(
        XFile.fromData(again, name: 'again.png', path: 'again.png'),
      );
      FileSelectorPlatform.instance = dialog;
      try {
        final c = await show(tester, request: oneLost());
        await tester.tap(findTooltip('Add again'));
        await settle(tester);

        expect(dialog.opened, 1);
        expect(find.byType(DrawMissingPicture), findsNothing);
        expect(
          find.byWidgetPredicate((w) => w is DrawThumbnail && w.bytes == again),
          findsOneWidget,
        );
        final request = requestOf(c);
        expect(request.missingReferences, isEmpty);
        expect([for (final r in request.references) r.bytes], [again, here]);
      } finally {
        FileSelectorPlatform.instance = old;
        debugDefaultTargetPlatformOverride = null;
      }
    });

    // DRAW-45.5 A (owner, 2026-11-28).
    for (final (locale, l10n) in [
      (const Locale('en'), _en),
      (const Locale('zh'), _zh),
    ]) {
      testWidgets('in a masked place, a file of another size is not taken: '
          'a passing warning says why, and the tile stays '
          '(${locale.languageCode})', (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        final old = FileSelectorPlatform.instance;
        FileSelectorPlatform.instance = _OpenDialog(
          XFile.fromData(_png(44, 30, 7), name: 'copy.png', path: 'copy.png'),
        );
        try {
          final c = await show(
            tester,
            request: ImageRequest(
              modelRef: 'p/gpt',
              prompt: 'Make the sky purple',
              missingReferences: const [0],
              mask: _png(40, 30, 255),
            ),
            locale: locale,
          );
          await tester.tap(findTooltip(l10n.drawAddAgain));
          await settle(tester);
          expect(find.text(l10n.drawAddAgainMaskSize), findsOneWidget);
          expect(find.byType(DrawMissingPicture), findsOneWidget);
          expect(requestOf(c).missingReferences, [0]);
          expect(
            l10n.drawAddAgainMaskSize,
            locale.languageCode == 'en'
                ? "This picture isn't the size the mask was painted on. Add "
                      'the same picture at its original size.'
                : '这张图片的尺寸与绘制蒙版时的图片不同。请按原始尺寸添加同一张图片。',
          );
        } finally {
          FileSelectorPlatform.instance = old;
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }

    testWidgets(
      'on a computer, a picture dropped on the tile takes its place',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        try {
          final c = await show(tester, request: oneLost());
          final tile = find.ancestor(
            of: find.byType(DrawMissingPicture),
            matching: find.byType(FileDropTarget),
          );
          expect(tile, findsOneWidget);
          final plugin = tester.widget<DropTarget>(
            find.descendant(of: tile, matching: find.byType(DropTarget)).first,
          );
          // Dragged over, the tile shows the drop zone's icon alone: no words
          // fit 56 px.
          plugin.onDragEntered!(
            DropEventDetails(
              localPosition: const Offset(10, 10),
              globalPosition: Offset.zero,
            ),
          );
          await tester.pump();
          expect(
            find.descendant(of: tile, matching: find.byIcon(AppIcons.fileDrop)),
            findsOneWidget,
          );
          expect(
            find.descendant(of: tile, matching: find.byType(Text)),
            findsNothing,
          );
          final again = _png(44, 30, 7);
          await tester.runAsync(() async {
            plugin.onDragDone!(
              DropDoneDetails(
                files: [
                  DropItemFile.fromData(again, name: 'a.png', path: 'a.png'),
                ],
                localPosition: const Offset(10, 10),
                globalPosition: Offset.zero,
              ),
            );
            await tester.state<FileDropTargetState>(tile).receiving;
          });
          await settle(tester);
          expect(requestOf(c).missingReferences, isEmpty);
          expect(requestOf(c).references.first.bytes, again);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets('on a phone, the missing tile opens the photo library at '
        'once: no Photo / Camera sheet', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final old = ImagePickerPlatform.instance;
      final again = _png(44, 30, 7);
      final picker = _Picker(XFile.fromData(again, name: 'a.png'));
      ImagePickerPlatform.instance = picker;
      try {
        final c = await show(tester, request: oneLost());
        await tester.tap(findTooltip('Add again'));
        await settle(tester);
        expect(picker.sources, [ImageSource.gallery]);
        // The photo's own file, as Chat takes it (DRAW-PHONE-ORIG A).
        expect(picker.options.single.maxWidth, isNull);
        expect(picker.options.single.maxHeight, isNull);
        expect(picker.options.single.imageQuality, isNull);
        expect(find.text('Camera'), findsNothing);
        expect(find.text('Photo'), findsNothing);
        expect(requestOf(c).missingReferences, isEmpty);
        expect(requestOf(c).references.first.bytes, again);
      } finally {
        ImagePickerPlatform.instance = old;
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('on a phone, a HEIC added again becomes the phone\'s JPEG '
        'and takes the place', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final directory = Directory.systemTemp.createTempSync('draw-again-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final heic = File('${directory.path}/IMG_0001.HEIC')
        ..writeAsBytesSync(heicWithDetails());
      final phoneJpeg = Uint8List.fromList(
        img.encodeJpg(img.Image(width: 30, height: 40)),
      );
      const channel = MethodChannel('chat_image_thumbnail');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async => phoneJpeg);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final old = ImagePickerPlatform.instance;
      ImagePickerPlatform.instance = _Picker(XFile(heic.path));
      try {
        final c = await show(tester, request: oneLost());
        await tester.tap(findTooltip('Add again'));
        await settle(tester);
        expect(requestOf(c).missingReferences, isEmpty);
        expect(requestOf(c).references.first.bytes, phoneJpeg);
        expect(requestOf(c).references.first.mime, 'image/jpeg');
      } finally {
        ImagePickerPlatform.instance = old;
        debugDefaultTargetPlatformOverride = null;
      }
    });

    // DRAW-PHONE-ORIG A (owner, 2026-11-27): on an iPhone the runner's own
    // picker hands over the photo as the library holds it, one of them here.
    testWidgets('on an iPhone, the missing tile picks one original through '
        'the runner\'s picker', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final again = _png(44, 30, 7);
      final directory = Directory.systemTemp.createTempSync('draw-again-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final path = (File(
        '${directory.path}/a.png',
      )..writeAsBytesSync(again)).path;
      const channel = MethodChannel('chat_photo_originals');
      final calls = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return {
          'paths': [path],
          'notLoaded': 0,
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final old = ImagePickerPlatform.instance;
      final picker = _Picker(null);
      ImagePickerPlatform.instance = picker;
      try {
        final c = await show(tester, request: oneLost());
        await tester.tap(findTooltip('Add again'));
        await settle(tester);
        expect(calls.single.method, 'pick');
        expect(calls.single.arguments, {'limit': 1});
        expect(picker.sources, isEmpty);
        expect(requestOf(c).missingReferences, isEmpty);
        expect(requestOf(c).references.first.bytes, again);
      } finally {
        ImagePickerPlatform.instance = old;
        debugDefaultTargetPlatformOverride = null;
      }
    });

    // CHAT-65.6 A (owner, 2026-11-30): a photo the runner couldn't load
    // ended the pick as if cancelled; it now says so.
    testWidgets('on an iPhone, a photo that couldn\'t be loaded says so and '
        'leaves the place lost', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      const channel = MethodChannel('chat_photo_originals');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => {'paths': <String>[], 'notLoaded': 1},
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final old = ImagePickerPlatform.instance;
      ImagePickerPlatform.instance = _Picker(null);
      try {
        final c = await show(tester, request: oneLost());
        await tester.tap(findTooltip('Add again'));
        await settle(tester);
        expect(find.text("1 photo couldn't be loaded."), findsOneWidget);
        expect(requestOf(c).missingReferences, isNotEmpty);
      } finally {
        ImagePickerPlatform.instance = old;
        debugDefaultTargetPlatformOverride = null;
      }
    });

    // DATA-64 line 6: the runner's copy in tmp/ goes once it is read.
    testWidgets('on an iPhone, the copy the runner made of the photo added '
        'again is deleted once read', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final again = _png(44, 30, 7);
      final copy = File(
        '${Directory.systemTemp.path}/chat_photo_'
        '${DateTime.now().microsecondsSinceEpoch}.png',
      )..writeAsBytesSync(again);
      addTearDown(() {
        if (copy.existsSync()) copy.deleteSync();
      });
      const channel = MethodChannel('chat_photo_originals');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => {
          'paths': [copy.path],
          'notLoaded': 0,
        },
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final old = ImagePickerPlatform.instance;
      ImagePickerPlatform.instance = _Picker(null);
      try {
        final c = await show(tester, request: oneLost());
        await tester.tap(findTooltip('Add again'));
        await settle(tester);
        expect(requestOf(c).references.first.bytes, again);
        expect(copy.existsSync(), isFalse);
      } finally {
        ImagePickerPlatform.instance = old;
        debugDefaultTargetPlatformOverride = null;
      }
    });

    // DRAW-45.3 A (owner, 2026-11-28): on a card whose picture or mask is
    // lost, Retry refuses at once, with no Retry dialog, so nothing typed
    // there is lost and the refusal comes first, as for any refused action;
    // a whole card's Retry still asks for an instruction.
    for (final (locale, l10n) in [
      (const Locale('en'), _en),
      (const Locale('zh'), _zh),
    ]) {
      for (final (lost, request, refusal) in [
        ('a lost picture', oneLost(), l10n.drawRetryReferenceMissing(1)),
        ('a lost mask', oneLost(maskMissing: true), l10n.drawRetryMaskMissing),
        (
          'a lost picture and mask',
          oneLost().copyWith(maskMissing: true),
          l10n.drawRetryReferenceAndMaskMissing(1),
        ),
      ]) {
        testWidgets('Retry refuses at once, with no dialog, its pop-up '
            'keeping only its ✕: $lost (${locale.languageCode})', (
          tester,
        ) async {
          final c = await show(tester, request: request, locale: locale);
          await tapRetry(tester, l10n);
          expect(
            find.text(l10n.drawEditHint),
            findsNothing,
            reason: 'no Retry dialog',
          );
          expect(
            find.widgetWithText(FilledButton, l10n.actionRetry),
            findsNothing,
          );
          expect(find.text(refusal), findsOneWidget);
          expect(
            c.read(drawControllerProvider).attempts.single.versions,
            isEmpty,
          );
          expect(find.text(l10n.drawAddAgain), findsNothing);
          expect(find.text(l10n.annotatePaintMask), findsNothing);
          expect(findTooltip(l10n.actionDismiss), findsOneWidget);
          expect(find.byType(AnnotationEditor), findsNothing);
        });
      }

      testWidgets("a whole card's Retry still opens the dialog "
          '(${locale.languageCode})', (tester) async {
        await show(
          tester,
          request: ImageRequest(
            modelRef: 'p/gpt',
            prompt: 'Make the sky purple',
            references: [ReferenceImage(bytes: here, mime: 'image/png')],
          ),
          locale: locale,
        );
        await tapRetry(tester, l10n);
        expect(find.text(l10n.drawEditHint), findsOneWidget);
        expect(
          find.widgetWithText(FilledButton, l10n.actionRetry),
          findsOneWidget,
        );
        await tester.tap(find.text(l10n.actionCancel));
        await settle(tester);
      });
    }
  });
}

/// Pumps frames with real time between them, for decodes, isolates and
/// pickers.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Presses the card's Retry.
Future<void> tapRetry(WidgetTester tester, AppLocalizations l10n) async {
  await tester.tap(findTooltip(l10n.actionRetry).first);
  await settle(tester);
}
