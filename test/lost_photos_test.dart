import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:buddy/app/lost_photo_recovery.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' hide Drawing;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/agents/workshop/chat_evidence.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/image_picking.dart';
import 'package:buddy/ui/lost_photos.dart';
import 'package:buddy/ui/widgets/composer_shell.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// PLAT-41 (owner, 2026-11-30, A): on Android, when Android ends Buddy
/// while the camera or a photo picker is in front, image_picker keeps the
/// photo for `retrieveLostData`, which Buddy never called: the photo never
/// arrived, and its copy stayed in Buddy's cache. Buddy now notes where the
/// photo goes before it opens the camera or a picker; at the next launch it
/// asks for the lost photo, adds it there as a pick would and deletes the
/// copy, and when that place is gone it says once: "A photo taken while
/// Android closed Buddy couldn't be added."

final _en = lookupAppLocalizations(const Locale('en'));
final _zh = lookupAppLocalizations(const Locale('zh'));
final _random = Random();

/// A small JPEG Buddy reads.
final _jpeg = Uint8List.fromList(
  img.encodeJpg(img.Image(width: 40, height: 30), quality: 90),
);

Uint8List _png(int w, int h, int shade) {
  final image = img.Image(width: w, height: h);
  img.fill(image, color: img.ColorRgb8(shade, shade, shade));
  return Uint8List.fromList(img.encodePng(image));
}

String _uuid() {
  String hex(int n) => [
    for (var i = 0; i < n; i++) _random.nextInt(16).toRadixString(16),
  ].join();
  return '${hex(8)}-${hex(4)}-${hex(4)}-${hex(4)}-${hex(12)}';
}

/// Android's folders, for path_provider: image_picker's copies are in
/// [cache], Buddy's data in [support].
class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.cache, this.support);
  final String cache;
  final String support;
  @override
  Future<String?> getTemporaryPath() async => cache;
  @override
  Future<String?> getApplicationSupportPath() async => support;
}

/// Android's image_picker: [lost] is what it kept from before Android ended
/// Buddy; [onPick] runs while a picker or the camera is open, and hands
/// back a new copy from [picked] each time.
class _Picker extends ImagePickerPlatform {
  _Picker({this.lost, this.picked, this.onPick});
  final LostDataResponse? lost;
  final XFile Function()? picked;
  final Future<void> Function()? onPick;
  int lostAsked = 0;

  @override
  Future<LostDataResponse> getLostData() async {
    lostAsked++;
    return lost ?? LostDataResponse.empty();
  }

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    await onPick?.call();
    return picked?.call();
  }

  @override
  Future<List<XFile>> getMultiImageWithOptions({
    MultiImagePickerOptions options = const MultiImagePickerOptions(),
  }) async {
    await onPick?.call();
    return [?picked?.call()];
  }
}

void _usePicker(_Picker picker) {
  final previous = ImagePickerPlatform.instance;
  ImagePickerPlatform.instance = picker;
  addTearDown(() => ImagePickerPlatform.instance = previous);
}

/// Real time for the disk and the decoders' isolates between frames, until
/// [until] holds.
Future<void> _settle(WidgetTester tester, [bool Function()? until]) async {
  for (var frame = 0; frame < 200; frame++) {
    if (until != null && until()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 120));
    if (until == null && frame >= 40) return;
  }
}

/// The chat with its model, as Chat has one once its model row picks it.
class _Chat extends ChatController {
  @override
  ChatState build() {
    super.build();
    return const ChatState(modelRef: 'p/m');
  }
}

/// Draw with an image model that takes references, as Add reference needs.
class _Draw extends DrawController {
  @override
  DrawState build() {
    super.build();
    return const DrawState(
      draft: DrawDraft(modelRef: 'p/m'),
      capabilities: ImageCapabilities(maxReferences: 4, supportsMask: true),
    );
  }
}

class _Images extends Fake implements ImageService {
  @override
  Future<ImageCapabilities?> capabilitiesFor(String modelRef) async =>
      const ImageCapabilities(maxReferences: 4, supportsMask: true);
}

