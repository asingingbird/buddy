import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_attachment_policy.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_image_picker.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/widgets/composer_shell.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/hidden_details_samples.dart';
import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

// CHAT-57.1 A (owner, 2026-11-28): every decode failure counts as a picture
// Buddy can't read. A picture Buddy's decoder knows but can't finish (a PNG
// with a bad checksum, an unusual CMYK JPEG, one over the decoder's pixel
// budget) went to no phone decoder, and in Chat and the Workshop ended in a
// saved "Something went wrong." that dropped the rest of the pick. On a
// computer it now gets the attachment warning, not saved, and the other
// photos of the pick are still added; on a phone it goes to the phone's
// decoder, as a HEIC does.
//
// REG-315.2 C (owner, 2026-11-28): on a computer, a picture Chat's or the
// Workshop's File hands back (typed past the dialog's filter) is still added
// when Buddy reads it, a JPEG, PNG or WebP of at most 10 MB; a HEIC or one
// over 10 MB, which needs a phone's decoder, gets the same attachment warning
// instead of the saved error.

final _en = lookupAppLocalizations(const Locale('en'));

/// A PNG of [width] x [height] px whose IDAT chunk has a wrong checksum:
/// the image package knows it as a PNG and throws as it decodes it.
Uint8List _damagedPng({int width = 64, int height = 48}) {
  final png = Uint8List.fromList(
    img.encodePng(img.Image(width: width, height: height)),
  );
  // Chunks follow the 8-byte signature: length, type, data, checksum.
  var at = 8;
  while (at + 8 <= png.length) {
    final length = ByteData.sublistView(png, at, at + 4).getUint32(0);
    if (String.fromCharCodes(png, at + 4, at + 8) == 'IDAT') {
      png[at + 8 + length] ^= 0xff;
      return png;
    }
    at += 12 + length;
  }
  throw StateError('no IDAT chunk');
}

/// A 2400 x 200 animated WebP of two frames (chat_attachment_policy_test's)
/// whose EXIF chunk, which its VP8X header announces, is cut to 4 bytes:
/// the image package's whole decode throws as it reads it (CHAT-65 line 1).
Uint8List _cutExifWebP() {
  final animation = base64Decode(
    'UklGRoQAAABXRUJQVlA4WAoAAAACAAAAXwkAxwAAQU5JTQYAAAAAAAAAAABBTk1GKAAAAF'
    'gCAAAAAK8EAMcAAMgAAAJWUDhMDwAAAC+vxDEABxD9j/4HIqL/AQBBTk1GKAAAAFgCAAAA'
    'AK8EAMcAAMgAAABWUDhMDwAAAC+vxDEABxDR//4HIqL/AQA=',
  );
  final webp = Uint8List.fromList([
    ...animation,
    ...ascii.encode('EXIF'),
    4, 0, 0, 0, // The chunk's size.
    0x49, 0x49, 0x2a, 0x00, // A TIFF header's first four bytes.
  ]);
  // RIFF's size, and VP8X's EXIF flag.
  ByteData.sublistView(webp).setUint32(4, webp.length - 8, Endian.little);
  webp[20] |= 0x08;
  return webp;
}

/// A JPEG every model takes as it is.
final _goodJpeg = Uint8List.fromList(
  img.encodeJpg(img.Image(width: 40, height: 30)),
);

/// A JPEG as a phone's decoder makes one of a picture Buddy can't read.
final _phoneJpeg = Uint8List.fromList(
  img.encodeJpg(img.Image(width: 48, height: 64), quality: 90),
);

/// Answers `chat_image_thumbnail` as a phone does, with [_phoneJpeg]; the
/// paths it was asked for.
List<Object?> _phoneDecoder() {
  final asked = <Object?>[];
  const channel = MethodChannel('chat_image_thumbnail');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    asked.add((call.arguments as Map)['path']);
    return _phoneJpeg;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  return asked;
}

/// file_selector on a computer: hands back [files] for every dialog.
class _Selector extends FileSelectorPlatform {
  List<XFile> files = const [];

  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => files;
}

/// image_picker on a phone, handing back [files] for Photo.
class _Photos extends ImagePickerPlatform {
  _Photos(this.files);
  final List<XFile> files;

  @override
  Future<List<XFile>> getMultiImageWithOptions({
    MultiImagePickerOptions options = const MultiImagePickerOptions(),
  }) async => files;
}

