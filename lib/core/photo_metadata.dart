import 'dart:convert';
import 'dart:typed_data';

import 'package:image/image.dart' as image;

/// Nothing in Buddy calls this since the owner's answer of 2026-11-27
/// (ORIG-SHARE B: a shared page takes each picture as it is stored); it
/// stays, with its tests, for the owner to remove.
///
/// Drops photo metadata without changing pixels or animation frames, for the
/// pictures in a shared page: they keep only the chunks a picture going to a
/// model keeps ([withoutPictureDetails]): a PNG its critical chunks and the
/// ones that draw it ([_pngDrawn]), up to its IEND; a WebP its image, alpha,
/// animation and colour profile ([_webpDrawn]). EXIF, text and XMP, time,
/// C2PA's and every other chunk go (CHAT-56). A WebP's orientation is not
/// written back, as Share has never kept it.
Uint8List stripImageChunks(Uint8List bytes, {required bool png}) => png
    ? _keptChunks(_pngThroughIend(bytes), png: true, keep: _pngKept)
    : _keptChunks(bytes, png: false, keep: _webpDrawn.contains);

/// Whether a PNG chunk of [type] draws the picture: a critical one (its name
/// starts with a capital letter) or one of [_pngDrawn].
bool _pngKept(String type) =>
    type.codeUnitAt(0) < 0x61 || _pngDrawn.contains(type);

/// [bytes], a PNG or a WebP, with only the chunks [keep] takes, each copied
/// whole: a WebP's extended header stops announcing EXIF and XMP, and its
/// size is set to what is left.
Uint8List _keptChunks(
  Uint8List bytes, {
  required bool png,
  required bool Function(String type) keep,
}) {
  // A file cut inside its header is unreadable like any other cut file
  // (CHAT-54 line 4).
  if (bytes.length < (png ? 8 : 12)) {
    throw const FormatException('Truncated image');
  }
  final input = ByteData.sublistView(bytes);
  final output = BytesBuilder()..add(bytes.sublist(0, png ? 8 : 12));
  final end = png ? bytes.length : input.getUint32(4, Endian.little) + 8;
  if (end > bytes.length) throw const FormatException('Truncated image');
  var at = png ? 8 : 12;
  while (at < end) {
    if (at + (png ? 12 : 8) > end) {
      throw const FormatException('Truncated image chunk');
    }
    final length = input.getUint32(
      at + (png ? 0 : 4),
      png ? Endian.big : Endian.little,
    );
    final next = at + length + (png ? 12 : 8 + length % 2);
    if (next > end) throw const FormatException('Truncated image chunk');
    final typeAt = at + (png ? 4 : 0);
    final type = ascii.decode(bytes.sublist(typeAt, typeAt + 4));
    if (keep(type)) {
      final chunk = Uint8List.fromList(bytes.sublist(at, next));
      // WebP's extended header must stop advertising the removed chunks.
      if (!png && type == 'VP8X') {
        if (length != 10) throw const FormatException('Invalid WebP header');
        chunk[8] &= ~0x0c;
      }
      output.add(chunk);
    }
    at = next;
  }
  final result = output.takeBytes();
  if (!png) {
    ByteData.sublistView(result).setUint32(4, result.length - 8, Endian.little);
  }
  return result;
}