/// OCR's history, keeping what each picture read.
class _Ocr extends OcrToolController {
  final read = <Uint8List>[];

  @override
  OcrToolState build() => OcrToolState(entries: const []);

  @override
  Future<void> recognize(Uint8List bytes, {String? mime}) async =>
      read.add(bytes);
}

/// Translate, keeping the pictures added.
class _Translate extends TranslateController {
  final added = <Uint8List>[];

  @override
  Future<void> addImages(
    List<PickedImage> images, {
    void Function(String id)? onAdded,
  }) async => added.addAll([for (final i in images) i.bytes]);
}

class _PrewarmlessOcr extends OcrService {
  _PrewarmlessOcr() : super(resolveModel: () async => null);
  @override
  Future<void> prewarm() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late Directory cache;
  late AppDatabase db;
  late ProviderContainer c;

  /// The containers [c] was made under ([within]), disposed after it.
  final parents = <ProviderContainer>[];

  /// [c] with [overrides] over the test's own.
  void within(List<Override> overrides) {
    parents.add(c);
    c = ProviderContainer(parent: c, overrides: overrides);
  }

  /// A camera shot as image_picker leaves it in Buddy's cache folder.
  File shot([List<int>? bytes]) =>
      File('${cache.path}/${_uuid()}77.jpg')..writeAsBytesSync(bytes ?? _jpeg);

