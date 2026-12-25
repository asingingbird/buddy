import 'dart:typed_data';

import '../../core/photo_metadata.dart';

/// The pixel size of an encoded image, read from its HEADER.
class ImageSize {
  const ImageSize(this.width, this.height);
  final int width;
  final int height;

  double get aspect => height == 0 ? 1 : width / height;

  @override
  String toString() => '${width}x$height';
}

/// Reads the pixel dimensions of [bytes] without decoding the image.
///
/// Synchronous and allocation-free: it walks a few header bytes rather than
/// rasterizing, so it is cheap enough to run on every save and safe to call
/// where an async decode would not be.
///
/// This exists so an image's size can be recorded ONCE, at save time, instead of
/// every list re-deriving it by decoding. A UI that knows the size up front can
/// give an image its final box before the pixels load; one that doesn't must
/// guess, then correct — and a correction after layout is a visible jump.
///
/// Returns null for formats not covered here (the caller then falls back to
/// decoding, or to a default), never throws on malformed input.
ImageSize? imageDimensions(Uint8List bytes) {
  try {
    return _png(bytes) ??
        _jpeg(bytes) ??
        _gif(bytes) ??
        _webp(bytes) ??
        _bmp(bytes);
  } catch (_) {
    return null; // truncated or malformed — treat as unknown
  }
}

/// PNG: an 8-byte signature, then an IHDR chunk whose first 8 bytes are the
/// dimensions as big-endian uint32s.
ImageSize? _png(Uint8List b) {
  if (b.length < 24) return null;
  const sig = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  for (var i = 0; i < sig.length; i++) {
    if (b[i] != sig[i]) return null;
  }
  final d = ByteData.sublistView(b);
  return ImageSize(d.getUint32(16), d.getUint32(20));
}

/// JPEG: walk the marker segments to the SOF (start-of-frame) that carries the
/// size. Markers are 0xFF-prefixed; segments are length-prefixed, so the whole
/// image never has to be read. The walk finds markers as libjpeg does
/// (`next_marker`): any run of 0xFF fill bytes before a marker is skipped, and
/// FF00 is data, not a marker, so a fill byte can't make it read the real
/// frame header as a segment length and land on a fake one (REG-260 R6).
ImageSize? _jpeg(Uint8List b) {
  if (b.length < 4 || b[0] != 0xFF || b[1] != 0xD8) return null;
  final d = ByteData.sublistView(b);
  var i = 2;
  while (i + 3 < b.length) {
    if (b[i] != 0xFF) {
      i++; // padding byte between segments
      continue;
    }
    if (b[i + 1] == 0xFF) {
      i++; // fill byte: the marker is after the last 0xFF
      continue;
    }
    final marker = b[i + 1];
    if (marker == 0x00) {
      i += 2; // FF00: stuffed data between segments
      continue;
    }
    // Standalone markers carry no payload.
    if (marker == 0xD8 ||
        marker == 0x01 ||
        (marker >= 0xD0 && marker <= 0xD7)) {
      i += 2;
      continue;
    }
    if (marker == 0xD9 || marker == 0xDA) return null; // EOI / scan data
    if (i + 3 >= b.length) return null;
    final length = d.getUint16(i + 2);
    // SOF0..SOF15, excluding DHT (C4), JPG (C8) and DAC (CC).
    final isSof =
        marker >= 0xC0 &&
        marker <= 0xCF &&
        marker != 0xC4 &&
        marker != 0xC8 &&
        marker != 0xCC;
    if (isSof) {
      if (i + 9 >= b.length) return null;
      // [len:2][precision:1][height:2][width:2]
      final width = d.getUint16(i + 7);
      final height = d.getUint16(i + 5);
      // Turned only as Flutter turns it: by an orientation stored as a
      // SHORT with count 1 (TR-36).
      final orientation = jpegOrientation(b) ?? 1;
      return orientation >= 5 && orientation <= 8
          ? ImageSize(height, width)
          : ImageSize(width, height);
    }
    if (length < 2) return null; // malformed
    i += 2 + length;
  }
  return null;
}