/// The app's support folder, where the attachment store keeps its files.
class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState(modelRef: 'p/m');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('a picture Buddy\'s decoder knows but can\'t decode', () {
    test('is one Buddy can\'t read, for Chat\'s and OCR\'s fitting alike', () {
      expect(() => normalizeChatImage(_damagedPng()), throwsFormatException);
      // Over 8000 px, so OCR's Vision decodes it to fit it.
      expect(
        () => fitVisionImage(_damagedPng(width: 8001, height: 1)),
        throwsFormatException,
      );
      // A sound one is still read.
      final sound = Uint8List.fromList(
        img.encodePng(img.Image(width: 64, height: 48)),
      );
      expect(normalizeChatImage(sound), sound);
    });

    // Buddy decodes an animation's first frame itself (CHAT-57 line 3) and
    // read the WebP's EXIF outside the image package's guard, so the error
    // escaped as itself, not a picture Buddy can't read (CHAT-65 line 1).
    test('an animated WebP whose EXIF is cut short likewise', () async {
      expect(
        () => img.decodeImage(_cutExifWebP()),
        throwsA(isA<img.ImageException>()),
      );
      expect(() => normalizeChatImage(_cutExifWebP()), throwsFormatException);

      final directory = await Directory.systemTemp.createTemp('unreadable-');
      addTearDown(() => directory.delete(recursive: true));
      final path = '${directory.path}/moving.webp';
      File(path).writeAsBytesSync(_cutExifWebP());
      final asked = _phoneDecoder();

      final bytes = await readChatImage(XFile(path));

      expect(asked, [path]);
      expect(bytes, _phoneJpeg);
    });

    test('goes to the phone\'s decoder, which makes it a JPEG, as a HEIC '
        'does', () async {
      final directory = await Directory.systemTemp.createTemp('unreadable-');
      addTearDown(() => directory.delete(recursive: true));
      final path = '${directory.path}/scan.png';
      File(path).writeAsBytesSync(_damagedPng());
      final asked = _phoneDecoder();

      final bytes = await readChatImage(XFile(path));

      expect(asked, [path]);
      expect(bytes, _phoneJpeg);
    });
  });

  // A computer answers no `chat_image_thumbnail`: no mock here, as on Linux.
  test('a computer, with no phone decoder to ask, refuses a HEIC and a '
      'picture over 10 MB as pictures Buddy can\'t read', () async {
    final directory = await Directory.systemTemp.createTemp('no-device-');
    addTearDown(() => directory.delete(recursive: true));
    final heic = File('${directory.path}/IMG_0001.HEIC')
      ..writeAsBytesSync(heicWithDetails());
    final large = File('${directory.path}/large.jpg')
      ..writeAsBytesSync(_goodJpeg);
    final handle = large.openSync(mode: FileMode.append)
      ..truncateSync(chatImageBytesLimit + 1);
    handle.closeSync();
    final small = File('${directory.path}/small.jpg')
      ..writeAsBytesSync(_goodJpeg);

    await expectLater(readChatImage(XFile(heic.path)), throwsFormatException);
    await expectLater(readChatImage(XFile(large.path)), throwsFormatException);
    expect(await readChatImage(XFile(small.path)), _goodJpeg);
  });

  group('Chat and the Workshop', () {
    late AppDatabase db;
    late ProviderContainer c;
    late Directory dir;
    late _Selector selector;
    late FileSelectorPlatform oldSelector;
    late PathProviderPlatform oldPaths;

    setUp(() async {
      oldSelector = FileSelectorPlatform.instance;
      FileSelectorPlatform.instance = selector = _Selector();
      dir = await Directory.systemTemp.createTemp('unreadable-pick-');
      oldPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(dir.path);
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
          caps: ent.ModelCapabilities(
            vision: true,
            documents: true,
            tools: true,
          ),
        ),
      );
      await c.read(providersControllerProvider.future);
      await c.read(agentRegistryProvider.future);
    });

    tearDown(() async {
      c.dispose();
      await db.close();
      await dir.delete(recursive: true);
      FileSelectorPlatform.instance = oldSelector;
      PathProviderPlatform.instance = oldPaths;
    });

    /// [bytes] in a file named [name], at [size] bytes when given (the rest
    /// zeros).
    Future<String> file(
      WidgetTester tester,
      String name,
      List<int> bytes, {
      int? size,
    }) async {
      late String path;
      await tester.runAsync(() async {
        final written = await File('${dir.path}/$name').writeAsBytes(bytes);
        if (size != null) {
          final handle = await written.open(mode: FileMode.append);
          await handle.truncate(size);
          await handle.close();
        }
        path = written.path;
      });
      return path;
    }

    Future<void> show(WidgetTester tester, String screen) async {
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
    }

    Future<void> choose(WidgetTester tester, String option) async {
      // A new Workshop session on a computer shows its options at once.
      if (find.byType(ComposerAttachmentPanel).evaluate().isEmpty) {
        await tester.tap(findTooltip(_en.chatAddAttachment));
        await tester.pumpAndSettle();
      }
      tester
          .widget<ComposerAttachmentPanel>(find.byType(ComposerAttachmentPanel))
          .options
          .singleWhere((o) => o.label == option)
          .onTap();
      await tester.pump();
    }

    List<String> pending(WidgetTester tester) =>
        tester.widget<ChatInputBar>(find.byType(ChatInputBar)).pendingImages;

    /// Real time for the isolates and the attachment store, until [count]
    /// photos are pending or a saved notice says the pick ended.
    Future<void> settle(WidgetTester tester, int count) async {
      for (var i = 0; i < 200; i++) {
        if (pending(tester).length >= count ||
            c.read(notificationServiceProvider).isNotEmpty) {
          break;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.pump();
    }

    Future<List<Uint8List>> saved(WidgetTester tester) async {
      final store = c.read(attachmentStoreProvider);
      final out = <Uint8List>[];
      for (final id in pending(tester)) {
        final bytes = await tester.runAsync<Uint8List?>(
          () => store.bytesOf(id),
        );
        out.add(bytes!);
      }
      return out;
    }

    for (final screen in ['chat', 'workshop']) {
      for (final (name, bytes) in [
        ('scan.png', _damagedPng()),
        ('moving.webp', _cutExifWebP()),
      ]) {
        testWidgets(
          '$screen on a computer: Photo with $name Buddy can\'t decode and a '
          'good JPEG warns of it, saves nothing and adds the JPEG',
          (tester) async {
            await show(tester, screen);
            selector.files = [
              XFile(await file(tester, name, bytes)),
              XFile(await file(tester, 'photo.jpg', _goodJpeg)),
            ];
            await choose(tester, _en.chatAttachPhoto);
            await settle(tester, 1);

            expect(c.read(notificationServiceProvider), isEmpty);
            expect(find.text(_en.chatAttachmentLimit), findsOneWidget);
            expect(find.text(_en.errorGeneral), findsNothing);
            expect(await saved(tester), [_goodJpeg]);
            expect(tester.takeException(), isNull);
          },
          variant: TargetPlatformVariant.only(TargetPlatform.linux),
        );
      }

      testWidgets(
        '$screen on a phone: Photo hands a damaged PNG to the phone\'s '
        'decoder and adds its JPEG with the rest of the pick',
        (tester) async {
          final damaged = await file(tester, 'scan.png', _damagedPng());
          final good = await file(tester, 'photo.jpg', _goodJpeg);
          final previous = ImagePickerPlatform.instance;
          ImagePickerPlatform.instance = _Photos([XFile(damaged), XFile(good)]);
          addTearDown(() => ImagePickerPlatform.instance = previous);
          final asked = _phoneDecoder();
          await show(tester, screen);
          await choose(tester, _en.chatAttachPhoto);
          await settle(tester, 2);

          expect(asked, [damaged]);
          expect(c.read(notificationServiceProvider), isEmpty);
          expect(find.text(_en.chatAttachmentLimit), findsNothing);
          expect(await saved(tester), [_phoneJpeg, _goodJpeg]);
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant.only(TargetPlatform.android),
      );

      testWidgets(
        '$screen on a computer: File\'s HEIC and 12 MB picture get the '
        'attachment warning, nothing saved, and its small JPEG is added',
        (tester) async {
          await show(tester, screen);
          selector.files = [
            XFile(await file(tester, 'IMG_0001.HEIC', heicWithDetails())),
            XFile(
              await file(
                tester,
                'large.jpg',
                _goodJpeg,
                size: chatImageBytesLimit + 2 * 1024 * 1024,
              ),
            ),
            XFile(await file(tester, 'photo.jpg', _goodJpeg)),
          ];
          await choose(tester, _en.chatAttachFile);
          await settle(tester, 1);

          expect(c.read(notificationServiceProvider), isEmpty);
          expect(find.text(_en.chatAttachmentLimit), findsOneWidget);
          expect(find.text(_en.errorGeneral), findsNothing);
          // The JPEG goes as chosen.
          expect(await saved(tester), [_goodJpeg]);
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant({
          TargetPlatform.linux,
          TargetPlatform.windows,
        }),
      );
    }
  });
}