  setUp(() async {
    root = await Directory.systemTemp.createTemp('lost-photos-');
    cache = Directory('${root.path}/cache')..createSync();
    final support = Directory('${root.path}/support')..createSync();
    final paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(cache.path, support.path);
    addTearDown(() => PathProviderPlatform.instance = paths);
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'P',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.test',
        keyRef: 'k',
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'm',
        displayName: 'M',
        caps: ent.ModelCapabilities(vision: true, tools: true),
      ),
    );
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(AttachmentStore(db)),
        chatControllerProvider.overrideWith(_Chat.new),
        imageServiceProvider.overrideWithValue(_Images()),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
        ocrServiceProvider.overrideWithValue(_PrewarmlessOcr()),
      ],
    );
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    c.dispose();
    for (final parent in parents.reversed) {
      parent.dispose();
    }
    parents.clear();
    await db.close();
    await root.delete(recursive: true);
  });

  SettingsRepo settings() => c.read(settingsRepoProvider);
  Future<String?> noted() => settings().getString(lostPhotoPlaceKey);
  List<String> notices() => [
    for (final n in c.read(notificationServiceProvider)) n.message,
  ];

  group('the place noted while a picker is open', () {
    test('on Android, it is noted before the picker opens and cleared when '
        'it returns or fails', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      const place = LostPhotoPlace(
        LostPhotoTool.chat,
        session: 'c1',
        empty: true,
      );
      String? during;
      final picked = await pickingPhotosFor(settings(), () => place, () async {
        during = await noted();
        return 'photo';
      });
      expect(picked, 'photo');
      expect(jsonDecode(during!), {
        'tool': 'chat',
        'session': 'c1',
        'empty': true,
      });
      expect(await noted(), isNull);

      await expectLater(
        pickingPhotosFor<void>(settings(), () => place, () async {
          during = await noted();
          throw PlatformException(code: 'camera_access_denied');
        }),
        throwsA(isA<PlatformException>()),
      );
      expect(during, isNotNull);
      expect(await noted(), isNull);
    });

    test('a place that can\'t be made doesn\'t stop the pick', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final picked = await pickingPhotosFor(
        settings(),
        () => throw StateError('no session yet'),
        () async => 'photo',
      );
      expect(picked, 'photo');
      expect(await noted(), isNull);
    });

    test('on every other platform nothing is noted, and the place is not '
        'even made', () async {
      for (final platform in TargetPlatform.values) {
        if (platform == TargetPlatform.android) continue;
        debugDefaultTargetPlatformOverride = platform;
        var made = false;
        await pickingPhotosFor(settings(), () {
          made = true;
          return const LostPhotoPlace(LostPhotoTool.ocr);
        }, () async => expect(await noted(), isNull));
        expect(made, isFalse, reason: '$platform');
      }
    });

    test('a place reads back as it was written', () {
      for (final place in const [
        LostPhotoPlace(LostPhotoTool.ocr),
        LostPhotoPlace(LostPhotoTool.translate),
        LostPhotoPlace(LostPhotoTool.chat, session: 'c', incognito: true),
        LostPhotoPlace(
          LostPhotoTool.workshop,
          inTab: false,
          target: '{"type":"agent","id":"a1"}',
          attachedChat: 'c2',
          attachedOutside: 'outsideTools',
          attachedLabel: 'A chat',
          unsavedEdits: true,
        ),
        LostPhotoPlace(LostPhotoTool.draw, session: 'd1', card: 'k', slot: 2),
      ]) {
        final back = LostPhotoPlace.fromJson(
          jsonDecode(jsonEncode(place.toJson())),
        )!;
        expect(back.toJson(), place.toJson());
      }
      expect(LostPhotoPlace.fromJson({'tool': 'call'}), isNull);
      expect(LostPhotoPlace.fromJson('chat'), isNull);
    });
  });

  group('the launch after Android ended Buddy', () {
    late List<LostPhotoPlace> opened;

    Future<void> recover() => recoverLostPhotos(
      settings: settings(),
      photos: c.read(lostPhotosProvider.notifier),
      notices: c.read(notificationServiceProvider.notifier),
      l10n: _en,
      open: opened.add,
    );

    setUp(() => opened = []);

    Future<void> note(LostPhotoPlace place) =>
        settings().setString(lostPhotoPlaceKey, jsonEncode(place.toJson()));

    test('photos and their place: they wait for its screen, which opens; '
        'the note is cleared', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final photo = shot();
      _usePicker(
        _Picker(
          lost: LostDataResponse(
            files: [XFile(photo.path)],
            type: RetrieveType.image,
          ),
        ),
      );
      await note(const LostPhotoPlace(LostPhotoTool.draw, session: 'd1'));
      await recover();
      expect(opened.single.tool, LostPhotoTool.draw);
      expect(opened.single.session, 'd1');
      final waiting = c.read(lostPhotosProvider)!;
      expect(waiting.files.single.path, photo.path);
      expect(await noted(), isNull);
      expect(photo.existsSync(), isTrue, reason: 'its screen reads it');
      expect(notices(), isEmpty);
      // Taken once, by its own screen.
      final photos = c.read(lostPhotosProvider.notifier);
      expect(photos.take(LostPhotoTool.chat), isNull);
      expect(photos.take(LostPhotoTool.draw), isNotNull);
      expect(photos.take(LostPhotoTool.draw), isNull);
    });

    for (final (why, place) in [
      ('no place was noted', null),
      (
        'the chat was Incognito',
        const LostPhotoPlace(LostPhotoTool.chat, session: 'c', incognito: true),
      ),
      (
        'the Workshop was on an editor\'s unsaved values',
        const LostPhotoPlace(LostPhotoTool.workshop, unsavedEdits: true),
      ),
      (
        'the Workshop was over an editor, unsaved',
        const LostPhotoPlace(LostPhotoTool.workshop, inTab: false),
      ),
    ]) {
      test('photos with nowhere to go ($why): the notice says so once, kept '
          'in Notifications, and the copies go', () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        final photos = [shot(), shot()];
        _usePicker(
          _Picker(
            lost: LostDataResponse(
              files: [for (final p in photos) XFile(p.path)],
              type: RetrieveType.image,
            ),
          ),
        );
        if (place != null) await note(place);
        await recover();
        expect(notices(), [
          "A photo taken while Android closed Buddy couldn't be added.",
        ]);
        expect(
          c.read(notificationServiceProvider).single.level,
          NotificationLevel.warning,
        );
        expect(opened, isEmpty);
        expect(c.read(lostPhotosProvider), isNull);
        for (final p in photos) {
          expect(p.existsSync(), isFalse);
        }
        expect(await noted(), isNull);
      });
    }

    test('no photo kept (the picker was closed with none, or failed): '
        'nothing is said, and the note is cleared', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      for (final lost in [
        LostDataResponse.empty(),
        LostDataResponse(
          exception: PlatformException(code: 'no_available_camera'),
          type: RetrieveType.image,
        ),
      ]) {
        _usePicker(_Picker(lost: lost));
        await note(const LostPhotoPlace(LostPhotoTool.ocr));
        await recover();
        expect(await noted(), isNull);
      }
      expect(notices(), isEmpty);
      expect(opened, isEmpty);
      expect(c.read(lostPhotosProvider), isNull);
    });

    test('off Android nothing is asked', () async {
      final picker = _Picker(
        lost: LostDataResponse(files: [XFile(shot().path)]),
      );
      _usePicker(picker);
      for (final platform in TargetPlatform.values) {
        if (platform == TargetPlatform.android) continue;
        debugDefaultTargetPlatformOverride = platform;
        await recover();
      }
      expect(picker.lostAsked, 0);
      expect(opened, isEmpty);
    });

    test('the notice in Chinese', () {
      expect(_zh.lostPhotoNotAdded, 'Android 关闭 Buddy 时拍下的照片未能添加。');
    });

    test('each place\'s screen: its tab while on the bar, else its page over '
        'Tools; Chat is always the first tab', () {
      expect(lostPhotoLocation(LostPhotoTool.chat, const []), '/');
      expect(lostPhotoLocation(LostPhotoTool.draw, const ['draw']), '/draw');
      expect(lostPhotoLocation(LostPhotoTool.draw, const []), '/tools/draw');
      expect(lostPhotoLocation(LostPhotoTool.ocr, const ['ocr']), '/ocr');
      expect(
        lostPhotoLocation(LostPhotoTool.translate, const []),
        '/tools/translate',
      );
      expect(
        lostPhotoLocation(LostPhotoTool.workshop, const ['workshop']),
        '/workshop',
      );
    });

    test('the Workshop opens on the saved session, or a new one on what it '
        'was started on', () {
      expect(
        lostPhotoWorkshopRequest(
          const LostPhotoPlace(LostPhotoTool.workshop, session: 'w1'),
        )!.sessionId,
        'w1',
      );
      final started = lostPhotoWorkshopRequest(
        const LostPhotoPlace(
          LostPhotoTool.workshop,
          target: '{"type":"skill","id":"s1"}',
          attachedChat: 'c1',
          attachedOutside: 'outsideTools',
          attachedLabel: 'Trip',
        ),
      )!;
      expect(started.sessionId, isNull);
      expect(started.target?.type, 'skill');
      expect(started.target?.id, 's1');
      expect(started.attachedChat, 'c1');
      expect(started.attachedOutside, ChatEvidenceOutside.outsideTools);
      expect(started.attachedLabel, 'Trip');
      // A saved session opens even from an editor's page.
      expect(
        lostPhotoWorkshopRequest(
          const LostPhotoPlace(
            LostPhotoTool.workshop,
            session: 'w2',
            inTab: false,
          ),
        )!.sessionId,
        'w2',
      );
    });
  });

  group('each screen takes the photos waiting for it', () {
    Future<void> show(
      WidgetTester tester,
      Widget screen, {
      Size size = const Size(1100, 1600),
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await c.read(providersControllerProvider.future);
      await c.read(agentRegistryProvider.future);
      await tester.pumpWidget(l10nProviderHost(c, screen));
      await _settle(tester);
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = null;
    }

    List<String> pending(WidgetTester tester) =>
        tester.widget<ChatInputBar>(find.byType(ChatInputBar)).pendingImages;

    void deliver(LostPhotoPlace place, List<File> photos) => c
        .read(lostPhotosProvider.notifier)
        .deliver(LostPhotos(place, [for (final p in photos) XFile(p.path)]));

    testWidgets('Chat: a new chat\'s photo goes in the new chat\'s box', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final photo = shot();
      await show(tester, const ChatScreen());
      deliver(
        const LostPhotoPlace(LostPhotoTool.chat, session: 'gone', empty: true),
        [photo],
      );
      await _settle(tester, () => pending(tester).isNotEmpty);
      await _settle(tester);
      expect(pending(tester), hasLength(1));
      expect(photo.existsSync(), isFalse);
      expect(c.read(lostPhotosProvider), isNull);
      expect(notices(), isEmpty);
      await close(tester);
    });

    testWidgets('Chat: a saved chat opens again and its box takes the photo', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await SessionRepo(db).upsertSession(
        const SessionRow(
          id: 'c1',
          title: 'Whiteboard',
          createdAt: 1700000000000,
          updatedAt: 1700000000000,
        ),
      );
      final photo = shot();
      // Waiting before Chat is built, as at launch.
      deliver(const LostPhotoPlace(LostPhotoTool.chat, session: 'c1'), [photo]);
      await show(tester, const ChatScreen());
      await _settle(tester, () => pending(tester).isNotEmpty);
      await _settle(tester);
      expect(c.read(chatControllerProvider.notifier).currentSessionId, 'c1');
      expect(pending(tester), hasLength(1));
      expect(photo.existsSync(), isFalse);
      await close(tester);
    });

    testWidgets('Chat: a chat with messages that is gone says so, and adds '
        'nothing', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final photo = shot();
      await show(tester, const ChatScreen());
      deliver(const LostPhotoPlace(LostPhotoTool.chat, session: 'gone'), [
        photo,
      ]);
      await _settle(tester, () => notices().isNotEmpty);
      await _settle(tester);
      expect(notices(), [_en.lostPhotoNotAdded]);
      expect(pending(tester), isEmpty);
      expect(photo.existsSync(), isFalse);
      await close(tester);
    });

    testWidgets('the Workshop tool\'s tab takes its photo once its session '
        'is open', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final photo = shot();
      deliver(const LostPhotoPlace(LostPhotoTool.workshop), [photo]);
      await show(tester, const WorkshopScreen(inTab: true));
      await _settle(tester, () => pending(tester).isNotEmpty);
      await _settle(tester);
      expect(pending(tester), hasLength(1));
      expect(photo.existsSync(), isFalse);
      expect(notices(), isEmpty);
      await close(tester);
    });

    testWidgets('a Workshop over an editor leaves the photo to the tab', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final photo = shot();
      deliver(const LostPhotoPlace(LostPhotoTool.workshop), [photo]);
      await show(tester, const WorkshopScreen());
      await _settle(tester);
      expect(pending(tester), isEmpty);
      expect(c.read(lostPhotosProvider), isNotNull);
      expect(photo.existsSync(), isTrue);
      await close(tester);
    });

    testWidgets('Draw: a new canvas\'s photo becomes a reference', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final photo = shot();
      deliver(
        const LostPhotoPlace(LostPhotoTool.draw, session: 'new', empty: true),
        [photo],
      );
      await show(tester, const DrawScreen());
      List<ReferenceImage> references() =>
          c.read(drawControllerProvider).draft.references;
      await _settle(tester, () => references().isNotEmpty);
      await _settle(tester);
      expect(references(), hasLength(1));
      expect(photo.existsSync(), isFalse);
      expect(notices(), isEmpty);
      await close(tester);
    });

    group('Draw: a lost reference\'s place', () {
      /// A saved edit whose one reference picture is gone; its card's id.
      Future<String> seed() async {
        final store = c.read(attachmentStoreProvider);
        final ref = await store.saveReference(
          bytes: _png(32, 24, 40),
          mime: 'image/png',
        );
        final out = await store.save(bytes: _png(16, 16, 9), mime: 'image/png');
        await store.incRef(out);
        final drawing = Drawing(
          id: '1700000000000-a-x.0',
          sessionId: 's1',
          prompt: 'Make the sky purple',
          modelRef: 'p/m',
          attachmentId: out,
          createdAt: 1700000000000,
          size: '1024x1024',
          request: {
            'prompt': 'Make the sky purple',
            'agentInstruction': '',
            'size': '1024x1024',
            'quality': 'auto',
            'n': 1,
            'referenceIds': [ref],
          },
        );
        await DrawingsRepo(db).insert(drawing);
        await File((await store.backingPath(ref))!).delete();
        return drawing.cardId;
      }

      testWidgets('the session opens again and the photo fills it', (
        tester,
      ) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        final card = await tester.runAsync(seed);
        final again = _png(32, 24, 7);
        final photo = shot(again);
        deliver(
          LostPhotoPlace(
            LostPhotoTool.draw,
            session: 's1',
            card: card,
            slot: 0,
          ),
          [photo],
        );
        await show(tester, const DrawScreen());
        DrawAttempt? attempt() =>
            c.read(drawControllerProvider).attempts.firstOrNull;
        await _settle(
          tester,
          () =>
              attempt() != null && attempt()!.request.missingReferences.isEmpty,
        );
        await _settle(tester);
        expect(c.read(drawControllerProvider.notifier).currentSessionId, 's1');
        expect(attempt()!.request.missingReferences, isEmpty);
        expect(attempt()!.request.references.single.bytes, again);
        expect(photo.existsSync(), isFalse);
        expect(notices(), isEmpty);
        await close(tester);
      });

      testWidgets('a card that is no longer there says so', (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        await tester.runAsync(seed);
        final photo = shot();
        deliver(
          const LostPhotoPlace(
            LostPhotoTool.draw,
            session: 's1',
            card: 'another',
            slot: 0,
          ),
          [photo],
        );
        await show(tester, const DrawScreen());
        await _settle(tester, () => notices().isNotEmpty);
        await _settle(tester);
        expect(notices(), [_en.lostPhotoNotAdded]);
        expect(
          c
              .read(drawControllerProvider)
              .attempts
              .single
              .request
              .missingReferences,
          [0],
        );
        expect(photo.existsSync(), isFalse);
        await close(tester);
      });
    });

    testWidgets('OCR reads the photo as a picked one', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final ocr = _Ocr();
      within([ocrToolControllerProvider.overrideWith(() => ocr)]);
      final photo = shot();
      deliver(const LostPhotoPlace(LostPhotoTool.ocr), [photo]);
      await show(tester, const OcrScreen(), size: const Size(800, 1200));
      await _settle(tester, () => ocr.read.isNotEmpty);
      await _settle(tester);
      expect(ocr.read.single, _jpeg);
      expect(photo.existsSync(), isFalse);
      await close(tester);
    });

    testWidgets('Translate makes a card of each photo', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      within([translateControllerProvider.overrideWith(_Translate.new)]);
      final photos = [shot(), shot(_png(20, 20, 3))];
      deliver(const LostPhotoPlace(LostPhotoTool.translate), photos);
      await show(tester, const TranslateScreen());
      final translate =
          c.read(translateControllerProvider.notifier) as _Translate;
      await _settle(tester, () => translate.added.length == 2);
      await _settle(tester);
      expect(translate.added, [_jpeg, _png(20, 20, 3)]);
      for (final p in photos) {
        expect(p.existsSync(), isFalse);
      }
      await close(tester);
    });
  });

  // Each screen notes its place while its camera or photo picker is open.
  group('the pickers note where their photos go', () {
    late Map<String, Object?>? during;

    void picker() {
      during = null;
      _usePicker(
        _Picker(
          picked: () => XFile(shot().path),
          onPick: () async {
            final text = await noted();
            during = text == null
                ? null
                : jsonDecode(text) as Map<String, Object?>;
          },
        ),
      );
    }

    Future<void> show(WidgetTester tester, Widget screen) async {
      tester.view.physicalSize = const Size(1100, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await c.read(providersControllerProvider.future);
      await c.read(agentRegistryProvider.future);
      await tester.pumpWidget(l10nProviderHost(c, screen));
      await _settle(tester);
    }

    Future<void> attach(WidgetTester tester, String option) async {
      await tester.tap(findTooltip(_en.chatAddAttachment));
      await tester.pumpAndSettle();
      tester
          .widget<ComposerAttachmentPanel>(find.byType(ComposerAttachmentPanel))
          .options
          .singleWhere((o) => o.label == option)
          .onTap();
      await _settle(tester, () => during != null);
      await _settle(tester);
    }

    for (final option in ['camera', 'photo']) {
      testWidgets('Chat\'s $option: this chat, new', (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        picker();
        await show(tester, const ChatScreen());
        await attach(
          tester,
          option == 'camera' ? _en.chatAttachCamera : _en.chatAttachPhoto,
        );
        expect(during, {
          'tool': 'chat',
          'session': c.read(chatControllerProvider.notifier).currentSessionId,
          'empty': true,
        });
        expect(await tester.runAsync(noted), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('the Workshop\'s $option: its session, in the tab', (
        tester,
      ) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        picker();
        await show(tester, const WorkshopScreen(inTab: true));
        await attach(
          tester,
          option == 'camera' ? _en.chatAttachCamera : _en.chatAttachPhoto,
        );
        expect(during, {'tool': 'workshop'});
        expect(await tester.runAsync(noted), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        debugDefaultTargetPlatformOverride = null;
      });
    }

    for (final option in ['Camera', 'Photo']) {
      testWidgets('Draw\'s $option: the canvas', (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        picker();
        within([drawControllerProvider.overrideWith(_Draw.new)]);
        await show(tester, const DrawScreen());
        await tester.tap(findTooltip(_en.drawAddReference));
        await tester.pumpAndSettle();
        await tester.tap(
          findTooltip(
            option == 'Camera' ? _en.chatAttachCamera : _en.chatAttachPhoto,
          ),
        );
        await _settle(tester, () => during != null);
        await _settle(tester);
        expect(during, {
          'tool': 'draw',
          'session': c.read(drawControllerProvider.notifier).currentSessionId,
          'empty': true,
        });
        expect(await tester.runAsync(noted), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        debugDefaultTargetPlatformOverride = null;
      });
    }

    testWidgets('OCR\'s Take photo and Choose image', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      within([ocrToolControllerProvider.overrideWith(_Ocr.new)]);
      picker();
      await show(tester, const OcrScreen());
      for (final option in [_en.ocrActionTakePhoto, _en.ocrActionChooseImage]) {
        during = null;
        await tester.tap(find.text(option));
        await _settle(tester, () => during != null);
        await _settle(tester);
        expect(during, {'tool': 'ocr'}, reason: option);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('Translate\'s Take photo and Choose image', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      within([translateControllerProvider.overrideWith(_Translate.new)]);
      picker();
      await show(tester, const TranslateScreen());
      for (final option in [_en.ocrActionTakePhoto, _en.ocrActionChooseImage]) {
        during = null;
        await tester.tap(findTooltip(option));
        await _settle(tester, () => during != null);
        await _settle(tester);
        expect(during, {'tool': 'translate'}, reason: option);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = null;
    });
  });

  test('the Chat guide says a photo comes back, and DESIGN.md the rule, in '
      'English and Chinese', () {
    String folded(String path) =>
        File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    expect(
      folded('website/content/en/tools/chat.md'),
      contains(
        'On Android, if your phone closes Buddy in the background while the '
        'camera or the photo picker is open, the photo you take or pick is '
        'not lost: when Buddy opens again, it goes where it was going, this '
        "chat's message box (in the Workshop, Draw, OCR and Translate, "
        'theirs). If that place is gone, such as an Incognito chat, which '
        'ends when Buddy closes, Buddy says *"${_en.lostPhotoNotAdded}"*',
      ),
    );
    expect(
      folded('website/content/zh/tools/chat.md'),
      contains('Buddy 会提示*“${_zh.lostPhotoNotAdded}”*'),
    );
    final design = folded('DESIGN.md');
    expect(design, contains('(owner, 2026-11-30, PLAT-41 A,'));
    expect(
      design,
      contains('“${_en.lostPhotoNotAdded}” / “${_zh.lostPhotoNotAdded}”'),
    );
  });
}
