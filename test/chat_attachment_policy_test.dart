import 'dart:convert';
import 'dart:typed_data';

import 'package:buddy/features/chat/chat_attachment_policy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;

void main() {
  test(
    'common attachment limits reject oversized inputs and unsupported video',
    () {
      expect(
        chatAttachmentAllowed(
          'image/png',
          chatImageBytesLimit + 1,
          video: true,
        ),
        isFalse,
      );
      expect(
        chatAttachmentAllowed(
          'application/pdf',
          chatDocumentBytesLimit + 1,
          video: true,
        ),
        isFalse,
      );
      expect(chatAttachmentAllowed('video/mp4', 1, video: false), isFalse);
      expect(chatAttachmentAllowed('video/mp4', 1, video: true), isTrue);
      expect(
        chatAttachmentAllowed(
          'text/plain',
          chatDocumentBytesLimit,
          video: false,
        ),
        isTrue,
      );
    },
  );
  // PHOTO-DETAILS-UNREAD B (owner, 2026-11-27, reversing PHOTO-ASIS-SIZE
  // B's 8000 px): a JPEG, PNG or WebP goes as it is only up to 2048 px and
  // 3.75 MB; a larger one is made at most 2048 px.
  test('desktop photo over 2048 px is resized to 2048 while preserving its '
      'aspect ratio', () {
    final original = image.Image(width: 4096, height: 2048);
    final result = normalizeChatImage(
      Uint8List.fromList(image.encodePng(original)),
    );
    final decoded = image.decodeJpg(result)!;
    expect(decoded.width, 2048);
    expect(decoded.height, 1024);
  });

  test('a photo of up to 2048 px and 3.75 MB goes as it is; 2049 px is '
      'made again', () {
    expect(chatImageMaxSide, 2048);
    // OCR's Vision still fits to 8000 px (fitVisionImage).
    expect(visionImageMaxSide, 8000);
    for (final (width, height) in [(2048, 2048), (2048, 8), (8, 2048)]) {
      final png = Uint8List.fromList(
        image.encodePng(image.Image(width: width, height: height)),
      );
      expect(normalizeChatImage(png), same(png), reason: '$width x $height');
    }
    for (final (width, height) in [(2049, 8), (8, 2049), (4000, 3000)]) {
      final png = Uint8List.fromList(
        image.encodePng(image.Image(width: width, height: height)),
      );
      final made = image.decodeJpg(normalizeChatImage(png))!;
      expect(
        [made.width, made.height].reduce((a, b) => a > b ? a : b),
        2048,
        reason: '$width x $height',
      );
    }
  });

  // DESIGN.md: a remade picture has "its transparency laid on white". An
  // animated WebP's canvas carries the file's ANIM background colour, which
  // the JPEG encoder laid transparency on instead (CHAT-57 line 2).
  for (final (name, background) in [
    ('transparent black, Pillow\'s default', [0, 0, 0, 0]),
    ('opaque black', [0, 0, 0, 255]),
    ('opaque red', [255, 0, 0, 255]),
  ]) {
    test('an animated WebP remade is laid on white, not on its background '
        'colour ($name)', () {
      final webp = _animatedWebP(background: background);
      expect(image.decodeImage(webp)!.backgroundColor, isNotNull);
      final made = image.decodeJpg(normalizeChatImage(webp))!;
      expect(made.width, 2048);
      _expectWhite(made.getPixel(100, 50));

      final fitted = image.decodeJpg(
        fitVisionImage(_animatedWebP(background: background, width: 8100)),
      )!;
      expect(fitted.width, 8000);
      _expectWhite(fitted.getPixel(100, 50));
    });
  }

  // The JPEG encoder read a grey pixel's green and blue as 0, so a grey
  // picture Buddy made again came out red, and laid a grey picture's
  // transparency on nothing: it showed the grey hidden under it (CHAT-60).
  group('a grey picture made again stays grey', () {
    for (final (name, format, dark, light) in [
      ('8-bit', image.Format.uint8, 30, 245),
      ('16-bit', image.Format.uint16, 30 * 257, 245 * 257),
      ('1-bit', image.Format.uint1, 0, 1),
    ]) {
      test('a $name grey PNG over 2048 px', () {
        final picture = _greyHalves(
          width: 2100,
          height: 40,
          format: format,
          left: dark,
          right: light,
        );
        final png = Uint8List.fromList(image.encodePng(picture));
        final decoded = image.decodePng(png)!;
        expect((decoded.numChannels, decoded.format), (1, format));

        final made = image.decodeJpg(normalizeChatImage(png))!;
        expect(made.width, 2048);
        _expectGrey(
          made.getPixel(100, 20),
          format == image.Format.uint1 ? 0 : 30,
        );
        _expectGrey(
          made.getPixel(2000, 20),
          format == image.Format.uint1 ? 255 : 245,
        );
      });
    }

    test('a grey PNG with transparency is laid on white', () {
      // Its left half transparent over grey 0, as most encoders write it,
      // its right half grey 128.
      final picture = image.Image(width: 2100, height: 40, numChannels: 2);
      for (final pixel in picture) {
        pixel
          ..r = pixel.x < 1050 ? 0 : 128
          ..a = pixel.x < 1050 ? 0 : 255;
      }
      final png = Uint8List.fromList(image.encodePng(picture));
      expect(image.decodePng(png)!.numChannels, 2);

      final made = image.decodeJpg(normalizeChatImage(png))!;
      _expectWhite(made.getPixel(100, 20));
      _expectGrey(made.getPixel(2000, 20), 128);
    });

    test('OCR\'s Vision fit of a grey PNG over 3.75 MB, with transparency '
        'or without', () {
      for (final channels in [1, 2]) {
        // Noise above, so it doesn't compress under the limit; grey 245
        // below, its left half transparent when it can be.
        final picture = image.Image(
          width: 2000,
          height: 2400,
          numChannels: channels,
        );
        var seed = 1;
        for (final pixel in picture) {
          seed = (seed * 1103515245 + 12345) & 0x7fffffff;
          pixel.r = pixel.y < 2000 ? (seed >> 16) & 0xff : 245;
          if (channels == 2) {
            pixel.a = pixel.y >= 2000 && pixel.x < 1000 ? 0 : 255;
          }
        }
        final png = Uint8List.fromList(image.encodePng(picture));
        expect(png.length, greaterThan(visionImageBytesLimit));

        final fitted = fitVisionImage(png);
        expect(image.findFormatForData(fitted), image.ImageFormat.jpg);
        final made = image.decodeJpg(fitted)!;
        final scale = made.width / 2000;
        final y = (2300 * scale).floor();
        _expectGrey(made.getPixel((1500 * scale).floor(), y), 245);
        if (channels == 2) {
          _expectWhite(made.getPixel((500 * scale).floor(), y));
        }
      }
    });
  });

  // The image package's resize took the nearest pixel unless told
  // otherwise, keeping one column and row of every few and dropping the
  // rest: thin strokes vanished from a picture Buddy shrank and its text
  // came out broken (CHAT-61).
  group('a picture shrunk keeps its thin strokes', () {
    test('a 5K screenshot made 2048 px in Chat', () {
      final made = image.decodeJpg(
        normalizeChatImage(_png(_strokes(width: 5120, height: 40))),
      )!;
      expect(made.width, 2048);
      expect(_strokesLost(made, 5120), isEmpty);
    });

    // The image package always takes a palette's nearest pixel, and a pixel
    // of 1 bit can't hold an average.
    test('a palette PNG and a 1-bit one, dark strokes on white or white '
        'on dark', () {
      for (final (ground, ink) in [(255, 0), (0, 255)]) {
        final palette = image.Image(width: 5120, height: 40, withPalette: true);
        palette.palette!
          ..setRgb(0, ground, ground, ground)
          ..setRgb(1, ink, ink, ink);
        final bits = image.Image(
          width: 5120,
          height: 40,
          numChannels: 1,
          format: image.Format.uint1,
        );
        for (final picture in [palette, bits]) {
          for (final pixel in picture) {
            final stroke = pixel.x % 7 == 0;
            if (picture.hasPalette) {
              pixel.index = stroke ? 1 : 0;
            } else {
              pixel.r = (stroke ? ink : ground) ~/ 255;
            }
          }
          final png = _png(picture);
          final decoded = image.decodePng(png)!;
          expect(decoded.hasPalette, picture.hasPalette);
          expect(decoded.format, picture.format);

          final made = image.decodeJpg(normalizeChatImage(png))!;
          expect(
            _strokesLost(made, 5120, ground: ground),
            isEmpty,
            reason:
                '${picture.hasPalette ? 'palette' : '1-bit'}, ground $ground',
          );
        }
      }
    });

    test('OCR\'s Vision fit of a picture over 8000 px, and of one over '
        '3.75 MB it shrinks until it fits', () {
      final wide = image.decodePng(
        fitVisionImage(_png(_strokes(width: 8100, height: 40))),
      )!;
      expect(wide.width, 8000);
      expect(_strokesLost(wide, 8100), isEmpty);

      // Noise above, so its JPEG stays over the limit until it is shrunk;
      // strokes below.
      final heavy = _strokes(width: 3000, height: 3000);
      var seed = 1;
      for (final pixel in heavy) {
        if (pixel.y >= 2400) continue;
        seed = (seed * 1103515245 + 12345) & 0x7fffffff;
        pixel
          ..r = (seed >> 16) & 0xff
          ..g = (seed >> 8) & 0xff
          ..b = seed & 0xff;
      }
      final jpeg = Uint8List.fromList(image.encodeJpg(heavy, quality: 95));
      final fitted = fitVisionImage(jpeg);
      expect(fitted.length, lessThanOrEqualTo(visionImageBytesLimit));
      final made = image.decodeJpg(fitted)!;
      expect(made.width, lessThan(3000 * 0.8 + 1));
      expect(
        _strokesLost(made, 3000, row: (2700 * made.height / 3000).floor()),
        isEmpty,
      );
    });

    test('transparency is shrunk by the colours it shows: no dark edge '
        'where it meets the colour it hides', () {
      // White columns between columns transparent over black, as most
      // encoders write transparency, so the pixels averaged mix the two.
      image.Image stripes(int width) {
        final picture = image.Image(width: width, height: 10, numChannels: 4);
        for (final pixel in picture) {
          final v = pixel.x.isOdd ? 255 : 0;
          pixel.setRgba(v, v, v, v);
        }
        return picture;
      }

      final made = image.decodeJpg(normalizeChatImage(_png(stripes(4100))))!;
      for (var x = 0; x < made.width; x++) {
        _expectWhite(made.getPixel(x, made.height ~/ 2));
      }
      final fitted = image.decodePng(fitVisionImage(_png(stripes(8200))))!;
      expect(fitted.numChannels, 4);
      for (var x = 0; x < fitted.width; x++) {
        final pixel = fitted.getPixel(x, fitted.height ~/ 2);
        if (pixel.a > 0) _expectWhite(pixel);
      }
    });
  });

  // A JPEG keeps an animation's first frame only, so decoding every frame
  // to make one took a long GIF's every frame in memory (CHAT-57 line 3).
  group('an animation is decoded as far as its first frame', () {
    // With the decoders' pixel budget at twice a canvas, decoding a whole
    // animation of more frames fails: Buddy only gets through by decoding
    // the first frame alone.
    void budgetOfTwoCanvases(int width, int height) {
      final budget = image.Decoder.defaultMaxPixels;
      image.Decoder.defaultMaxPixels = 2 * width * height;
      addTearDown(() => image.Decoder.defaultMaxPixels = budget);
    }

    test('a GIF is made the JPEG its whole decode made', () {
      final gif = _animation(300, 200, image.encodeGif);
      final whole = _remadeFromWholeDecode(gif);
      budgetOfTwoCanvases(300, 200);
      expect(
        () => image.decodeImage(gif),
        throwsA(isA<image.ImageException>()),
      );
      expect(normalizeChatImage(gif), whole);
    });

    test('a GIF whose first frame covers half its canvas is decoded whole, '
        'its first frame laid on the canvas as before', () {
      final gif = _halfFrameGif();
      final made = normalizeChatImage(gif);
      expect(made, _remadeFromWholeDecode(gif));
      expect(image.decodeJpg(made)!.width, 40);
    });

    test('an animated PNG over 2048 px likewise, and one within the limits '
        'goes as it is', () {
      final png = _animation(2100, 20, image.encodePng);
      final whole = _remadeFromWholeDecode(png);
      final small = _animation(300, 200, image.encodePng);
      budgetOfTwoCanvases(2100, 20);
      expect(
        () => image.decodeImage(png),
        throwsA(isA<image.ImageException>()),
      );
      expect(normalizeChatImage(png), whole);
      expect(normalizeChatImage(small), same(small));
    });

    for (final blend in [false, true]) {
      test('an animated WebP whose first frame covers half its canvas '
          '(${blend ? 'blended' : 'not blended'} onto it)', () {
        final webp = _animatedWebP(background: [0, 0, 0, 0], blend: blend);
        final whole = _remadeFromWholeDecode(webp);
        budgetOfTwoCanvases(1200, 200);
        // Two frames of a 2400 x 200 canvas need 960,000 pixels whole.
        expect(
          () => image.decodeImage(webp),
          throwsA(isA<image.ImageException>()),
        );
        expect(normalizeChatImage(webp), whole);
      });
    }

    // A GIF goes to OCR's Vision as a PNG of its first frame (owner,
    // 2026-11-28, TR-49.3 A).
    test('OCR\'s Vision fit of a GIF over 8000 px', () {
      final gif = _animation(8100, 4, image.encodeGif);
      budgetOfTwoCanvases(8100, 4);
      final fitted = image.decodePng(fitVisionImage(gif))!;
      expect(fitted.width, 8000);
      expect(fitted.numFrames, 1);
      // The first frame's colours: red, then blue.
      final red = fitted.getPixel(1000, 1);
      final blue = fitted.getPixel(7000, 1);
      expect(
        [red.r, red.g, red.b],
        [greaterThan(200), lessThan(60), lessThan(60)],
      );
      expect(
        [blue.r, blue.g, blue.b],
        [lessThan(60), lessThan(60), greaterThan(200)],
      );
    });
  });
}