/// Only [withoutPictureDetails], itself no longer called, calls this since
/// the owner's answer of 2026-11-27 (ORIG-SHARE B); it stays, with its
/// tests, for the owner to remove.
///
/// A GIF without its comments and its application extensions, which carry
/// what a photo's metadata does (a comment, XMP): the pictures, their
/// timing and the extensions that play or colour them stay (CHAT-51 line 5).
/// Kept are the loop count (NETSCAPE2.0, ANIMEXTS1.0) and the colour profile
/// (ICCRGBG1012), as a PNG's and a WebP's keep theirs.
Uint8List stripGifExtensions(Uint8List bytes) {
  const keep = {'NETSCAPE2.0', 'ANIMEXTS1.0', 'ICCRGBG1012'};
  Never cut() => throw const FormatException('Truncated GIF');
  if (bytes.length < 13 || String.fromCharCodes(bytes, 0, 3) != 'GIF') {
    throw const FormatException('Not a GIF');
  }
  var at = 13;
  if (bytes[10] & 0x80 != 0) at += 3 * (1 << ((bytes[10] & 7) + 1));
  final output = BytesBuilder()
    ..add(bytes.sublist(0, at <= bytes.length ? at : cut()));
  // The end of the sub-blocks that start at [from], their terminator included.
  int subBlocksEnd(int from) {
    var i = from;
    while (true) {
      if (i >= bytes.length) cut();
      final size = bytes[i++];
      if (size == 0) return i;
      i += size;
    }
  }

  while (true) {
    if (at >= bytes.length) cut();
    final introducer = bytes[at];
    if (introducer == 0x3B) {
      output.addByte(0x3B);
      return output.takeBytes();
    }
    final int next;
    if (introducer == 0x21) {
      if (at + 2 > bytes.length) cut();
      final label = bytes[at + 1];
      if (label == 0xFF) {
        // Application extension: a block of 11 (name and code), then data.
        if (at + 14 > bytes.length || bytes[at + 2] != 11) cut();
        final name = String.fromCharCodes(bytes, at + 3, at + 14);
        next = subBlocksEnd(at + 14);
        if (!keep.contains(name)) {
          at = next;
          continue;
        }
      } else if (label == 0xFE) {
        next = subBlocksEnd(at + 2);
        at = next;
        continue;
      } else {
        next = subBlocksEnd(at + 2);
      }
    } else if (introducer == 0x2C) {
      if (at + 10 > bytes.length) cut();
      var i = at + 10;
      if (bytes[at + 9] & 0x80 != 0) i += 3 * (1 << ((bytes[at + 9] & 7) + 1));
      next = subBlocksEnd(i + 1);
    } else {
      throw const FormatException('Invalid GIF block');
    }
    if (next > bytes.length) cut();
    output.add(bytes.sublist(at, next));
    at = next;
  }
}

/// Nothing in Buddy calls this since the owner's answer of 2026-11-27 (every
/// attachment goes to a model as the user chose it); it stays, with its
/// tests, for the owner to remove.
///
/// [bytes], a picture going to a model, without the details hidden in it,
/// such as where and when it was taken and with which camera: its pixels,
/// frames and colour profile are kept byte for byte, and so is the
/// orientation a JPEG or a WebP is shown with (TR-36), so the model sees the
/// picture the user sees (owner, 2026-11-26, DATA-59 "Photo and video details"
/// A, reversing the 2026-11-19 decision to send a photo with its details).
/// The bytes, not a stored type, choose the walk (REG-300):
/// - JPEG: every APPn and comment segment goes but a JFIF header, an ICC
///   profile and Adobe's colour transform, which decoders read: EXIF and XMP
///   (APP1), IPTC and Photoshop's (APP13), C2PA's (APP11), MPF and every
///   camera's own; so does what follows the picture's end, where phones keep
///   a gain map, a depth map or a motion photo's video;
/// - PNG: the critical chunks and the ancillary ones that draw or animate it
///   stay ([_pngDrawn]); EXIF, text (XMP among it), time, C2PA's and any other
///   go, and so does what follows IEND;
/// - WebP: the image, alpha, animation and colour profile chunks stay; EXIF,
///   XMP and any other go;
/// - GIF: as [stripGifExtensions] made it for Share.
///
/// Throws a [FormatException] for a picture in another format, or one it
/// can't read through, which is then not sent: a model never gets details
/// Buddy could not remove.
Uint8List withoutPictureDetails(Uint8List bytes) => switch (_imageFormat(
  bytes,
)) {
  'image/jpeg' => _jpegWithoutDetails(bytes),
  'image/png' => _keptChunks(_pngThroughIend(bytes), png: true, keep: _pngKept),
  'image/webp' => _withWebpOrientation(
    _keptChunks(bytes, png: false, keep: _webpDrawn.contains),
    webpOrientation(bytes),
  ),
  'image/gif' => stripGifExtensions(bytes),
  _ => throw const FormatException('Unsupported picture format'),
};

