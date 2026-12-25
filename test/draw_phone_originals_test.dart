import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/features/chat/chat_controller.dart'
    show ChatController, ChatState, chatControllerProvider;
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:material_ui/material_ui.dart';

import 'support/hidden_details_samples.dart';
import 'support/l10n_host.dart';
import 'support/photo_samples.dart';
import 'support/tooltip_finder.dart';

// DRAW-PHONE-ORIG A (owner, 2026-11-27): Draw's Photo and Camera on a phone
// take the photo's own file as Chat does, and send it as chosen within
// Chat's limits (2048 px and 3.75 MB, PHOTO-DETAILS-UNREAD B); a larger one,
// a camera's photo among them, or a HEIC, goes as Buddy's or the phone's
// JPEG of at most 2048 px, with nothing of the original copied into it but
// its colour profile ("we should not copy anything to that photo, we should
// not edit the attachment, just add what's handed to us"). OCR and
// Translate keep the
// picker's copy of at most 4096 px (OCR-VISION-PHONE A): Translate reads its
// pictures on the device; OCR reads them there too, or its Vision sends
// that copy to the vision model.

final _en = lookupAppLocalizations(const Locale('en'));

Uint8List _fixture(String name) =>
    File('test/fixtures/pictures/$name').readAsBytesSync();

class _ReferenceDraw extends DrawController {
  @override
  DrawState build() => const DrawState(
    draft: DrawDraft(modelRef: 'p/m'),
    capabilities: ImageCapabilities(maxReferences: 4, supportsMask: true),
  );
}

class _EmptyChat extends ChatController {
  @override
  ChatState build() => const ChatState();
}

/// A phone's image_picker: hands back [files], and keeps what it was asked.
class _Picker extends ImagePickerPlatform {
  _Picker(this.files);
  final List<XFile> files;

  /// The options of each multi-photo pick.
  final multi = <ImageOptions>[];

  /// The source and options of each single pick (a photo or a shot).
  final single = <(ImageSource, ImagePickerOptions)>[];

  @override
  Future<List<XFile>> getMultiImageWithOptions({
    MultiImagePickerOptions options = const MultiImagePickerOptions(),
  }) async {
    multi.add(options.imageOptions);
    return files;
  }

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    single.add((source, options));
    return files.firstOrNull;
  }
}

/// A JPEG as a phone's decoder makes one of a picture Buddy can't read.
final _phoneJpeg = Uint8List.fromList(
  img.encodeJpg(img.Image(width: 48, height: 64), quality: 90),
);

/// Answers the runner's channels as a phone would: `chat_image_thumbnail`
/// with [_phoneJpeg], and `chat_photo_originals` with [originals] and
/// [notLoaded], the photos it couldn't load. What each was asked.
({List<MethodCall> thumbnails, List<MethodCall> originals}) _runner(
  List<String> originals, {
  int notLoaded = 0,
}) {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const thumbnail = MethodChannel('chat_image_thumbnail');
  const picker = MethodChannel('chat_photo_originals');
  final calls = (thumbnails: <MethodCall>[], originals: <MethodCall>[]);
  messenger
    ..setMockMethodCallHandler(thumbnail, (call) async {
      calls.thumbnails.add(call);
      return _phoneJpeg;
    })
    ..setMockMethodCallHandler(picker, (call) async {
      calls.originals.add(call);
      return {'paths': originals, 'notLoaded': notLoaded};
    });
  addTearDown(() {
    messenger
      ..setMockMethodCallHandler(thumbnail, null)
      ..setMockMethodCallHandler(picker, null);
  });
  return calls;
}

/// [bytes] written to a file named [name] in a folder of its own.
String _file(String name, Uint8List bytes) {
  final directory = Directory.systemTemp.createTempSync('draw-phone-');
  addTearDown(() => directory.deleteSync(recursive: true));
  return (File('${directory.path}/$name')..writeAsBytesSync(bytes)).path;
}