/// What Buddy sent for [bytes] when it decoded every frame of them: the
/// whole decode's first frame, its pixels only, as a JPEG of at most
/// 2048 px, made as Buddy makes one ([annotatedChatImage] remakes the
/// whole decode of what it is given).
Uint8List _remadeFromWholeDecode(Uint8List bytes) => annotatedChatImage(bytes);

/// A 40 x 20 GIF of two frames, each 20 x 20 on the canvas's right half.
Uint8List _halfFrameGif() {
  final frame = image.Image(width: 20, height: 20);
  for (final pixel in frame) {
    pixel
      ..r = 0
      ..g = 0
      ..b = 255;
  }
  // image's encoder writes the screen descriptor, an application
  // extension, then the frame: its graphic control extension and image.
  final one = image.encodeGif(frame);
  final at = [
    for (var i = 13; i < one.length - 1; i++)
      if (one[i] == 0x21 && one[i + 1] == 0xf9) i,
  ].first;
  ByteData.sublistView(one)
    ..setUint16(6, 40, Endian.little)
    ..setUint16(at + 9, 20, Endian.little);
  final block = one.sublist(at, one.length - 1);
  return Uint8List.fromList([
    ...one.sublist(0, one.length - 1),
    ...block,
    0x3b,
  ]);
}

