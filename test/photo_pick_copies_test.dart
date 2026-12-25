import 'dart:io';
import 'dart:math';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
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
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/file_picking.dart';
import 'package:buddy/ui/image_picking.dart';
import 'package:buddy/ui/widgets/composer_shell.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// DATA-64 line 6 (twenty-third review): every photo a phone's picker or
/// camera hands Buddy is a copy in Buddy's own folder (on an iPhone or iPad
/// the runner's tmp/chat_photo_* and image_picker's tmp/image_picker_*, on
/// Android image_picker's in the cache folder), the original with its
/// location since ORIG-PICKER C, and nothing deleted one: they piled up
/// until iOS purged tmp or Delete all data ran. Each is now deleted once it
/// has been read, as Android's File picks are (REG-249 line 5), whether
/// Buddy could use it or not; no other file is.

final _en = lookupAppLocalizations(const Locale('en'));
final _random = Random();

/// A small JPEG Buddy reads.
final _jpeg = Uint8List.fromList(
  img.encodeJpg(img.Image(width: 40, height: 30), quality: 90),
);

/// A JPEG as a phone makes one of a picture Buddy can't read (a HEIC).
final _phoneJpeg = Uint8List.fromList(
  img.encodeJpg(img.Image(width: 48, height: 64), quality: 90),
);

/// Bytes no decoder reads.
final _junk = Uint8List.fromList(List.filled(64, 7));

/// A file named [name] in [folder] (the system temp folder, iOS's tmp/,
/// unless named), as a picker leaves its copy; gone at the test's end.
File _copy(String name, List<int> bytes, {Directory? folder}) {
  final file = File('${(folder ?? Directory.systemTemp).path}/$name')
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(bytes);
  addTearDown(() {
    if (file.existsSync()) file.deleteSync();
  });
  return file;
}

String _unique() =>
    '${DateTime.now().microsecondsSinceEpoch}_${_random.nextInt(1 << 30)}';

/// A UUID as image_picker names a folder of one library photo on Android.
String _uuid() {
  String hex(int n) => [
    for (var i = 0; i < n; i++) _random.nextInt(16).toRadixString(16),
  ].join();
  return '${hex(8)}-${hex(4)}-${hex(4)}-${hex(4)}-${hex(12)}';
}

/// Android's cache folder, for path_provider.
class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.cache, [String? support]) : support = support ?? cache;
  final String cache;
  final String support;
  @override
  Future<String?> getTemporaryPath() async => cache;
  @override
  Future<String?> getApplicationSupportPath() async => support;
}

/// A phone's image_picker, handing back [library] for a library pick and
/// [shot] for the camera.
class _Picker extends ImagePickerPlatform {
  _Picker({this.library = const [], this.shot});
  final List<XFile> library;
  final XFile? shot;

  @override
  Future<List<XFile>> getMultiImageWithOptions({
    MultiImagePickerOptions options = const MultiImagePickerOptions(),
  }) async => library;

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async => source == ImageSource.camera ? shot : library.firstOrNull;
}