/// The ancillary PNG chunks a decoder draws or animates the picture with:
/// transparency, colour, bit depth, background, pixel size, palettes and
/// APNG's frames.
const _pngDrawn = {
  'tRNS',
  'gAMA',
  'cHRM',
  'sRGB',
  'iCCP',
  'cICP',
  'mDCv',
  'cLLi',
  'sBIT',
  'bKGD',
  'hIST',
  'pHYs',
  'sPLT',
  'acTL',
  'fcTL',
  'fdAT',
};

/// The WebP chunks a decoder draws the picture with.
const _webpDrawn = {'VP8 ', 'VP8L', 'VP8X', 'ALPH', 'ANIM', 'ANMF', 'ICCP'};

/// Whether a JPEG segment with [marker], its payload from [from] to [to],
/// stays in a picture going to a model: every one but the APPn and comment
/// segments, and of those a JFIF header, an ICC profile and Adobe's colour
/// transform, which decoders read.
bool _jpegSegmentKept(Uint8List bytes, int marker, int from, int to) {
  bool named(String id) =>
      to - from >= id.length &&
      String.fromCharCodes(bytes, from, from + id.length) == id;
  return switch (marker) {
    0xe0 => named('JFIF\x00') || named('JFXX\x00'),
    0xe2 => named('ICC_PROFILE\x00'),
    0xee => named('Adobe'),
    (>= 0xe1 && <= 0xef) || 0xfe => false,
    _ => true,
  };
}

/// A JPEG without its metadata segments ([_jpegSegmentKept]): its compressed
/// scans are copied verbatim, and only its orientation is written again, as
/// an EXIF segment holding nothing else. A file that ends inside or after a
/// scan is finished there, as decoders finish it, and stray bytes and FF00
/// before a marker are skipped as libjpeg skips them (REG-300).
Uint8List _jpegWithoutDetails(Uint8List bytes) {
  if (bytes.length < 2 || bytes[0] != 0xff || bytes[1] != 0xd8) {
    throw const FormatException('Invalid JPEG');
  }
  final orientation = jpegOrientation(bytes);
  final output = BytesBuilder(copy: false)
    ..add(Uint8List.sublistView(bytes, 0, 2));
  if (orientation != null) {
    final exif = image.ExifData()..imageIfd.orientation = orientation;
    final buffer = image.OutputBuffer();
    exif.write(buffer);
    final payload = buffer.getBytes();
    final length = payload.length + 8;
    output
      ..add([0xff, 0xe1, length >> 8, length & 0xff])
      ..add(ascii.encode('Exif\x00\x00'))
      ..add(payload);
  }
  var at = 2;
  var scanned = false;
  // Whether the last segment walked is one the copy drops.
  var dropped = false;
  // With no scan there is no picture to send.
  Uint8List end() {
    if (!scanned) throw const FormatException('JPEG has no image scan');
    output.add(const [0xff, 0xd9]);
    return output.takeBytes();
  }

  while (at < bytes.length) {
    // A non-zero stray byte right after a dropped segment may be the rest of
    // it, its length cut short, so the file is refused rather than walked
    // past what could be private.
    if (bytes[at] != 0xff) {
      if (dropped && bytes[at] != 0x00) {
        throw const FormatException('Invalid JPEG marker');
      }
      at++;
      continue;
    }
    final start = at++;
    while (at < bytes.length && bytes[at] == 0xff) {
      at++;
    }
    if (at >= bytes.length) return end();
    final marker = bytes[at++];
    if (marker == 0x00) continue;
    // The picture's end: what follows it is no part of it.
    if (marker == 0xd9) {
      if (!scanned) throw const FormatException('JPEG has no image scan');
      output.add(Uint8List.sublistView(bytes, start, at));
      return output.takeBytes();
    }
    if (marker == 0x01 || (marker >= 0xd0 && marker <= 0xd7)) {
      output.add(Uint8List.sublistView(bytes, start, at));
      continue;
    }
    if (at + 2 > bytes.length) return end();
    final length = (bytes[at] << 8) | bytes[at + 1];
    final next = at + length;
    if (length < 2 || next > bytes.length) {
      if (scanned) return end();
      throw const FormatException('Truncated JPEG segment');
    }
    dropped = !_jpegSegmentKept(bytes, marker, at + 2, next);
    if (!dropped) output.add(Uint8List.sublistView(bytes, start, next));
    at = next;
    if (marker == 0xda) {
      scanned = true;
      // Entropy data escapes a literal FF as FF00, and restart markers are
      // part of the scan. Any other marker ends it, so segments between
      // progressive scans and before the end are walked as before.
      final scanStart = at;
      while (at < bytes.length) {
        if (bytes[at] != 0xff) {
          at++;
          continue;
        }
        final markerStart = at++;
        while (at < bytes.length && bytes[at] == 0xff) {
          at++;
        }
        final code = at < bytes.length ? bytes[at] : null;
        if (code == 0 || (code != null && code >= 0xd0 && code <= 0xd7)) {
          at++;
          continue;
        }
        at = markerStart;
        break;
      }
      output.add(Uint8List.sublistView(bytes, scanStart, at));
    }
  }
  return end();
}