/// An animation of six [width] x [height] frames, each its left half red
/// and its right half a colour of its own, written by [encode].
Uint8List _animation(
  int width,
  int height,
  List<int> Function(image.Image) encode,
) {
  image.Image? animation;
  for (var i = 0; i < 6; i++) {
    final frame = image.Image(width: width, height: height)
      ..frameDuration = 100;
    for (final pixel in frame) {
      if (pixel.x < width ~/ 2) {
        pixel
          ..r = 255
          ..g = 0
          ..b = 0;
      } else {
        pixel
          ..r = 0
          ..g = 40 * i
          ..b = 255 - 40 * i;
      }
    }
    animation == null ? animation = frame : animation.addFrame(frame);
  }
  return Uint8List.fromList(encode(animation!));
}

void _expectWhite(image.Pixel pixel) => expect([
  pixel.r,
  pixel.g,
  pixel.b,
], everyElement(greaterThanOrEqualTo(250)));

/// [pixel] grey: its red, green and blue all within 4 of [value].
void _expectGrey(image.Pixel pixel, int value) =>
    expect([pixel.r, pixel.g, pixel.b], everyElement(closeTo(value, 4)));

Uint8List _png(image.Image picture) =>
    Uint8List.fromList(image.encodePng(picture, level: 1));

