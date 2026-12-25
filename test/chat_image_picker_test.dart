import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/features/chat/chat_attachment_policy.dart';
import 'package:buddy/features/chat/chat_image_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:image_picker/image_picker.dart';

import 'support/hidden_details_samples.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // ORIG-PICKER C (owner, 2026-11-27): Chat's and the Workshop's photos on a
  // phone are the originals, not the picker's copy of at most 2048 px, so
  // their details reach Buddy.
  for (final camera in [false, true]) {
    test('Android asks image_picker for the original '
        '${camera ? 'camera shot' : 'photos'}', () async {
      final picker = _Picker();
      const channel = MethodChannel('plugins.flutter.io/image_picker');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, picker.handle);
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      if (camera) {
        await takeChatPhoto();
      } else {
        await pickChatImages();
      }

      expect(picker.calls, 1);
      expect(picker.arguments['maxWidth'], isNull);
      expect(picker.arguments['maxHeight'], isNull);
      expect(picker.arguments['imageQuality'], isNull);
      if (camera) {
        expect(picker.arguments['source'], ImageSource.camera.index);
      }
    });
  }

  test('an iPhone picks the originals through the runner, not '
      'image_picker', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final picker = _Picker();
    const imagePicker = MethodChannel('plugins.flutter.io/image_picker');
    const originals = MethodChannel('chat_photo_originals');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger
      ..setMockMethodCallHandler(imagePicker, picker.handle)
      ..setMockMethodCallHandler(originals, (call) async {
        calls.add(call);
        return {
          'paths': ['/tmp/chat_photo_1.heic', '/tmp/chat_photo_2.jpg'],
          'notLoaded': 0,
        };
      });
    addTearDown(() {
      messenger
        ..setMockMethodCallHandler(imagePicker, null)
        ..setMockMethodCallHandler(originals, null);
    });

    final picked = await pickChatImages();
    debugDefaultTargetPlatformOverride = null;

    expect(calls.single.method, 'pick');
    expect(picked.files.map((f) => f.path), [
      '/tmp/chat_photo_1.heic',
      '/tmp/chat_photo_2.jpg',
    ]);
    expect(picked.notLoaded, 0);
    expect(picker.calls, 0);
  });

  // The owner, 2026-11-27: "when a photo Buddy can't read itself and turned
  // into Buddy's own 2048 px JPEG by the phone, we should not copy anything
  // to that photo".
  test('a HEIC Buddy can\'t read is made a JPEG on the device, and goes as '
      'the device made it, nothing of the HEIC copied in', () async {
    final directory = await Directory.systemTemp.createTemp('chat-heic-');
    addTearDown(() => directory.delete(recursive: true));
    final heic = heicWithDetails();
    final file = File('${directory.path}/IMG_0001.HEIC')
      ..writeAsBytesSync(heic);
    expect(() => normalizeChatImage(heic), throwsFormatException);
    const channel = MethodChannel('chat_image_thumbnail');
    Map<Object?, Object?>? arguments;
    // The device's JPEG, turned upright and at most 2048 px.
    final made = Uint8List.fromList(
      image.encodeJpg(image.Image(width: 1536, height: 2048)),
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          arguments = call.arguments as Map<Object?, Object?>;
          return made;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final bytes = await readChatImage(XFile(file.path));

    expect(arguments, {'path': file.path, 'maxDimension': 2048, 'quality': 90});
    expect(bytes, made);
    expect(image.decodeJpgExif(bytes)?.imageIfd.make, isNull);
    expect(latin1.decode(bytes), isNot(contains('Harlem HEIC')));
    expect(image.decodeJpg(bytes)!.height, 2048);
  });

  test('a picture no one can read, with no file, is still refused', () async {
    final result = readChatImage(
      XFile.fromData(Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8])),
    );
    await expectLater(result, throwsFormatException);
  });

  test('oversized file is downscaled without reading original bytes', () async {
    final directory = await Directory.systemTemp.createTemp('chat-image-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/large.png');
    await file.writeAsBytes(
      image.encodePng(image.Image(width: 4096, height: 1024)),
    );
    final handle = await file.open(mode: FileMode.append);
    await handle.truncate(chatImageBytesLimit + 1);
    await handle.close();
    const channel = MethodChannel('chat_image_thumbnail');
    Map<Object?, Object?>? arguments;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          arguments = call.arguments as Map<Object?, Object?>;
          return Uint8List.fromList(
            image.encodeJpg(image.Image(width: 2048, height: 512)),
          );
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final bytes = await readChatImage(_UnreadableOriginal(file.path));

    final decoded = image.decodeJpg(bytes)!;
    expect(decoded.width, 2048);
    expect(decoded.height, 512);
    expect(bytes.length, lessThanOrEqualTo(chatImageBytesLimit));
    expect(arguments, {'path': file.path, 'maxDimension': 2048, 'quality': 90});
  });

  // A picture every model takes goes as the user chose it (owner,
  // 2026-11-27).
  test('a small picture is kept as it was picked', () async {
    final picked = Uint8List.fromList(
      image.encodePng(image.Image(width: 16, height: 8)),
    );

    final bytes = await readChatImage(XFile.fromData(picked));

    expect(bytes, picked);
  });

  // PRORAW-DETAILS B: "a RAW photo goes as the phone's JPEG with nothing
  // copied". A DNG, as most RAW files, is built as a TIFF, and the image
  // package's TIFF decoder reads only its first picture, in a DNG its small
  // preview, or the sensor's raw data where there is none (CHAT-57 line 13).
  group('a RAW photo of 10 MB or less is made a JPEG by the device', () {
    // A DNG's first picture: a 256 x 192 preview.
    final preview = Uint8List.fromList(
      image.encodeTiff(image.Image(width: 256, height: 192)),
    );
    final made = Uint8List.fromList(
      image.encodeJpg(image.Image(width: 2048, height: 1536)),
    );

    List<Object?> device(Object? Function() answer) {
      final calls = <Object?>[];
      const channel = MethodChannel('chat_image_thumbnail');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.arguments);
        return answer();
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      return calls;
    }

    test('a TIFF either way round goes to the device, not Buddy\'s '
        'decoder', () async {
      expect(normalizeChatImage(preview), isNotEmpty);
      final bigEndian = Uint8List.fromList([0x4d, 0x4d, 0, 0x2a, 0, 0, 0, 8]);
      final calls = device(() => made);

      for (final raw in [preview, bigEndian]) {
        final bytes = await readChatImage(
          XFile.fromData(raw, path: '/photos/IMG_0001.DNG'),
        );
        expect(bytes, made);
      }
      expect(calls, [
        for (var i = 0; i < 2; i++)
          {'path': '/photos/IMG_0001.DNG', 'maxDimension': 2048, 'quality': 90},
      ]);
    });

    test('one the device can\'t read is made again by Buddy, the device '
        'asked once', () async {
      final calls = device(
        () => throw PlatformException(code: 'unsupported_image'),
      );

      final bytes = await readChatImage(
        XFile.fromData(preview, path: '/photos/scan.tif'),
      );

      expect(calls, hasLength(1));
      final remade = image.decodeJpg(bytes)!;
      expect((remade.width, remade.height), (256, 192));
      await expectLater(
        readChatImage(
          XFile.fromData(
            Uint8List.fromList([0x49, 0x49, 0x2a, 0, 1, 2, 3, 4]),
            path: '/photos/broken.dng',
          ),
        ),
        throwsFormatException,
      );
      expect(calls, hasLength(2));
    });

    test('a picture that is no TIFF is still Buddy\'s to read', () async {
      final calls = device(() => made);
      final png = Uint8List.fromList(
        image.encodePng(image.Image(width: 16, height: 8)),
      );

      expect(await readChatImage(XFile.fromData(png, path: '/p.png')), png);
      expect(calls, isEmpty);
    });
  });

  // CHAT-65.2 A (owner, 2026-11-30): on a phone Buddy decodes at most
  // 108 megapixels itself, 16-bit pictures half that; one that declares more
  // goes to the phone's decoder, which shrinks as it decodes, as a file over
  // 10 MB does. A small file declaring a huge size made Buddy decode all of
  // it, up to 268 megapixels (1 to 2 GB). A computer reads it as before.
  group('a picture declaring more pixels than Buddy decodes on a phone', () {
    final made = Uint8List.fromList(
      image.encodeJpg(image.Image(width: 2048, height: 1536)),
    );

    List<Object?> device() {
      final calls = <Object?>[];
      const channel = MethodChannel('chat_image_thumbnail');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add((call.arguments as Map)['path']);
        return made;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      return calls;
    }

    test('the limit is 108 megapixels, 54 for 16 bits a channel, on a phone '
        'only', () {
      final eight = _blackPng(16, 8, 8);
      final sixteen = _blackPng(16, 8, 16);
      final jpeg = Uint8List.fromList(
        image.encodeJpg(image.Image(width: 16, height: 8)),
      );
      for (final phone in [TargetPlatform.android, TargetPlatform.iOS]) {
        debugDefaultTargetPlatformOverride = phone;
        expect(chatDecodePixelLimit(eight), 108000000);
        expect(chatDecodePixelLimit(jpeg), 108000000);
        expect(chatDecodePixelLimit(sixteen), 54000000);
      }
      for (final computer in [
        TargetPlatform.linux,
        TargetPlatform.macOS,
        TargetPlatform.windows,
      ]) {
        debugDefaultTargetPlatformOverride = computer;
        expect(chatDecodePixelLimit(eight), 0);
        expect(chatDecodePixelLimit(sixteen), 0);
      }
      debugDefaultTargetPlatformOverride = null;
    });

    for (final (what, width, height, depth) in [
      ('over 108 megapixels', 12000, 9001, 1),
      ('of 16 bits over 54 megapixels', 7500, 7500, 16),
    ]) {
      test('one $what goes to the phone\'s decoder', () async {
        final png = _blackPng(width, height, depth);
        expect(png.length, lessThan(chatImageBytesLimit));
        final asked = device();
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        try {
          final bytes = await readChatImage(
            XFile.fromData(png, path: '/photos/huge.png'),
          );
          expect(bytes, made);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
        expect(asked, ['/photos/huge.png']);
      });
    }

    test('one within the limit is still Buddy\'s to make', () async {
      final png = _blackPng(3000, 2000, 16);
      final asked = device();
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final Uint8List bytes;
      try {
        bytes = await readChatImage(XFile.fromData(png, path: '/p/big.png'));
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
      expect(asked, isEmpty);
      final remade = image.decodeJpg(bytes)!;
      expect((remade.width, remade.height), (2048, 1365));
    });
  });

  test('a picture the native path shrinks goes as it made it, nothing of '
      'the original copied in', () async {
    final directory = await Directory.systemTemp.createTemp('chat-image-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/photo.jpg');
    await file.writeAsBytes(
      File('test/fixtures/pictures/gps_wide.jpg').readAsBytesSync(),
    );
    const channel = MethodChannel('chat_image_thumbnail');
    final made = Uint8List.fromList(
      image.encodeJpg(image.Image(width: 293, height: 2048)),
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => made);
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final bytes = await readChatImage(_OversizedFile(file.path));

    expect(bytes, made);
    expect(image.decodeJpgExif(bytes)?.gpsIfd.gpsLatitudeRef, isNull);
    expect(image.decodeJpg(bytes)!.height, 2048);
  });

  test(
    'failed native decode rejects the image without reading original bytes',
    () async {
      const channel = MethodChannel('chat_image_thumbnail');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            throw PlatformException(code: 'unsupported_image');
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      final result = readChatImage(_OversizedFile('/not-read'));

      await expectLater(result, throwsFormatException);
    },
  );

  // A JPEG keeps no alpha: when the Dart path makes one, its encoder blends
  // each channel onto white (UNC-33), and the native paths for a pick still
  // over the limit match it. A PNG every model takes keeps its alpha.
  test('a transparent picture made a JPEG is laid on white', () async {
    // Over 2048 px, so it is made a JPEG (PHOTO-DETAILS-UNREAD B).
    final picture = image.Image(width: 2100, height: 16, numChannels: 4);
    for (final pixel in picture) {
      pixel.setRgba(pixel.x < 1050 ? 0 : 255, 0, 0, pixel.x < 1050 ? 0 : 128);
    }
    final small = image.copyResize(picture, width: 16, height: 16);
    final kept = Uint8List.fromList(image.encodePng(small));
    expect(await readChatImage(XFile.fromData(kept)), kept);
    final bytes = await readChatImage(
      XFile.fromData(Uint8List.fromList(image.encodePng(picture))),
    );

    final decoded = image.decodeJpg(bytes)!;
    expect(decoded.width, 2048);
    final clear = decoded.getPixel(100, 8);
    final soft = decoded.getPixel(1900, 8);
    expect([clear.r, clear.g, clear.b], everyElement(greaterThan(250)));
    expect(soft.r, greaterThan(250));
    expect([soft.g, soft.b], everyElement(inInclusiveRange(122, 132)));
  });

  // The iPhone's side of ORIG-PICKER C, which no test here can run: the
  // runner's picker hands over the library's own file, not image_picker's
  // JPEG, and is registered.
  test(
    'the iPhone runner picks each photo\'s file as the library holds it',
    () {
      final ios = File('ios/Runner/AppDelegate.swift').readAsStringSync();
      expect(ios, contains('ChatPhotoOriginals(registrar: registrar)'));
      expect(
        ios,
        contains('FlutterMethodChannel(name: "chat_photo_originals"'),
      );
      expect(ios, contains('preferredAssetRepresentationMode = .current'));
      // Any number, unless the call names a limit (Draw's Add again).
      expect(ios, contains('configuration.selectionLimit = limit'));
      expect(ios, contains('loadFileRepresentation(forTypeIdentifier: type)'));
      expect(ios, contains('FileManager.default.copyItem(at: url, to: copy)'));
      expect(ios, contains('FileManager.default.temporaryDirectory'));
      expect(ios, isNot(contains('loadDataRepresentation')));
    },
  );

  // CHAT-65.6 A (owner, 2026-11-30): the runner counts the picked photos it
  // couldn't load, which Dart reports; a cancel, or a second tap while the
  // picker is open, answers no photos and no count.
  test('the iPhone runner answers the copies and how many it couldn\'t '
      'load', () {
    final ios = File('ios/Runner/AppDelegate.swift').readAsStringSync();
    expect(ios, contains('["paths": paths, "notLoaded": notLoaded]'));
    expect(
      ios,
      contains(
        'result(Self.picked(loaded, notLoaded: results.count - '
        'loaded.count))',
      ),
    );
    expect(ios, contains('let loaded = paths.compactMap { \$0 }'));
    expect(ios, contains('pending?(Self.picked([], notLoaded: 0))'));
    expect(ios, contains('result(Self.picked([], notLoaded: 0))'));
    expect(ios, isNot(contains('result(paths.compactMap')));
    expect(ios, isNot(contains('[String]()')));
  });

  // CHAT-62 A (owner, 2026-11-30): the runner says how many were picked as
  // its sheet closes, before it copies them, so the message box shows them
  // coming and Send waits.
  test('the iPhone runner says how many were picked before it copies '
      'them', () {
    final ios = File('ios/Runner/AppDelegate.swift').readAsStringSync();
    final said = ios.indexOf(
      'channel.invokeMethod("picked", arguments: results.count)',
    );
    expect(said, isNonNegative);
    expect(
      ios.indexOf('loadFileRepresentation(forTypeIdentifier: type)'),
      greaterThan(said),
    );
    expect(ios, contains('channel = FlutterMethodChannel(name: '));
  });

  test('both native paths lay a transparent picture on white first', () {
    final android = File(
      'android/app/src/main/kotlin/io/github/asingingbird/buddy/ChatImageThumbnail.kt',
    ).readAsStringSync();
    final laid = android.indexOf('val opaque = laidOnWhite(resized)');
    expect(laid, isNonNegative);
    expect(
      android.indexOf('opaque.compress(Bitmap.CompressFormat.JPEG'),
      greaterThan(laid),
    );
    expect(android, isNot(contains('resized.compress(')));
    // The blend itself runs in the JVM test ChatImageThumbnailTest
    // (android/app/src/test/kotlin/io/github/asingingbird/buddy).
    expect(
      File(
        'android/app/src/test/kotlin/io/github/asingingbird/buddy/ChatImageThumbnailTest.kt',
      ).existsSync(),
      isTrue,
    );

    final ios = File('ios/Runner/AppDelegate.swift').readAsStringSync();
    final opaque = ios.indexOf('let opaque = laidOnWhite(thumbnail)');
    expect(opaque, isNonNegative);
    expect(
      ios.indexOf('UIImage(cgImage: opaque).jpegData('),
      greaterThan(opaque),
    );
    expect(ios, isNot(contains('UIImage(cgImage: thumbnail).jpegData(')));
    final white = ios.indexOf('components: [1, 1, 1, 1]');
    final fill = ios.indexOf('context.fill(rect)');
    final draw = ios.indexOf('context.draw(image, in: rect)');
    expect(white, isNonNegative);
    expect(fill, greaterThan(white));
    expect(draw, greaterThan(fill));
    expect(ios, contains('CGImageAlphaInfo.noneSkipLast.rawValue'));
  });
}

/// A PNG of [width] x [height] black grey pixels of [depth] bits, a valid
/// file Buddy's decoder reads whole, made a row at a time so the test never
/// holds the picture itself: its rows of zeros pack small.
Uint8List _blackPng(int width, int height, int depth) {
  final packed = BytesBuilder(copy: false);
  final deflate = ZLibEncoder().startChunkedConversion(
    ByteConversionSink.withCallback(packed.add),
  );
  // A filter byte, then the row's pixels.
  final row = Uint8List(1 + (width * depth + 7) ~/ 8);
  for (var y = 0; y < height; y++) {
    deflate.add(row);
  }
  deflate.close();
  Uint8List chunk(String type, List<int> data) {
    final body = [...ascii.encode(type), ...data];
    return Uint8List.fromList([
      ..._uint32(data.length),
      ...body,
      ..._uint32(_crc32(body)),
    ]);
  }

  return Uint8List.fromList([
    0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, //
    ...chunk('IHDR', [
      ..._uint32(width),
      ..._uint32(height),
      depth,
      0, // greyscale
      0,
      0,
      0,
    ]),
    ...chunk('IDAT', packed.takeBytes()),
    ...chunk('IEND', const []),
  ]);
}

List<int> _uint32(int value) => [
  value >> 24 & 0xff,
  value >> 16 & 0xff,
  value >> 8 & 0xff,
  value & 0xff,
];

int _crc32(List<int> bytes) {
  var crc = 0xffffffff;
  for (final byte in bytes) {
    crc ^= byte;
    for (var k = 0; k < 8; k++) {
      crc = crc & 1 != 0 ? 0xedb88320 ^ (crc >> 1) : crc >> 1;
    }
  }
  return crc ^ 0xffffffff;
}

class _UnreadableOriginal extends XFile {
  _UnreadableOriginal(super.path);

  @override
  Future<Uint8List> readAsBytes() =>
      throw StateError('Oversized originals must not be read into Dart memory');
}

class _OversizedFile extends _UnreadableOriginal {
  _OversizedFile(super.path);

  @override
  Future<int> length() async => chatImageBytesLimit + 1;
}

class _Picker {
  Map<Object?, Object?> arguments = {};
  var calls = 0;

  Future<Object?> handle(MethodCall call) async {
    calls++;
    arguments = call.arguments as Map<Object?, Object?>;
    return call.method == 'pickMultiImage' ? <String>[] : null;
  }
}
