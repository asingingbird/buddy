import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/notification/notification_service.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' hide Provider;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// DRAW-41.1 (owner, 2026-11-25, A): a reference picture or mask that Draw
/// fails to store when it generates is recorded as a gap in the saved edit,
/// so the reopened card shows DRAW-39 C's missing picture in its place and
/// Retry refuses, sending nothing, with DRAW-39 C's sentences.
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

/// A real store that can't store the pictures in [failing], as on a nearly
/// full disk.
class _Store extends AttachmentStore {
  _Store(super.db);
  final failing = <Uint8List>[];
  @override
  Future<String> saveReference({
    required Uint8List bytes,
    required String mime,
  }) async {
    if (failing.any((f) => listEquals(f, bytes))) {
      throw const FileSystemException('No space left on device');
    }
    return super.saveReference(bytes: bytes, mime: mime);
  }
}

/// Keeps every request and saves one result for each, as a model would.
class _Images extends Fake implements ImageService {
  _Images(this.store);
  final AttachmentStore store;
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
    final id = await store.save(bytes: _png(16, 16, 9), mime: 'image/png');
    yield ImageSaved(SavedImage(fileId: id, mime: 'image/png', index: 0));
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

  late Directory root;
  late PathProviderPlatform oldPaths;
  late AppDatabase db;
  late _Store store;
  late ProviderContainer c;
  late _Images images;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('draw-unstored-');
    oldPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    store = _Store(db);
    images = _Images(store);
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

  DrawController draw() => c.read(drawControllerProvider.notifier);

  /// Generates an edit of [references] (the first masked with [mask]),
  /// then opens a new canvas and reopens the edit's session: the card as
  /// a restart would show it.
  Future<DrawAttempt> generateAndReopen(
    List<Uint8List> references, {
    Uint8List? mask,
  }) async {
    await c.read(providersControllerProvider.future);
    await pumpEventQueue(times: 20);
    await draw().setModel('p/gpt');
    for (final bytes in references) {
      expect(
        draw().addReference(ReferenceImage(bytes: bytes, mime: 'image/png')),
        isTrue,
      );
    }
    if (mask != null) draw().setMask(mask);
    draw().setPrompt('Make the sky purple');
    await draw().generate();
    await pumpEventQueue(times: 20);
    expect(images.requests, hasLength(1));
    expect(images.requests.single.references, hasLength(references.length));
    expect(images.requests.single.mask, mask);
    final session = draw().currentSessionId;
    expect(await DrawingsRepo(db).forSession(session), hasLength(1));
    draw().newCanvas();
    await draw().openSession(session);
    await pumpEventQueue(times: 20);
    return c.read(drawControllerProvider).attempts.single;
  }

  /// Retry's refusals: the notifications that name a lost picture (newest
  /// first; the first generation's reminder to set a Title model is not
  /// one).
  Future<List<String>> retry(DrawAttempt card) async {
    await draw().regenerate(card);
    await pumpEventQueue(times: 20);
    final refusals = {
      _en.drawRetryReferenceMissing(1),
      _en.drawRetryReferenceMissing(2),
      _en.drawRetryMaskMissing,
    };
    return [
      for (final n in c.read(notificationServiceProvider))
        if (refusals.contains(n.message)) n.message,
    ];
  }

  test('a reference that could not be stored keeps its place, and Retry '
      'sends nothing', () async {
    final lost = _png(32, 24, 40);
    store.failing.add(lost);
    final card = await generateAndReopen([lost]);
    expect(card.request.references, isEmpty);
    expect(card.request.missingReferences, [0]);
    expect(card.request.lostPictures, isTrue);
    expect(await retry(card), [_en.drawRetryReferenceMissing(1)]);
    expect(images.requests, hasLength(1), reason: 'no request went out');
  });

  test('the second of three not stored: its place is the second', () async {
    final pictures = [_png(32, 24, 40), _png(33, 24, 80), _png(34, 24, 120)];
    store.failing.add(pictures[1]);
    final card = await generateAndReopen(pictures);
    expect(card.request.references.map((r) => r.bytes), [
      pictures[0],
      pictures[2],
    ]);
    expect(card.request.missingReferences, [1]);
    expect(await retry(card), [_en.drawRetryReferenceMissing(1)]);
    expect(images.requests, hasLength(1));
  });

  test('a mask that could not be stored: Retry sends nothing rather than '
      'edit the whole picture', () async {
    final mask = _png(32, 24, 255);
    store.failing.add(mask);
    final card = await generateAndReopen([_png(32, 24, 40)], mask: mask);
    expect(card.request.references, hasLength(1));
    expect(card.request.missingReferences, isEmpty);
    expect(card.request.mask, isNull);
    expect(card.request.maskMissing, isTrue);
    expect(await retry(card), [_en.drawRetryMaskMissing]);
    expect(images.requests, hasLength(1));
  });

  test('with every picture stored, the reopened edit is whole and Retry '
      'sends it', () async {
    final mask = _png(32, 24, 255);
    final card = await generateAndReopen([_png(32, 24, 40)], mask: mask);
    expect(card.request.lostPictures, isFalse);
    expect(await retry(card), isEmpty);
    expect(images.requests, hasLength(2));
    expect(images.requests.last.references, hasLength(1));
    expect(images.requests.last.mask, isNotNull);
  });

  test(
    'the Draw guides and DESIGN.md name a picture that was never stored',
    () {
      String prose(String path) =>
          File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
      expect(
        prose('website/content/en/tools/draw.md'),
        contains(
          'A reopened edit whose reference picture is no longer on the device, '
          'could not be stored when the edit was generated, or ',
        ),
      );
      expect(
        prose('website/content/zh/tools/draw.md'),
        contains('重新打开的编辑中，参考图片已不在设备上（或生成时未能保存，'),
      );
      expect(prose('DESIGN.md'), contains('DRAW-41.1 A'));
    },
  );
}