/// Blanks, where they are, the metadata segments ([_jpegSegmentKept]) of
/// the JPEG from [from] to [to] up to its first scan: each becomes a comment
/// of its size, zeros within, so nothing after it moves, as a PDF's pictures
/// need. Stops at anything it can't read.
void blankJpegDetails(Uint8List bytes, int from, int to) {
  if (to - from < 4 || bytes[from] != 0xff || bytes[from + 1] != 0xd8) return;
  var at = from + 2;
  while (at < to && bytes[at] == 0xff) {
    var marker = at + 1;
    while (marker < to && bytes[marker] == 0xff) {
      marker++;
    }
    if (marker + 3 > to) return;
    final code = bytes[marker];
    if (code == 0xda || code == 0xd9 || code == 0x00) return;
    if (code == 0x01 || (code >= 0xd0 && code <= 0xd7)) {
      at = marker + 1;
      continue;
    }
    final next = marker + 1 + ((bytes[marker + 1] << 8) | bytes[marker + 2]);
    if (next < marker + 3 || next > to) return;
    if (!_jpegSegmentKept(bytes, code, marker + 3, next)) {
      bytes[marker] = 0xfe;
      bytes.fillRange(marker + 3, next, 0);
    }
    at = next;
  }
}

/// [bytes] up to the end of a PNG's IEND: what follows is no part of the
/// picture, and decoders ignore it. Unchanged when there is no IEND, so a PNG
/// cut short is still refused.
Uint8List _pngThroughIend(Uint8List bytes) {
  if (bytes.length < 8) return bytes;
  final input = ByteData.sublistView(bytes);
  var at = 8;
  while (at + 12 <= bytes.length) {
    final next = at + 12 + input.getUint32(at);
    if (next > bytes.length) break;
    if (String.fromCharCodes(bytes, at + 4, at + 8) == 'IEND') {
      return Uint8List.sublistView(bytes, 0, next);
    }
    at = next;
  }
  return bytes;
}

