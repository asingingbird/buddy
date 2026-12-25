import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// [src] as OCR reads it (review 2026-11-23): 8-bit RGB or RGBA, upright,
/// with its transparency laid over a background its own ink stands out on.
///
/// Every reader takes red, green and blue only, and a fully transparent
/// pixel decodes as black, so black text on a transparent PNG (a logo, a
/// sticker, a design export) was black on black: "No text found", while
/// the card showed the text. Its transparent pixels now take white under
/// dark ink and black under light ink, chosen from the mean luma of its
/// opaque pixels. A grey, two-channel, palette or 16-bit picture becomes
/// 8-bit RGB (the image package reads a grey pixel's green and blue as 0,
/// so grey reached the models as red only, and ink colours came out red).
/// An orientation tag left on the picture is cleared: it is already upright
/// as Flutter shows it, and a later resize or crop must not turn it again.
img.Image ocrFlattened(img.Image src) {
  src.exif.imageIfd.orientation = null;
  final data = src.data;
  final plain =
      data is img.ImageDataUint8 &&
      !src.hasPalette &&
      (src.numChannels == 3 || src.numChannels == 4);
  if (!plain) return _flattenSlow(src);
  if (src.numChannels == 3) return src;
  final bytes = data.data;
  // Fast path: no pixel short of opaque.
  var transparent = false;
  for (var i = 3; i < bytes.length; i += 4) {
    if (bytes[i] != 255) {
      transparent = true;
      break;
    }
  }
  if (!transparent) return src;
  final back = _background(bytes);
  for (var i = 0; i + 3 < bytes.length; i += 4) {
    final a = bytes[i + 3];
    if (a == 255) continue;
    final keep = a / 255, under = (255 - a) * back / 255;
    bytes[i] = (bytes[i] * keep + under).round();
    bytes[i + 1] = (bytes[i + 1] * keep + under).round();
    bytes[i + 2] = (bytes[i + 2] * keep + under).round();
    bytes[i + 3] = 255;
  }
  return src;
}

/// White (255) under dark ink, black (0) under light: from the mean luma of
/// the pixels at least half opaque in straight RGBA [bytes].
int _background(Uint8List bytes) {
  var sum = 0.0;
  var count = 0;
  for (var i = 0; i + 3 < bytes.length; i += 4) {
    if (bytes[i + 3] < 128) continue;
    sum += 0.299 * bytes[i] + 0.587 * bytes[i + 1] + 0.114 * bytes[i + 2];
    count++;
  }
  if (count == 0) return 255;
  return sum / count < 128 ? 255 : 0;
}

/// [src] in any other format, copied pixel by pixel into 8-bit RGBA and
/// flattened as above. Rare (grey scans, palette PNGs, 16-bit images), so
/// the slow per-pixel path is fine.
img.Image _flattenSlow(img.Image src) {
  final out = img.Image(width: src.width, height: src.height, numChannels: 4);
  final bytes = (out.data! as img.ImageDataUint8).data;
  final grey = src.numChannels < 3 && !src.hasPalette;
  var i = 0;
  for (final p in src) {
    final r = (p.rNormalized * 255).round().clamp(0, 255);
    final g = grey ? r : (p.gNormalized * 255).round().clamp(0, 255);
    final b = grey ? r : (p.bNormalized * 255).round().clamp(0, 255);
    // Opaque where the format has no alpha; a palette's own alpha counts.
    final a = (p.aNormalized * 255).round().clamp(0, 255);
    bytes[i] = r;
    bytes[i + 1] = g;
    bytes[i + 2] = b;
    bytes[i + 3] = a;
    i += 4;
  }
  return ocrFlattened(out);
}