/// A [width] x [height] picture of [ground] grey with a stroke of [ink]
/// grey 1 px wide every 7 px, a stand-in for text's thin strokes.
image.Image _strokes({
  required int width,
  required int height,
  int ground = 255,
  int ink = 20,
}) {
  final picture = image.Image(width: width, height: height);
  for (final pixel in picture) {
    final grey = pixel.x % 7 == 0 ? ink : ground;
    pixel
      ..r = grey
      ..g = grey
      ..b = grey;
  }
  return picture;
}

/// The strokes [_strokes] drew on a picture [sourceWidth] px wide that
/// [made], that picture shrunk, lost: those that leave no pixel of [row]
/// (its middle one unless given) at least 55 from [ground].
List<int> _strokesLost(
  image.Image made,
  int sourceWidth, {
  int ground = 255,
  int? row,
}) {
  final scale = made.width / sourceWidth;
  final y = row ?? made.height ~/ 2;
  return [
    for (var x = 0; x + 7 < sourceWidth; x += 7)
      if (![
        for (
          var i = (x * scale).floor();
          i <= ((x + 1) * scale).ceil() && i < made.width;
          i++
        )
          made.getPixel(i, y).r,
      ].any((value) => (value - ground).abs() >= 55))
        x,
  ];
}

/// A one-channel [width] x [height] picture of [format], its left half
/// [left] and its right half [right].
image.Image _greyHalves({
  required int width,
  required int height,
  required image.Format format,
  required int left,
  required int right,
}) {
  final picture = image.Image(
    width: width,
    height: height,
    numChannels: 1,
    format: format,
  );
  for (final pixel in picture) {
    pixel.r = pixel.x < width ~/ 2 ? left : right;
  }
  return picture;
}