/// GIF: `GIF87a`/`GIF89a`, a logical screen size, then blocks. A frame may be
/// larger than the screen or placed past its edge, and decoders grow the
/// canvas to it, so the size is the largest of the screen and every frame's
/// right and bottom edge (R5). The walk only steps over blocks by their
/// lengths. A file cut short reports what it holds (a decoder sees no more);
/// an unknown block is damage: null.
ImageSize? _gif(Uint8List b) {
  if (b.length < 10) return null;
  if (b[0] != 0x47 || b[1] != 0x49 || b[2] != 0x46) return null;
  int u16(int i) => b[i] | (b[i + 1] << 8);
  var width = u16(6);
  var height = u16(8);
  var i = 13;
  if (b.length < i) return ImageSize(width, height);
  final screen = b[10];
  if (screen & 0x80 != 0) i += 3 << ((screen & 7) + 1); // global colours
  // Data sub-blocks: a length byte, then that many bytes, up to a 0 length.
  int skipSubBlocks(int at) {
    while (at < b.length) {
      final n = b[at];
      at += n + 1;
      if (n == 0) return at;
    }
    return b.length;
  }

  while (i < b.length) {
    switch (b[i]) {
      case 0x2C: // image descriptor: left, top, width, height, flags
        if (i + 10 > b.length) return ImageSize(width, height);
        final right = u16(i + 1) + u16(i + 5);
        final bottom = u16(i + 3) + u16(i + 7);
        if (right > width) width = right;
        if (bottom > height) height = bottom;
        final frame = b[i + 9];
        i += 10;
        if (frame & 0x80 != 0) i += 3 << ((frame & 7) + 1); // local colours
        i = skipSubBlocks(i + 1); // after the LZW minimum code size
      case 0x21: // extension: its label, then sub-blocks
        i = skipSubBlocks(i + 2);
      case 0x3B: // trailer
        return ImageSize(width, height);
      default:
        return null;
    }
  }
  return ImageSize(width, height);
}

/// WebP: a RIFF container whose VP8/VP8L/VP8X chunk holds the size.
ImageSize? _webp(Uint8List b) {
  if (b.length < 30) return null;
  final isRiff = b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46;
  final isWebp = b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50;
  if (!isRiff || !isWebp) return null;
  final d = ByteData.sublistView(b);
  final fourCc = String.fromCharCodes(b.sublist(12, 16));
  switch (fourCc) {
    case 'VP8 ': // lossy: 14-bit dimensions after a 3-byte start code
      return ImageSize(
        d.getUint16(26, Endian.little) & 0x3FFF,
        d.getUint16(28, Endian.little) & 0x3FFF,
      );
    case 'VP8L': // lossless: 14-bit each, packed into 4 bytes
      final bits = d.getUint32(21, Endian.little);
      return ImageSize((bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1);
    case 'VP8X': // extended: 24-bit each, minus one
      final w = b[24] | (b[25] << 8) | (b[26] << 16);
      final h = b[27] | (b[28] << 8) | (b[29] << 16);
      // Shown turned by its EXIF orientation, so its size is too, as a
      // JPEG's is (TR-35 line 1).
      return (webpOrientation(b) ?? 1) >= 5
          ? ImageSize(h + 1, w + 1)
          : ImageSize(w + 1, h + 1);
  }
  return null;
}

/// BMP: `BM`, then signed little-endian int32s (height may be negative for a
/// top-down bitmap).
ImageSize? _bmp(Uint8List b) {
  if (b.length < 26 || b[0] != 0x42 || b[1] != 0x4D) return null;
  final d = ByteData.sublistView(b);
  return ImageSize(
    d.getInt32(18, Endian.little).abs(),
    d.getInt32(22, Endian.little).abs(),
  );
}