/// The runner's channels as an iPhone answers them: `chat_photo_originals`
/// with [originals], and `chat_image_thumbnail` with the phone's JPEG of a
/// HEIC and no picture for anything else.
void _iphoneRunner(List<String> originals) {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const picker = MethodChannel('chat_photo_originals');
  const thumbnail = MethodChannel('chat_image_thumbnail');
  messenger
    ..setMockMethodCallHandler(
      picker,
      (call) async => {'paths': originals, 'notLoaded': 0},
    )
    ..setMockMethodCallHandler(thumbnail, (call) async {
      final path = (call.arguments as Map)['path'] as String;
      if (path.endsWith('.heic')) return _phoneJpeg;
      throw PlatformException(code: 'unreadable');
    });
  addTearDown(() {
    messenger
      ..setMockMethodCallHandler(picker, null)
      ..setMockMethodCallHandler(thumbnail, null);
  });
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
    await tester.pump(const Duration(milliseconds: 20));
    if (until == null && frame >= 40) return;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('deletePhotoCopies', () {
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    test('on an iPhone, the runner\'s and image_picker\'s copies in tmp/ go, '
        'nothing else', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final picked = _copy('chat_photo_${_unique()}.heic', _junk);
      final shot = _copy('image_picker_${_unique()}.jpg', _jpeg);
      final other = _copy('photo_${_unique()}.jpg', _jpeg);
      final nested = _copy(
        'chat_photo_${_unique()}.jpg',
        _jpeg,
        folder: Directory('${Directory.systemTemp.path}/kept_${_unique()}'),
      );
      addTearDown(() => nested.parent.deleteSync(recursive: true));
      await deletePhotoCopies([
        XFile(picked.path),
        XFile(shot.path),
        XFile(other.path),
        XFile(nested.path),
        XFile('${Directory.systemTemp.path}/chat_photo_${_unique()}.jpg'),
        XFile.fromData(_jpeg, name: 'data.jpg'),
        null,
      ]);
      expect(picked.existsSync(), isFalse);
      expect(shot.existsSync(), isFalse);
      expect(other.existsSync(), isTrue);
      expect(nested.existsSync(), isTrue);
    });

    test('on Android, image_picker\'s copies in the cache folder go, a '
        'library photo\'s folder with it; nothing else', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final cache = Directory.systemTemp.createTempSync('cache-');
      final elsewhere = Directory.systemTemp.createTempSync('gallery-');
      addTearDown(() {
        cache.deleteSync(recursive: true);
        elsewhere.deleteSync(recursive: true);
      });
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(cache.path);
      addTearDown(() => PathProviderPlatform.instance = previous);
      final pickFolder = Directory('${cache.path}/${_uuid()}');
      final library = _copy('IMG_0001.jpg', _jpeg, folder: pickFolder);
      final shared = Directory('${cache.path}/${_uuid()}');
      final first = _copy('IMG_0002.jpg', _jpeg, folder: shared);
      final second = _copy('IMG_0003.jpg', _jpeg, folder: shared);
      final camera = _copy('${_uuid()}8424.jpg', _jpeg, folder: cache);
      final scaled = _copy('scaled_IMG_0004.jpg', _jpeg, folder: cache);
      final notAPick = _copy(
        'IMG_0005.jpg',
        _jpeg,
        folder: Directory('${cache.path}/thumbnails'),
      );
      final deeper = _copy(
        'IMG_0006.jpg',
        _jpeg,
        folder: Directory('${pickFolder.path}/${_uuid()}'),
      );
      final gallery = _copy('IMG_0007.jpg', _jpeg, folder: elsewhere);
      await deletePhotoCopies([
        for (final f in [
          library,
          first,
          camera,
          scaled,
          notAPick,
          deeper,
          gallery,
        ])
          XFile(f.path),
      ]);
      expect(library.existsSync(), isFalse);
      expect(camera.existsSync(), isFalse);
      expect(scaled.existsSync(), isFalse);
      expect(first.existsSync(), isFalse);
      // A folder still holding a file stays, with it.
      expect(second.existsSync(), isTrue);
      expect(notAPick.existsSync(), isTrue);
      expect(deeper.existsSync(), isTrue);
      expect(gallery.existsSync(), isTrue);

      deeper.deleteSync();
      deeper.parent.deleteSync();
      await deletePhotoCopies([XFile(library.path)]);
      expect(
        pickFolder.existsSync(),
        isTrue,
        reason: 'a copy already gone deletes nothing',
      );
      _copy('IMG_0008.jpg', _jpeg, folder: pickFolder);
      await deletePhotoCopies([XFile('${pickFolder.path}/IMG_0008.jpg')]);
      expect(pickFolder.existsSync(), isFalse);
    });

    test('on a computer, where the pickers hand over the user\'s own files, '
        'nothing is deleted', () async {
      // Files shaped as a phone's copies are, with a temp folder to find.
      final cache = Directory.systemTemp.createTempSync('desktop-cache-');
      addTearDown(() => cache.deleteSync(recursive: true));
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(cache.path);
      addTearDown(() => PathProviderPlatform.instance = previous);
      for (final platform in [
        TargetPlatform.linux,
        TargetPlatform.macOS,
        TargetPlatform.windows,
        TargetPlatform.fuchsia,
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        final files = [
          _copy('chat_photo_${_unique()}.jpg', _jpeg),
          _copy('image_picker_${_unique()}.jpg', _jpeg, folder: cache),
          _copy(
            'IMG_0001.jpg',
            _jpeg,
            folder: Directory('${cache.path}/${_uuid()}'),
          ),
        ];
        await deletePhotoCopies([for (final f in files) XFile(f.path)]);
        for (final file in files) {
          expect(file.existsSync(), isTrue, reason: '$platform ${file.path}');
        }
      }
    });

    test('with no cache folder to tell a copy by, nothing is deleted and '
        'nothing is thrown', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _NoPaths();
      addTearDown(() => PathProviderPlatform.instance = previous);
      final file = _copy('${_uuid()}1.jpg', _jpeg);
      await deletePhotoCopies([XFile(file.path)]);
      expect(file.existsSync(), isTrue);
    });
  });

  test('pickImages on a phone reads each copy, then deletes it', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final first = _copy('image_picker_${_unique()}.jpg', _jpeg);
    final second = _copy('image_picker_${_unique()}.png', _junk);
    _usePicker(_Picker(library: [XFile(first.path), XFile(second.path)]));
    final picked = await pickImages(_en, settings: null);
    expect(picked.map((p) => p.bytes), [_jpeg, _junk]);
    expect(first.existsSync(), isFalse);
    expect(second.existsSync(), isFalse);
  });

  group('Chat and the Workshop', () {
    late AppDatabase db;
    late ProviderContainer c;
    late Directory support;

    setUp(() async {
      support = await Directory.systemTemp.createTemp('photo-copies-');
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(support.path);
      addTearDown(() => PathProviderPlatform.instance = previous);
      db = AppDatabase(NativeDatabase.memory());
      await markWorkshopIntroSeen(db);
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          attachmentStoreProvider.overrideWithValue(AttachmentStore(db)),
          chatControllerProvider.overrideWith(_Chat.new),
        ],
      );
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
          // The Workshop's helper needs tools.
          caps: ent.ModelCapabilities(vision: true, tools: true),
        ),
      );
      await c.read(providersControllerProvider.future);
      await c.read(agentRegistryProvider.future);
    });

    tearDown(() async {
      c.dispose();
      await db.close();
      await support.delete(recursive: true);
    });

    Future<void> attach(
      WidgetTester tester,
      String screen,
      String option,
      int expected,
    ) async {
      tester.view.physicalSize = const Size(1100, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          screen == 'chat' ? const ChatScreen() : const WorkshopScreen(),
        ),
      );
      await tester.pumpAndSettle();
      if (screen == 'workshop') {
        c.read(workshopControllerProvider.notifier).setModel('p/m');
        await tester.pumpAndSettle();
      }
      await tester.tap(findTooltip(_en.chatAddAttachment));
      await tester.pumpAndSettle();
      tester
          .widget<ComposerAttachmentPanel>(find.byType(ComposerAttachmentPanel))
          .options
          .singleWhere((o) => o.label == option)
          .onTap();
      await tester.pump();
      int pending() => tester
          .widget<ChatInputBar>(find.byType(ChatInputBar))
          .pendingImages
          .length;
      await _settle(tester, () => pending() >= expected);
      // The deletion runs after the last read; let it finish.
      await _settle(tester);
      expect(pending(), expected);
      await tester.pumpWidget(const SizedBox.shrink());
    }

    for (final screen in ['chat', 'workshop']) {
      testWidgets('$screen on an iPhone: Photo deletes the runner\'s copies '
          'once read, the one Buddy couldn\'t use too', (tester) async {
        final jpeg = _copy('chat_photo_${_unique()}.jpg', _jpeg);
        final heic = _copy('chat_photo_${_unique()}.heic', _junk);
        final unreadable = _copy('chat_photo_${_unique()}.dng', _junk);
        _iphoneRunner([jpeg.path, heic.path, unreadable.path]);
        _usePicker(_Picker());
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        try {
          await attach(tester, screen, _en.chatAttachPhoto, 2);
          expect(jpeg.existsSync(), isFalse);
          expect(heic.existsSync(), isFalse);
          expect(unreadable.existsSync(), isFalse);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });

      testWidgets('$screen on an iPhone: Camera deletes image_picker\'s '
          'shot once read', (tester) async {
        final shot = _copy('image_picker_${_unique()}.jpg', _jpeg);
        _iphoneRunner(const []);
        _usePicker(_Picker(shot: XFile(shot.path)));
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        try {
          await attach(tester, screen, _en.chatAttachCamera, 1);
          expect(shot.existsSync(), isFalse);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });

      testWidgets('$screen on Android: Photo and Camera delete '
          'image_picker\'s copies once read', (tester) async {
        final cache = Directory('${support.path}/cache')..createSync();
        PathProviderPlatform.instance = _Paths(cache.path, support.path);
        final library = _copy(
          'IMG_0001.jpg',
          _jpeg,
          folder: Directory('${cache.path}/${_uuid()}'),
        );
        final shot = _copy('${_uuid()}77.jpg', _jpeg, folder: cache);
        _usePicker(
          _Picker(library: [XFile(library.path)], shot: XFile(shot.path)),
        );
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        try {
          await attach(tester, screen, _en.chatAttachPhoto, 1);
          expect(library.existsSync(), isFalse);
          expect(library.parent.existsSync(), isFalse);
          await attach(tester, screen, _en.chatAttachCamera, 1);
          expect(shot.existsSync(), isFalse);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }
  });

  group('Draw', () {
    Future<ProviderContainer> show(WidgetTester tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          drawControllerProvider.overrideWith(_ReferenceDraw.new),
          chatControllerProvider.overrideWith(_EmptyChat.new),
        ],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        container.dispose();
        await tester.runAsync(db.close);
      });
      await tester.pumpWidget(l10nProviderHost(container, const DrawScreen()));
      await tester.pumpAndSettle();
      return container;
    }

    Future<void> add(WidgetTester tester, String option) async {
      await tester.tap(findTooltip(_en.drawAddReference));
      await tester.pumpAndSettle();
      await tester.tap(findTooltip(option));
      await _settle(tester);
    }

    List<ReferenceImage> references(ProviderContainer c) =>
        c.read(drawControllerProvider).draft.references;

    testWidgets('on an iPhone, Add reference\'s Photo and Camera delete their '
        'copies once read, the one Draw couldn\'t use too', (tester) async {
      final jpeg = _copy('chat_photo_${_unique()}.jpg', _jpeg);
      final heic = _copy('chat_photo_${_unique()}.heic', _junk);
      final unreadable = _copy('chat_photo_${_unique()}.dng', _junk);
      final shot = _copy('image_picker_${_unique()}.jpg', _jpeg);
      _iphoneRunner([jpeg.path, heic.path, unreadable.path]);
      _usePicker(_Picker(shot: XFile(shot.path)));
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        final c = await show(tester);
        await add(tester, _en.chatAttachPhoto);
        expect(references(c).map((r) => r.bytes), [_jpeg, _phoneJpeg]);
        expect(jpeg.existsSync(), isFalse);
        expect(heic.existsSync(), isFalse);
        expect(unreadable.existsSync(), isFalse);

        await add(tester, _en.chatAttachCamera);
        expect(references(c), hasLength(3));
        expect(shot.existsSync(), isFalse);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });

  testWidgets('OCR on an iPhone: Choose image and Take photo delete '
      'image_picker\'s copies once read', (tester) async {
    final library = _copy('image_picker_${_unique()}.png', _png());
    final shot = _copy('image_picker_${_unique()}.jpg', _jpeg);
    _usePicker(_Picker(library: [XFile(library.path)], shot: XFile(shot.path)));
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final db = AppDatabase(NativeDatabase.memory());
    final ocr = _Ocr();
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ocrToolControllerProvider.overrideWith(() => ocr),
        ocrServiceProvider.overrideWithValue(
          OcrService(resolveModel: () async => null),
        ),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await tester.runAsync(db.close);
    });
    try {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(l10nProviderHost(container, const OcrScreen()));
      await _settle(tester);
      await tester.tap(find.text(_en.ocrActionChooseImage));
      await _settle(tester, () => ocr.read.isNotEmpty);
      await _settle(tester);
      expect(ocr.read.single, _png());
      expect(library.existsSync(), isFalse);

      await tester.tap(find.text(_en.ocrActionTakePhoto));
      await _settle(tester, () => ocr.read.length > 1);
      await _settle(tester);
      expect(ocr.read.last, _jpeg);
      expect(shot.existsSync(), isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('Translate on an iPhone: Choose image and Take photo delete '
      'image_picker\'s copies once read', (tester) async {
    final library = _copy('image_picker_${_unique()}.png', _png());
    final shot = _copy('image_picker_${_unique()}.jpg', _jpeg);
    _usePicker(_Picker(library: [XFile(library.path)], shot: XFile(shot.path)));
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        translateControllerProvider.overrideWith(_Translate.new),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
        ocrServiceProvider.overrideWithValue(_PrewarmlessOcr()),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await tester.runAsync(db.close);
    });
    try {
      await tester.pumpWidget(
        l10nProviderHost(container, const TranslateScreen()),
      );
      await _settle(tester);
      final translate =
          container.read(translateControllerProvider.notifier) as _Translate;
      await tester.tap(findTooltip(_en.ocrActionChooseImage));
      await _settle(tester, () => translate.added.isNotEmpty);
      await _settle(tester);
      expect(translate.added.single, _png());
      expect(library.existsSync(), isFalse);

      await tester.tap(findTooltip(_en.ocrActionTakePhoto));
      await _settle(tester, () => translate.added.length > 1);
      await _settle(tester);
      expect(translate.added.last, _jpeg);
      expect(shot.existsSync(), isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}

Uint8List _png() =>
    Uint8List.fromList(img.encodePng(img.Image(width: 200, height: 60)));

class _NoPaths extends PathProviderPlatform with MockPlatformInterfaceMixin {}

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState(modelRef: 'p/m');
}

class _EmptyChat extends ChatController {
  @override
  ChatState build() => const ChatState();
}

class _ReferenceDraw extends DrawController {
  @override
  DrawState build() => const DrawState(
    draft: DrawDraft(modelRef: 'p/m'),
    capabilities: ImageCapabilities(maxReferences: 4, supportsMask: true),
  );
}

/// OCR's history, keeping what each pick read.
class _Ocr extends OcrToolController {
  final read = <Uint8List>[];

  @override
  OcrToolState build() => OcrToolState(entries: const []);

  @override
  Future<void> recognize(Uint8List bytes, {String? mime}) async =>
      read.add(bytes);
}

/// Translate, keeping the pictures each pick added.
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