/// Draw with an empty prompt box whose model takes four references.
Future<ProviderContainer> _show(WidgetTester tester) async {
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

/// Opens Add reference, taps [option], and lets the pictures be read and
/// made in their isolates.
Future<void> _add(WidgetTester tester, String option) async {
  await tester.tap(findTooltip(_en.drawAddReference));
  await tester.pumpAndSettle();
  await tester.tap(findTooltip(option));
  for (var i = 0; i < 40; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
}

List<ReferenceImage> _references(ProviderContainer c) =>
    c.read(drawControllerProvider).draft.references;

/// That [jpeg] is a JPEG of its pixels and its original's colour profile
/// only (COLOUR-PROFILE B), [profile] or else the fixture's: no APP1 to
/// APP15 but that profile's APP2 and no comment before its picture, none of
/// the fixtures' details in it.
void _expectPixelsOnly(Uint8List jpeg, [Uint8List? profile]) {
  expect([
    for (final (marker, payload) in jpegParts(jpeg).$1)
      if (((marker >= 0xE1 && marker <= 0xEF) || marker == 0xFE) &&
          !(marker == 0xE2 &&
              String.fromCharCodes(payload.take(11)) == 'ICC_PROFILE'))
        marker,
  ], isEmpty);
  expect(img.decodeJpgExif(jpeg)?.gpsIfd.gpsLatitude, isNull);
  expect(profileOf(jpeg), profile ?? profileOf(_fixture('gps_wide.jpg')));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('on Android', () {
    late _Picker picker;
    late ImagePickerPlatform previous;

    void pick(List<XFile> files) {
      previous = ImagePickerPlatform.instance;
      picker = _Picker(files);
      ImagePickerPlatform.instance = picker;
      addTearDown(() => ImagePickerPlatform.instance = previous);
    }

    testWidgets('Photo asks the picker for the photos\' own files, with no '
        'size or quality, and keeps each byte for byte, its details '
        'in it', (tester) async {
      final jpeg = _fixture('gps_small.jpg');
      final png = pngWithDetails();
      pick([
        XFile.fromData(jpeg, name: 'IMG_1.jpg'),
        XFile.fromData(png, name: 'IMG_2.png'),
      ]);
      final calls = _runner(const []);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        final c = await _show(tester);
        await _add(tester, _en.chatAttachPhoto);

        final asked = picker.multi.single;
        expect(asked.maxWidth, isNull);
        expect(asked.maxHeight, isNull);
        expect(asked.imageQuality, isNull);
        expect(_references(c).map((r) => r.bytes), [jpeg, png]);
        expect(_references(c).map((r) => r.mime), ['image/jpeg', 'image/png']);
        expect(
          img.decodeJpgExif(_references(c).first.bytes)?.gpsIfd.gpsLatitude,
          isNotNull,
        );
        expect(calls.thumbnails, isEmpty);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('a photo over 2048 px becomes Buddy\'s JPEG of at most '
        '2048 px, turned upright, nothing of it copied', (tester) async {
      // 2100 x 300 stored, with orientation 6, GPS, XMP, IPTC and more.
      pick([XFile.fromData(_fixture('gps_wide.jpg'), name: 'IMG_3.jpg')]);
      _runner(const []);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        final c = await _show(tester);
        await _add(tester, _en.chatAttachPhoto);

        final reference = _references(c).single;
        expect(reference.mime, 'image/jpeg');
        final picture = img.decodeJpg(reference.bytes)!;
        expect(picture.height, 2048);
        expect(picture.width, closeTo(293, 1));
        _expectPixelsOnly(reference.bytes);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    // PHOTO-DETAILS-UNREAD B (owner, 2026-11-27, reversing PHOTO-ASIS-SIZE
    // B): as it is only up to 2048 px and 3.75 MB, so a camera's photo is
    // made again at 2048 px, its colour profile kept and its place left out.
    for (final option in ['Photo', 'Camera']) {
      testWidgets('$option: a camera\'s photo of 4000 x 3000 px and 2.5 MB '
          'becomes Buddy\'s JPEG of 2048 px, its colour profile in it and '
          'no place', (tester) async {
        pick([XFile.fromData(cameraPhoto, name: 'PXL_1.jpg')]);
        final calls = _runner(const []);
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        try {
          final c = await _show(tester);
          await _add(
            tester,
            option == 'Photo' ? _en.chatAttachPhoto : _en.chatAttachCamera,
          );
          // Its decode takes a while in the isolate.
          for (var i = 0; i < 400 && _references(c).isEmpty; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 25)),
            );
            await tester.pump(const Duration(milliseconds: 20));
          }

          final reference = _references(c).single;
          expect(reference.mime, 'image/jpeg');
          final picture = img.decodeJpg(reference.bytes)!;
          expect((picture.width, picture.height), (2048, 1536));
          _expectPixelsOnly(reference.bytes, adobeRgbProfile);
          expect(calls.thumbnails, isEmpty);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }

    testWidgets('a HEIC becomes the phone\'s JPEG, as it made it, and is '
        'taken', (tester) async {
      final path = _file('IMG_4.HEIC', heicWithDetails());
      pick([XFile(path)]);
      final calls = _runner(const []);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        final c = await _show(tester);
        await _add(tester, _en.chatAttachPhoto);

        expect(calls.thumbnails.single.arguments, {
          'path': path,
          'maxDimension': 2048,
          'quality': 90,
        });
        final reference = _references(c).single;
        expect(reference.bytes, _phoneJpeg);
        expect(reference.mime, 'image/jpeg');
        expect(find.text(_en.drawUnsupportedFormat), findsNothing);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    // CHAT-57.1 A (owner, 2026-11-28): a picture Buddy's decoder knows but
    // can't decode, here a PNG whose IDAT checksum is wrong, is one Buddy
    // can't read, so the phone makes it a JPEG as it does a HEIC, and no
    // error is saved.
    testWidgets('a picture Buddy\'s decoder can\'t finish becomes the '
        'phone\'s JPEG and is taken, nothing saved', (tester) async {
      final png = Uint8List.fromList(
        img.encodePng(img.Image(width: 64, height: 48)),
      );
      // Its first chunk after IHDR (13 bytes of data at 16) is the IDAT;
      // its checksum follows its data.
      expect(String.fromCharCodes(png, 37, 41), 'IDAT');
      final idat = ByteData.sublistView(png, 33, 37).getUint32(0);
      png[41 + idat] ^= 0xff;
      final path = _file('scan.png', png);
      pick([XFile(path)]);
      final calls = _runner(const []);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        final c = await _show(tester);
        await _add(tester, _en.chatAttachPhoto);

        expect(calls.thumbnails.single.arguments, {
          'path': path,
          'maxDimension': 2048,
          'quality': 90,
        });
        expect(_references(c).single.bytes, _phoneJpeg);
        expect(c.read(notificationServiceProvider), isEmpty);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('Camera asks for the camera\'s own shot, with no size, and '
        'makes a large one Buddy\'s JPEG, nothing of it copied', (
      tester,
    ) async {
      pick([XFile.fromData(_fixture('gps_wide.jpg'), name: 'shot.jpg')]);
      _runner(const []);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        final c = await _show(tester);
        await _add(tester, _en.chatAttachCamera);

        final (source, options) = picker.single.single;
        expect(source, ImageSource.camera);
        expect(options.maxWidth, isNull);
        expect(options.maxHeight, isNull);
        expect(options.imageQuality, isNull);
        final reference = _references(c).single;
        expect(img.decodeJpg(reference.bytes)!.height, 2048);
        _expectPixelsOnly(reference.bytes);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('a HEIC shot becomes the phone\'s JPEG and is taken', (
      tester,
    ) async {
      final path = _file('shot.heic', heicWithDetails());
      pick([XFile(path)]);
      _runner(const []);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        final c = await _show(tester);
        await _add(tester, _en.chatAttachCamera);

        expect(_references(c).single.bytes, _phoneJpeg);
        expect(c.read(notificationServiceProvider), isEmpty);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('a picture neither Buddy nor the phone reads is refused as '
        'a format Draw can\'t use', (tester) async {
      final path = _file('IMG_5.HEIC', heicWithDetails());
      pick([XFile(path)]);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const thumbnail = MethodChannel('chat_image_thumbnail');
      messenger.setMockMethodCallHandler(
        thumbnail,
        (call) async => throw PlatformException(code: 'unsupported_image'),
      );
      addTearDown(() => messenger.setMockMethodCallHandler(thumbnail, null));
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        final c = await _show(tester);
        await _add(tester, _en.chatAttachPhoto);

        expect(_references(c), isEmpty);
        expect(find.text(_en.drawUnsupportedFormat), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });

  testWidgets('on an iPhone, Photo picks the originals through the runner\'s '
      'picker, any number, not image_picker; a HEIC becomes the phone\'s '
      'JPEG', (tester) async {
    final jpeg = _fixture('gps_small.jpg');
    final jpegPath = _file('chat_photo_1.jpg', jpeg);
    final heicPath = _file('chat_photo_2.heic', heicWithDetails());
    final previous = ImagePickerPlatform.instance;
    final picker = _Picker(const []);
    ImagePickerPlatform.instance = picker;
    addTearDown(() => ImagePickerPlatform.instance = previous);
    final calls = _runner([jpegPath, heicPath]);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      final c = await _show(tester);
      await _add(tester, _en.chatAttachPhoto);

      expect(calls.originals.single.method, 'pick');
      expect(calls.originals.single.arguments, isNull);
      expect(picker.multi, isEmpty);
      expect(picker.single, isEmpty);
      expect(_references(c).map((r) => r.bytes), [jpeg, _phoneJpeg]);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  // CHAT-65.6 A (owner, 2026-11-30): a picked photo the runner couldn't load
  // (an iCloud-only photo with no network, a failed copy) was left out
  // without a word; Draw now says how many after adding the others.
  testWidgets('on an iPhone, Photo adds the photos that loaded and says how '
      'many couldn\'t be loaded', (tester) async {
    final previous = ImagePickerPlatform.instance;
    ImagePickerPlatform.instance = _Picker(const []);
    addTearDown(() => ImagePickerPlatform.instance = previous);
    _runner(['test/fixtures/pictures/gps_small.jpg'], notLoaded: 2);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      final c = await _show(tester);
      await _add(tester, _en.chatAttachPhoto);

      expect(_references(c).map((r) => r.bytes), [_fixture('gps_small.jpg')]);
      expect(find.text(_en.chatPhotosNotLoaded(2)), findsOneWidget);
      expect(find.text(_en.drawUnsupportedFormat), findsNothing);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('on an iPhone, Camera takes the shot through image_picker '
      'with no size', (tester) async {
    final previous = ImagePickerPlatform.instance;
    final shot = _fixture('gps_small.jpg');
    final picker = _Picker([XFile.fromData(shot, name: 'shot.jpg')]);
    ImagePickerPlatform.instance = picker;
    addTearDown(() => ImagePickerPlatform.instance = previous);
    _runner(const []);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      final c = await _show(tester);
      await _add(tester, _en.chatAttachCamera);

      final (source, options) = picker.single.single;
      expect(source, ImageSource.camera);
      expect(options.maxWidth, isNull);
      expect(_references(c).single.bytes, shot);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  // The runner's side, which no test here can run: Draw's Add again asks
  // the picker for one photo; Chat's, the Workshop's and Draw's Photo for
  // any number.
  test('the iPhone runner takes the call\'s limit, none by default', () {
    final ios = File('ios/Runner/AppDelegate.swift').readAsStringSync();
    expect(
      ios,
      contains(
        'let limit = (call.arguments as? [String: Any])?["limit"] as? Int '
        '?? 0',
      ),
    );
    expect(ios, contains('self.pick(limit: max(0, limit), result)'));
    expect(ios, contains('configuration.selectionLimit = limit'));
    expect(ios, isNot(contains('configuration.selectionLimit = 0')));
  });
}