/// A 2400 x 200 lossless WebP of two frames, made by Pillow: each a block
/// 1200 x 200 on the canvas's right half, the left half transparent; with
/// the ANIM chunk's [background] colour (red, green, blue, alpha), a
/// canvas [width] px wide, and its first frame drawn over the canvas
/// unblended, or [blend]ed onto it.
Uint8List _animatedWebP({
  required List<int> background,
  int width = 2400,
  bool blend = false,
}) {
  final bytes = base64Decode(
    'UklGRoQAAABXRUJQVlA4WAoAAAACAAAAXwkAxwAAQU5JTQYAAAAAAAAAAABBTk1GKAAAAF'
    'gCAAAAAK8EAMcAAMgAAAJWUDhMDwAAAC+vxDEABxD9j/4HIqL/AQBBTk1GKAAAAFgCAAAA'
    'AK8EAMcAAMgAAABWUDhMDwAAAC+vxDEABxDR//4HIqL/AQA=',
  );
  // VP8X: the canvas width less one, 24 bits.
  ByteData.sublistView(bytes)
    ..setUint16(24, (width - 1) & 0xffff, Endian.little)
    ..setUint8(26, (width - 1) >> 16);
  // ANIM: the background colour as blue, green, red, alpha.
  final [red, green, blue, alpha] = background;
  bytes.setAll(38, [blue, green, red, alpha]);
  // The first ANMF's flags: bit 1 set is "do not blend".
  bytes[67] = blend ? 0 : 2;
  return bytes;
}