/// [stripped] with an EXIF chunk holding only [orientation], so a model
/// sees the picture turned as Buddy shows it, as a JPEG keeps its own
/// (REG-303 line 21). [webpOrientation] read it from a VP8X file, and the
/// strip kept that header first.
Uint8List _withWebpOrientation(Uint8List stripped, int? orientation) {
  if (orientation == null || orientation == 1) return stripped;
  final exif = image.ExifData()..imageIfd.orientation = orientation;
  final buffer = image.OutputBuffer();
  exif.write(buffer);
  final payload = buffer.getBytes();
  final length = ByteData(4)..setUint32(0, payload.length, Endian.little);
  final output = BytesBuilder(copy: false)
    ..add(stripped)
    ..add(ascii.encode('EXIF'))
    ..add(length.buffer.asUint8List())
    ..add(payload);
  if (payload.length.isOdd) output.addByte(0);
  final result = output.takeBytes();
  result[20] |= 0x08;
  ByteData.sublistView(result).setUint32(4, result.length - 8, Endian.little);
  return result;
}

/// The type [bytes] go out to a provider as: the format the bytes are
/// in (PNG, JPEG, GIF or WebP), else [stored]. A type stored from a file name
/// can be wrong, and providers refuse a mismatch (REG-300).
String uploadImageMime(Uint8List bytes, String stored) =>
    _imageFormat(bytes) ?? stored;

String? _imageFormat(Uint8List bytes) {
  bool has(int offset, List<int> signature) {
    if (bytes.length < offset + signature.length) return false;
    for (var i = 0; i < signature.length; i++) {
      if (bytes[offset + i] != signature[i]) return false;
    }
    return true;
  }

  if (has(0, const [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])) {
    return 'image/png';
  }
  if (has(0, const [0xff, 0xd8, 0xff])) return 'image/jpeg';
  if (has(0, const [0x47, 0x49, 0x46, 0x38])) return 'image/gif';
  if (has(0, const [0x52, 0x49, 0x46, 0x46]) &&
      has(8, const [0x57, 0x45, 0x42, 0x50])) {
    return 'image/webp';
  }
  return null;
}

/// The EXIF orientation (1-8) of an extended WebP, as Flutter applies it: from
/// an EXIF chunk its VP8X header announces, the only one libwebp hands over,
/// and stored as a SHORT with count 1, as EXIF stores it and the only form
/// Skia's EXIF reader takes, as [jpegOrientation] reads a JPEG's (TR-36).
/// Null for any other file, or when it has none.
int? webpOrientation(Uint8List bytes) {
  if (bytes.length < 30 ||
      String.fromCharCodes(bytes, 0, 4) != 'RIFF' ||
      String.fromCharCodes(bytes, 8, 16) != 'WEBPVP8X' ||
      (bytes[20] & 0x08) == 0) {
    return null;
  }
  final input = ByteData.sublistView(bytes);
  final riffEnd = input.getUint32(4, Endian.little) + 8;
  final end = riffEnd < bytes.length ? riffEnd : bytes.length;
  var at = 12;
  while (at + 8 <= end) {
    final length = input.getUint32(at + 4, Endian.little);
    if (at + 8 + length > end) return null;
    if (String.fromCharCodes(bytes, at, at + 4) == 'EXIF') {
      try {
        final value = image.ExifData.fromInputBuffer(
          image.InputBuffer(
            Uint8List.sublistView(bytes, at + 8, at + 8 + length),
          ),
        ).imageIfd[0x0112];
        // Only one SHORT: Skia's EXIF reader, in Flutter, takes no other
        // type, nor two values (TR-36).
        if (value?.type != image.IfdValueType.short || value!.length != 1) {
          return null;
        }
        final orientation = value.toInt();
        return orientation >= 1 && orientation <= 8 ? orientation : null;
      } catch (_) {
        return null;
      }
    }
    at += 8 + length + length % 2;
  }
  return null;
}

/// The EXIF orientation (1-8) of a JPEG, as Flutter applies it: stored as a
/// SHORT with count 1, as EXIF stores it and the only form Skia's EXIF reader
/// takes (TR-36). Null for any other file, or when it has none.
int? jpegOrientation(Uint8List bytes) {
  final value = image.decodeJpgExif(bytes)?.imageIfd[0x0112];
  if (value?.type != image.IfdValueType.short || value!.length != 1) {
    return null;
  }
  final orientation = value.toInt();
  return orientation >= 1 && orientation <= 8 ? orientation : null;
}
