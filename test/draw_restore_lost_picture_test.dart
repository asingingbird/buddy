import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' hide Provider;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart' show Locale;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Keys implements SecureKeyStore {
  final values = <String, String>{};
  @override
  Future<void> write(String keyRef, String secret) async =>
      values[keyRef] = secret;
  @override
  Future<String?> read(String keyRef) async => values[keyRef];
  @override
  Future<bool> has(String keyRef) async => values.containsKey(keyRef);
  @override
  Future<void> delete(String keyRef) async => values.remove(keyRef);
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

/// Keeps every request it gets, and stores a picture for each.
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

final _en = lookupAppLocalizations(const Locale('en'));

/// DRAW-42 A (owner, 2026-11-27): a Draw edit restored from a backup that
/// doesn't carry its reference picture, a Text only entry or a picture
/// already lost when the backup was made, keeps the picture's place as
/// DRAW-41.1 A's unstored place (`unstoredReferences`, `maskUnstored`). So
/// the reopened edit shows DRAW-39 C's missing tile there, and Retry
/// refuses: nothing is sent or billed.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform oldPaths;
  late AppDatabase source;
  late AppDatabase target;
  final keys = _Keys();

  ConfigService config(AppDatabase db) => ConfigService(
    ProviderRepo(db),
    SessionRepo(db),
    DrawingsRepo(db),
    AttachmentStore(db),
    null,
    SettingsRepo(db),
    null,
    CallRepo(db),
    keys,
  );

  // A backup goes from one database to another.
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);
  setUp(() async {
    root = await Directory.systemTemp.createTemp('draw-restore-lost-');
    oldPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    source = AppDatabase(NativeDatabase.memory());
    target = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() async {
    await pumpEventQueue(times: 20);
    await source.close();
    await target.close();
    PathProviderPlatform.instance = oldPaths;
    await root.delete(recursive: true);
  });

  ProviderContainer canvas(AppDatabase db, _Images images) {
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(images.store),
        imageServiceProvider.overrideWithValue(images),
        providersControllerProvider.overrideWith(_Models.new),
        appLocalizationsProvider.overrideWithValue(_en),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  Future<void> lose(AppDatabase db, String id) async =>
      File((await AttachmentStore(db).backingPath(id))!).delete();

  /// Draw makes an edit of one reference on [source]; returns its session.
  Future<String> generate() async {
    final images = _Images(AttachmentStore(source));
    final c = canvas(source, images);
    final draw = c.read(drawControllerProvider.notifier);
    await c.read(providersControllerProvider.future);
    await pumpEventQueue(times: 20);
    await draw.setModel('p/gpt');
    draw.addReference(
      ReferenceImage(bytes: _png(40, 30, 120), mime: 'image/png'),
    );
    draw.setPrompt('Make the sky purple');
    await draw.generate();
    await pumpEventQueue(times: 20);
    return draw.currentSessionId;
  }

  /// One edit as Draw stores it on [source]: [references] pictures, the
  /// first masked when [mask], and [unstored] places never stored.
  Future<(List<String>, String?)> seed({
    required int references,
    bool mask = false,
    List<int> unstored = const [],
  }) async {
    final store = AttachmentStore(source);
    final ids = [
      for (var i = 0; i < references; i++)
        await store.saveReference(
          bytes: _png(32 + i, 24, 40 * (i + 1)),
          mime: 'image/png',
        ),
    ];
    final maskId = mask
        ? await store.saveReference(bytes: _png(32, 24, 255), mime: 'image/png')
        : null;
    final out = await store.save(bytes: _png(16, 16, 9), mime: 'image/png');
    await store.incRef(out);
    await DrawingsRepo(source).insert(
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
          if (unstored.isNotEmpty) 'unstoredReferences': unstored,
          'maskId': ?maskId,
        },
      ),
    );
    return (ids, maskId);
  }

  Future<void> restore(String session, {required bool textOnly}) async {
    final plan = await config(source).prepareBackup(
      BackupSelection(
        providers: false,
        settings: false,
        chatIds: const {},
        drawIds: {session},
        textOnly: {if (textOnly) 'drawing:$session'},
      ),
    );
    final file = File('${root.path}/draw.bbk');
    await config(
      source,
    ).exportBackup(file, plan, 'Tr0ubad0ur&3', iterations: 100000);
    await config(target).importBackup(
      file,
      'Tr0ubad0ur&3',
      target,
      resolveDestinations: approveBackupDestinations,
    );
  }

  Future<Map<String, dynamic>> restoredRequest(String session) async =>
      (await DrawingsRepo(target).forSession(session)).single.request;

  /// The restored edit opened in Draw on [target].
  Future<(ProviderContainer, _Images)> reopen(String session) async {
    final images = _Images(AttachmentStore(target));
    final c = canvas(target, images);
    await c.read(providersControllerProvider.future);
    await pumpEventQueue(times: 20);
    await c.read(drawControllerProvider.notifier).openSession(session);
    await pumpEventQueue(times: 20);
    return (c, images);
  }

  /// Presses Retry on the reopened card; the error it reports, if any.
  Future<String?> retry(ProviderContainer c) async {
    final draw = c.read(drawControllerProvider.notifier);
    await draw.regenerate(c.read(drawControllerProvider).attempts.single);
    await pumpEventQueue(times: 20);
    return c
        .read(notificationServiceProvider)
        .where((n) => n.level == NotificationLevel.error)
        .firstOrNull
        ?.message;
  }

  test('a Text only entry: the reopened edit shows the reference missing in '
      'its place, and Retry sends nothing', () async {
    final session = await generate();
    expect(
      (await DrawingsRepo(source).forSession(session)).single.request,
      contains('referenceIds'),
    );
    await restore(session, textOnly: true);

    final request = await restoredRequest(session);
    expect(request, isNot(contains('referenceIds')));
    expect(request['unstoredReferences'], [0]);
    final (c, images) = await reopen(session);
    final card = c.read(drawControllerProvider).attempts.single;
    expect(card.request.references, isEmpty);
    expect(card.request.missingReferences, [0]);
    expect(card.request.lostPictures, isTrue);

    expect(await retry(c), _en.drawRetryReferenceMissing(1));
    expect(images.requests, isEmpty);
  });

  test('a full backup made after the reference was lost: the place is kept, '
      'and Retry sends nothing', () async {
    final session = await generate();
    final row = (await DrawingsRepo(source).forSession(session)).single;
    await lose(source, (row.request['referenceIds'] as List).single as String);
    await restore(session, textOnly: false);

    final request = await restoredRequest(session);
    expect(request['referenceIds'] ?? const <Object?>[], isEmpty);
    expect(request['unstoredReferences'], [0]);
    final (c, images) = await reopen(session);
    final card = c.read(drawControllerProvider).attempts.single;
    expect(card.request.missingReferences, [0]);

    expect(await retry(c), _en.drawRetryReferenceMissing(1));
    expect(images.requests, isEmpty);
  });

  test('the second of two lost before a full backup keeps its place after '
      'the first, which comes back', () async {
    final (ids, _) = await seed(references: 2);
    await lose(source, ids.last);
    await restore('s1', textOnly: false);

    final request = await restoredRequest('s1');
    expect(request['referenceIds'], hasLength(1));
    expect(request['referenceIds'], isNot(contains(ids.first)));
    expect(request['unstoredReferences'], [1]);
    final (c, images) = await reopen('s1');
    final card = c.read(drawControllerProvider).attempts.single;
    expect(card.request.references, hasLength(1));
    expect(card.request.missingReferences, [1]);
    expect(await retry(c), _en.drawRetryReferenceMissing(1));
    expect(images.requests, isEmpty);
  });

  // DRAW-45.1 B (owner, 2026-11-28): both lost, Retry names both at once.
  test('a masked edit exported Text only keeps both places: Retry names '
      'both, then, with the picture put back, the mask', () async {
    await seed(references: 1, mask: true);
    await restore('s1', textOnly: true);

    final request = await restoredRequest('s1');
    expect(request, isNot(contains('maskId')));
    expect(request['maskUnstored'], isTrue);
    final (c, images) = await reopen('s1');
    final draw = c.read(drawControllerProvider.notifier);
    var card = c.read(drawControllerProvider).attempts.single;
    expect(card.request.missingReferences, [0]);
    expect(card.request.maskMissing, isTrue);
    expect(await retry(c), _en.drawRetryReferenceAndMaskMissing(1));

    expect(
      draw.refillReference(
        card.id,
        0,
        ReferenceImage(bytes: _png(40, 30, 7), mime: 'image/png'),
      ),
      isTrue,
    );
    card = c.read(drawControllerProvider).attempts.single;
    await draw.regenerate(card);
    await pumpEventQueue(times: 20);
    expect(
      c.read(notificationServiceProvider).first.message,
      _en.drawRetryMaskMissing,
    );
    expect(images.requests, isEmpty);
  });

  test('Text only joins the places that were never stored, in order', () async {
    // Place 0 was never stored; place 1 is the stored picture.
    await seed(references: 1, unstored: [0]);
    await restore('s1', textOnly: true);

    expect((await restoredRequest('s1'))['unstoredReferences'], [0, 1]);
    final (c, _) = await reopen('s1');
    final card = c.read(drawControllerProvider).attempts.single;
    expect(card.request.missingReferences, [0, 1]);
    expect(await retry(c), _en.drawRetryReferenceMissing(2));
  });

  test('a full backup with every picture restores the whole edit, which '
      'Retry sends', () async {
    final (ids, maskId) = await seed(references: 2, mask: true);
    await restore('s1', textOnly: false);

    final request = await restoredRequest('s1');
    expect(request['referenceIds'], hasLength(2));
    expect(request, isNot(contains('unstoredReferences')));
    expect(request, isNot(contains('maskUnstored')));
    expect(request['maskId'], isNot(maskId));
    final (c, images) = await reopen('s1');
    final card = c.read(drawControllerProvider).attempts.single;
    expect(card.request.missingReferences, isEmpty);
    expect(card.request.lostPictures, isFalse);

    expect(await retry(c), isNull);
    final sent = images.requests.single;
    expect(sent.references, hasLength(2));
    expect(sent.mask, isNotNull);
    expect(ids, hasLength(2));
  });

  test('the Draw guides and DESIGN.md name a picture a backup did not '
      'bring back', () {
    String prose(String path) =>
        File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    expect(
      prose('website/content/en/tools/draw.md'),
      contains(
        "or didn't come back with a backup (a **Text only** entry, or a "
        'picture already lost when the backup was made), shows a missing '
        'picture in its place in the prompt',
      ),
    );
    expect(
      prose('website/content/zh/tools/draw.md'),
      contains(
        '或没有随备份恢复：**仅文字**条目，或备份前就已丢失的图片）时，'
        '提示词中该图片的位置会显示缺失图片；',
      ),
    );
    expect(prose('DESIGN.md'), contains('DRAW-42 A'));
  });

  group('Drawing.withPicturesUnstored', () {
    test('turns the refused places into unstored ones, keeping the order', () {
      final request = {
        'prompt': 'p',
        'referenceIds': ['a', 'b', 'c'],
        'unstoredReferences': [1],
      };
      // Places: a, (never stored), b, c.
      expect(Drawing.referencePlaces(request), ['a', null, 'b', 'c']);
      expect(Drawing.withPicturesUnstored(request, (id) => id != 'b'), {
        'prompt': 'p',
        'referenceIds': ['a', 'c'],
        'unstoredReferences': [1, 2],
      });
      expect(Drawing.withPicturesUnstored(request, (_) => false), {
        'prompt': 'p',
        'unstoredReferences': [0, 1, 2, 3],
      });
    });

    test('leaves a request with nothing refused as it is', () {
      final request = {
        'referenceIds': ['a'],
        'maskId': 'm',
      };
      expect(
        identical(Drawing.withPicturesUnstored(request, (_) => true), request),
        isTrue,
      );
    });

    test('with its mask, a mask or one already lost becomes unstored', () {
      for (final mask in ['m', '']) {
        expect(
          Drawing.withPicturesUnstored(
            {'maskId': mask},
            (_) => false,
            withMask: true,
          ),
          {'maskUnstored': true},
        );
      }
      expect(
        Drawing.withPicturesUnstored({'n': 1}, (_) => false, withMask: true),
        {'n': 1},
      );
    });
  });
}
