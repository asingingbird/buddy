// Nothing in Buddy calls this file since the owner's answer of 2026-11-27,
// "when a photo Buddy can't read itself and turned into Buddy's own 2048 px
// JPEG by the phone, we should not copy anything to that photo. the rule is
// we should not edit the attachment, just add what's handed to us": a
// picture Buddy makes again carries nothing of its original but its colour
// profile (COLOUR-PROFILE B; chat_attachment_policy.dart, pixelsOnly). It
// and its tests stay for the owner to remove.

import 'dart:convert';
import 'dart:io' show RandomAccessFile, RawZLibFilter;
import 'dart:typed_data';

/// A picture's bytes, read where they are: in memory ([PictureBytes.of]) or
/// from a file a window at a time ([PictureBytes.file]), so a large picture
/// on a phone is walked for its details without being read whole.
abstract class PictureBytes {
  factory PictureBytes.of(Uint8List bytes) = _MemoryBytes;

  /// [file] read a window at a time, synchronously (on an isolate).
  factory PictureBytes.file(RandomAccessFile file) = _FileBytes;

  int get length;

  /// The byte at [at], which is below [length].
  int operator [](int at);

  /// A copy of the bytes from [from] to [to], within [length].
  Uint8List range(int from, int to);
}

class _MemoryBytes implements PictureBytes {
  _MemoryBytes(this._bytes);
  final Uint8List _bytes;

  @override
  int get length => _bytes.length;

  @override
  int operator [](int at) => _bytes[at];

  @override
  Uint8List range(int from, int to) =>
      Uint8List.fromList(Uint8List.sublistView(_bytes, from, to));
}

class _FileBytes implements PictureBytes {
  _FileBytes(this._file) : length = _file.lengthSync();
  final RandomAccessFile _file;

  @override
  final int length;

  static const _window = 64 * 1024;
  var _start = 0;
  var _bytes = Uint8List(0);

  @override
  int operator [](int at) {
    if (at < _start || at >= _start + _bytes.length) {
      _file.setPositionSync(at);
      _start = at;
      _bytes = _file.readSync(_window);
      if (_bytes.isEmpty) throw RangeError.index(at, this);
    }
    return _bytes[at - _start];
  }

  @override
  Uint8List range(int from, int to) {
    _file.setPositionSync(from);
    return _file.readSync(to - from);
  }
}

/// The details a picture carries, as the JPEG segments that hold them, for a
/// JPEG Buddy makes from it when it must be made smaller or converted (owner,
/// 2026-11-27: an attachment goes as the user chose it, nothing removed).
/// That a picture made again keeps every detail of its original was a
/// builder's default, which the owner overruled the same day: it carries
/// nothing copied from the original but its colour profile (the no-copy
/// rule, COLOUR-PROFILE B; the file's head). [width] and [height] are the new
/// picture's, which is turned upright: its EXIF orientation becomes 1, in the
/// EXIF and in the XMP, and its EXIF pixel size the new one.
///
/// - JPEG: every APP1 to APP15 and comment segment, byte for byte (EXIF with
///   GPS and times, XMP, IPTC and Photoshop's, cameras' own), but those about
///   the file's own encoding or the pictures after its end: an ICC profile
///   (the new picture's encoder writes the profile itself), MPF and Adobe's
///   colour transform; and but a C2PA record (content credentials, a JUMBF
///   box in APP11), which is bound to the original's pixels and would say
///   something false of the new ones (owner, 2026-11-27, ORIG-C2PA A); a
///   photo sent as it is keeps its own;
/// - PNG: its EXIF (eXIf), XMP, every other text chunk and its time, the text
///   as comments ("keyword: text");
/// - WebP: its EXIF and XMP;
/// - GIF: its XMP and comments;
/// - HEIF (a HEIC, or an AVIF): its EXIF and XMP items (owner, 2026-11-27,
///   ORIG-PICKER C: a phone's original photo, which the device makes a
///   JPEG).
///
/// A detail too large for a JPEG segment (EXIF or XMP over 64 KB, after a
/// PNG's or WebP's) is left out, as is anything a damaged file holds past
/// where it can be read.
List<Uint8List> pictureDetailSegments(
  PictureBytes original, {
  required int width,
  required int height,
}) {
  bool has(int at, List<int> signature) {
    if (original.length < at + signature.length) return false;
    for (var i = 0; i < signature.length; i++) {
      if (original[at + i] != signature[i]) return false;
    }
    return true;
  }

  final details = _Details(width, height);
  try {
    if (has(0, const [0xFF, 0xD8, 0xFF])) {
      _jpeg(original, details);
    } else if (has(0, const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) {
      _png(original, details);
    } else if (has(0, const [0x52, 0x49, 0x46, 0x46]) &&
        has(8, const [0x57, 0x45, 0x42, 0x50])) {
      _webp(original, details);
    } else if (has(0, const [0x47, 0x49, 0x46, 0x38])) {
      _gif(original, details);
    } else if (_isHeif(original)) {
      _heif(original, details);
    }
  } on RangeError {
    // A file cut short: what was read before the cut stays.
  }
  return details.segments;
}

/// [jpeg], a JPEG Buddy made, with [segments] ([pictureDetailSegments]) in
/// place of its own: they follow its JFIF header, and its own APP1 to APP15
/// and comments go, but for its colour profile and Adobe's transform, which
/// describe its pixels. [jpeg] as it is when [segments] is empty.
Uint8List withPictureDetails(Uint8List jpeg, List<Uint8List> segments) {
  if (segments.isEmpty ||
      jpeg.length < 4 ||
      jpeg[0] != 0xFF ||
      jpeg[1] != 0xD8) {
    return jpeg;
  }
  final out = BytesBuilder(copy: false)..add(Uint8List.sublistView(jpeg, 0, 2));
  var at = 2;
  var placed = false;
  while (at + 4 <= jpeg.length && jpeg[at] == 0xFF) {
    final marker = jpeg[at + 1];
    if (!(marker >= 0xE0 && marker <= 0xEF) && marker != 0xFE) break;
    final end = at + 2 + (jpeg[at + 2] << 8 | jpeg[at + 3]);
    if (end > jpeg.length) break;
    final segment = Uint8List.sublistView(jpeg, at, end);
    if (marker == 0xE0) {
      out.add(segment);
    } else {
      if (!placed) {
        segments.forEach(out.add);
        placed = true;
      }
      if (_isIcc(segment) || (marker == 0xEE && _starts(segment, 'Adobe'))) {
        out.add(segment);
      }
    }
    at = end;
  }
  if (!placed) segments.forEach(out.add);
  out.add(Uint8List.sublistView(jpeg, at));
  return out.takeBytes();
}

const _exifHeader = 'Exif\x00\x00';
const _xmpHeader = 'http://ns.adobe.com/xap/1.0/\x00';

/// The most a JPEG segment holds after its marker and length.
const _segmentRoom = 0xFFFF - 2;

/// The most of one chunk or text read for a detail, so a crafted file can't
/// fill memory: a larger one is left out (a GIF's comment is cut there), and
/// EXIF and XMP never come near it.
const _readLimit = 1024 * 1024;

/// Whether [segment] (marker and length first) holds [signature] first.
bool _starts(Uint8List segment, String signature) {
  if (segment.length < 4 + signature.length) return false;
  for (var i = 0; i < signature.length; i++) {
    if (segment[4 + i] != signature.codeUnitAt(i)) return false;
  }
  return true;
}

bool _isIcc(Uint8List segment) =>
    segment[1] == 0xE2 && _starts(segment, 'ICC_PROFILE\x00');

class _Details {
  _Details(this.width, this.height);
  final int width;
  final int height;
  final segments = <Uint8List>[];

  void segment(int marker, List<int> payload) {
    if (payload.length > _segmentRoom) return;
    segments.add(
      Uint8List.fromList([
        0xFF,
        marker,
        (payload.length + 2) >> 8,
        (payload.length + 2) & 0xFF,
        ...payload,
      ]),
    );
  }

  /// An EXIF segment holding [tiff], made upright and resized.
  void exif(Uint8List tiff) {
    var body = tiff;
    if (body.length >= 6 && latin1.decode(body.sublist(0, 6)) == _exifHeader) {
      body = Uint8List.sublistView(body, 6);
    }
    final copy = Uint8List.fromList(body);
    _uprightExif(copy, width, height);
    segment(0xE1, [..._exifHeader.codeUnits, ...copy]);
  }

  /// An XMP segment holding [packet], its orientation made 1.
  void xmp(Uint8List packet) =>
      segment(0xE1, [..._xmpHeader.codeUnits, ..._uprightXmp(packet)]);

  /// [text] as comment segments, split where one is full.
  void comment(List<int> text) {
    for (var at = 0; at < text.length; at += _segmentRoom) {
      final end = at + _segmentRoom < text.length
          ? at + _segmentRoom
          : text.length;
      segment(0xFE, text.sublist(at, end));
    }
  }
}

void _jpeg(PictureBytes bytes, _Details details) {
  // The APP11 segments that carry a JUMBF box, by where they are among the
  // details and the box they belong to, and the boxes that are a C2PA
  // record, which go (owner, 2026-11-27, ORIG-C2PA A).
  final boxes = <(int, int)>[];
  final credentials = <int>{};
  try {
    var at = 2;
    while (at + 4 <= bytes.length) {
      if (bytes[at] != 0xFF) return;
      final marker = bytes[at + 1];
      if (marker == 0xFF) {
        at++;
        continue;
      }
      if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD8)) {
        at += 2;
        continue;
      }
      // The picture's data starts at its first scan; nothing after it is a
      // detail of this picture.
      if (marker == 0xDA || marker == 0xD9) return;
      final length = bytes[at + 2] << 8 | bytes[at + 3];
      final end = at + 2 + length;
      if (length < 2 || end > bytes.length) return;
      if ((marker >= 0xE1 && marker <= 0xEF) || marker == 0xFE) {
        final segment = bytes.range(at, end);
        if (marker == 0xE1 && _starts(segment, _exifHeader)) {
          details.exif(Uint8List.sublistView(segment, 4));
        } else if (marker == 0xE1 && _starts(segment, _xmpHeader)) {
          details.xmp(Uint8List.sublistView(segment, 4 + _xmpHeader.length));
        } else if (!_isIcc(segment) &&
            !(marker == 0xE2 && _starts(segment, 'MPF\x00')) &&
            !(marker == 0xEE && _starts(segment, 'Adobe'))) {
          final box = marker == 0xEB ? _jumbfBox(segment) : null;
          if (box != null) {
            boxes.add((details.segments.length, box));
            if (_opensC2pa(segment)) credentials.add(box);
          }
          details.segments.add(segment);
        }
      }
      at = end;
    }
  } finally {
    for (final (index, box) in boxes.reversed) {
      if (credentials.contains(box)) details.segments.removeAt(index);
    }
  }
}

/// The box instance number (En) of an APP11 [segment] that carries part of
/// a JUMBF box (ISO 19566-5 in JPEG, as ISO 18477-3 wraps it: "JP", En, the
/// packet's sequence number Z, then the box's LBox and TBox "jumb"), or null.
int? _jumbfBox(Uint8List segment) {
  if (segment.length < 20 ||
      !_starts(segment, 'JP') ||
      latin1.decode(Uint8List.sublistView(segment, 16, 20)) != 'jumb') {
    return null;
  }
  return segment[6] << 8 | segment[7];
}

/// The type a C2PA manifest store's JUMBF description box names: "c2pa",
/// then ISO's suffix (C2PA 2.1, 11.1.4).
const _c2paType = [
  0x63, 0x32, 0x70, 0x61, 0x00, 0x11, 0x00, 0x10, //
  0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71,
];

/// Whether [segment], a packet of a JUMBF box ([_jumbfBox]), is its first
/// (Z is 1) and opens a C2PA manifest store: its description box ("jumd")
/// names the C2PA type or the label "c2pa".
bool _opensC2pa(Uint8List segment) {
  if (segment[8] != 0 ||
      segment[9] != 0 ||
      segment[10] != 0 ||
      segment[11] != 1) {
    return false;
  }
  // After "JP", En and Z: LBox, TBox, and XLBox when LBox is 1.
  final long =
      segment[12] == 0 &&
      segment[13] == 0 &&
      segment[14] == 0 &&
      segment[15] == 1;
  final at = 20 + (long ? 8 : 0);
  if (segment.length < at + 25 ||
      latin1.decode(Uint8List.sublistView(segment, at + 4, at + 8)) != 'jumd') {
    return false;
  }
  var type = true;
  for (var i = 0; i < 16; i++) {
    if (segment[at + 8 + i] != _c2paType[i]) type = false;
  }
  if (type) return true;
  // The label, when its toggle says one follows: UTF-8, ended by a 0.
  if (segment[at + 24] & 0x02 == 0) return false;
  final label = at + 25;
  return segment.length >= label + 5 &&
      latin1.decode(Uint8List.sublistView(segment, label, label + 5)) ==
          'c2pa\x00';
}

void _png(PictureBytes bytes, _Details details) {
  var at = 8;
  while (at + 12 <= bytes.length) {
    final length =
        bytes[at] << 24 |
        bytes[at + 1] << 16 |
        bytes[at + 2] << 8 |
        bytes[at + 3];
    final type = String.fromCharCodes([
      bytes[at + 4],
      bytes[at + 5],
      bytes[at + 6],
      bytes[at + 7],
    ]);
    final from = at + 8;
    final to = from + length;
    if (to + 4 > bytes.length || type == 'IEND') return;
    if (length <= _readLimit) {
      switch (type) {
        case 'eXIf':
          details.exif(bytes.range(from, to));
        case 'tEXt':
          _pngText(bytes.range(from, to), details, compressed: false);
        case 'zTXt':
          _pngText(bytes.range(from, to), details, compressed: true);
        case 'iTXt':
          _pngInternationalText(bytes.range(from, to), details);
        case 'tIME' when length == 7:
          final t = bytes.range(from, to);
          String two(int value) => value.toString().padLeft(2, '0');
          details.comment(
            utf8.encode(
              'Last modified: ${(t[0] << 8 | t[1]).toString().padLeft(4, '0')}'
              '-${two(t[2])}-${two(t[3])} ${two(t[4])}:${two(t[5])}:'
              '${two(t[6])} UTC',
            ),
          );
      }
    }
    at = to + 4;
  }
}

/// A tEXt or zTXt chunk's keyword and text (Latin-1) as a comment.
void _pngText(Uint8List data, _Details details, {required bool compressed}) {
  final nul = data.indexOf(0);
  if (nul < 1) return;
  final keyword = latin1.decode(data.sublist(0, nul));
  final Uint8List? text;
  if (compressed) {
    text = nul + 2 <= data.length && data[nul + 1] == 0
        ? _inflate(Uint8List.sublistView(data, nul + 2))
        : null;
  } else {
    text = Uint8List.sublistView(data, nul + 1);
  }
  if (text == null) return;
  details.comment(utf8.encode('$keyword: ${latin1.decode(text)}'));
}

/// An iTXt chunk: XMP as XMP, any other text (UTF-8) as a comment.
void _pngInternationalText(Uint8List data, _Details details) {
  final nul = data.indexOf(0);
  if (nul < 1 || nul + 3 > data.length) return;
  final keyword = latin1.decode(data.sublist(0, nul));
  final compressed = data[nul + 1] == 1;
  final language = data.indexOf(0, nul + 3);
  if (language < 0) return;
  final translated = data.indexOf(0, language + 1);
  if (translated < 0) return;
  final raw = Uint8List.sublistView(data, translated + 1);
  final text = compressed ? _inflate(raw) : raw;
  if (text == null) return;
  if (keyword == 'XML:com.adobe.xmp') {
    details.xmp(text);
  } else {
    details.comment([...utf8.encode('$keyword: '), ...text]);
  }
}

void _webp(PictureBytes bytes, _Details details) {
  var at = 12;
  while (at + 8 <= bytes.length) {
    final type = String.fromCharCodes([
      bytes[at],
      bytes[at + 1],
      bytes[at + 2],
      bytes[at + 3],
    ]);
    final length =
        bytes[at + 4] |
        bytes[at + 5] << 8 |
        bytes[at + 6] << 16 |
        bytes[at + 7] << 24;
    final from = at + 8;
    final to = from + length;
    if (to > bytes.length) return;
    if (length <= _readLimit) {
      if (type == 'EXIF') details.exif(bytes.range(from, to));
      if (type == 'XMP ') details.xmp(bytes.range(from, to));
    }
    at = to + length % 2;
  }
}

/// The brands of a HEIF file's `ftyp` box: HEIC and HEIF's, and AVIF's,
/// which stores its details the same way.
const _heifBrands = {
  'heic', 'heix', 'heim', 'heis', 'hevc', 'hevx', 'mif1', 'mif2', //
  'msf1', 'avif', 'avis',
};

/// Whether [bytes] open with a `ftyp` box whose major brand, or one of its
/// compatible brands, is a HEIF one ([_heifBrands]).
bool _isHeif(PictureBytes bytes) {
  if (bytes.length < 16 || _boxType(bytes, 0) != 'ftyp') return false;
  final size = _u(bytes, 0, 4);
  final end = size < 16 || size > bytes.length || size > 256 ? 16 : size;
  for (var at = 8; at + 4 <= end; at += 4) {
    // The minor version, after the major brand, is no brand.
    if (at == 12) continue;
    if (_heifBrands.contains(String.fromCharCodes(bytes.range(at, at + 4)))) {
      return true;
    }
  }
  return false;
}

/// A HEIF picture (an iPhone's HEIC, or a HEIC or AVIF on Android, which
/// Buddy's own decoder can't read and the device turns into a JPEG): its
/// EXIF item and its XMP item (`mime`, `application/rdf+xml`), where the
/// `meta` box's `iinf` and `iloc` say they are (ISO/IEC 14496-12 and
/// 23008-12).
void _heif(PictureBytes bytes, _Details details) {
  // The top-level boxes, to the `meta` box.
  var at = 0;
  while (at + 8 <= bytes.length) {
    final (size, header) = _boxSize(bytes, at, bytes.length);
    if (size == null) return;
    if (_boxType(bytes, at) == 'meta') {
      _heifMeta(bytes, at + header + 4, at + size, details);
      return;
    }
    at += size;
  }
}

/// The size of the box at [at], which ends by [end], and the length of its
/// header; a null size when it can't be read.
(int?, int) _boxSize(PictureBytes bytes, int at, int end) {
  if (at + 8 > end) return (null, 8);
  var size = _u(bytes, at, 4);
  var header = 8;
  if (size == 1) {
    if (at + 16 > end) return (null, 16);
    size = _u(bytes, at + 8, 8);
    header = 16;
  } else if (size == 0) {
    size = end - at;
  }
  if (size < header || at + size > end) return (null, header);
  return (size, header);
}

String _boxType(PictureBytes bytes, int at) => String.fromCharCodes([
  bytes[at + 4],
  bytes[at + 5],
  bytes[at + 6],
  bytes[at + 7],
]);

/// The big-endian number of [length] bytes at [at].
int _u(PictureBytes bytes, int at, int length) {
  var value = 0;
  for (var i = 0; i < length; i++) {
    value = value << 8 | bytes[at + i];
  }
  return value;
}

/// The `meta` box's children, from [from] (after its version and flags) to
/// [end]: which items are EXIF and XMP, where their bytes are, and its
/// `idat`, which items may be stored in.
void _heifMeta(PictureBytes bytes, int from, int end, _Details details) {
  final kinds = <int, String>{};
  var extents = <int, List<(int, int, int)>>{};
  int? idat;
  var at = from;
  while (at + 8 <= end) {
    final (size, header) = _boxSize(bytes, at, end);
    if (size == null) break;
    final body = at + header;
    switch (_boxType(bytes, at)) {
      case 'iinf':
        _heifItemInfos(bytes, body, at + size, kinds);
      case 'iloc':
        extents = _heifLocations(bytes, body, at + size);
      case 'idat':
        idat = body;
    }
    at += size;
  }
  for (final MapEntry(key: item, value: kind) in kinds.entries) {
    final parts = extents[item];
    if (parts == null) continue;
    final data = BytesBuilder(copy: false);
    for (final (method, offset, length) in parts) {
      final start = switch (method) {
        0 => offset,
        1 when idat != null => idat + offset,
        _ => null,
      };
      if (start == null ||
          length > _readLimit - data.length ||
          start + length > bytes.length) {
        data.clear();
        break;
      }
      data.add(bytes.range(start, start + length));
    }
    final payload = data.takeBytes();
    if (payload.isEmpty) continue;
    if (kind == 'Exif') {
      // A 4-byte offset to the TIFF header comes first.
      if (payload.length < 4) continue;
      final tiff =
          4 +
          (payload[0] << 24 | payload[1] << 16 | payload[2] << 8 | payload[3]);
      if (tiff < payload.length) {
        details.exif(Uint8List.sublistView(payload, tiff));
      }
    } else {
      details.xmp(payload);
    }
  }
}

/// The `infe` entries of an `iinf` box (from [from], its version first, to
/// [end]) that name an EXIF item or an XMP one, into [kinds] by item.
void _heifItemInfos(
  PictureBytes bytes,
  int from,
  int end,
  Map<int, String> kinds,
) {
  var at = from + 4 + (bytes[from] == 0 ? 2 : 4);
  while (at + 8 <= end) {
    final (size, header) = _boxSize(bytes, at, end);
    if (size == null) return;
    final body = at + header;
    final version = bytes[body];
    // Item infos 2 and 3 name a type; 0 and 1, from before HEIF, don't.
    if (_boxType(bytes, at) == 'infe' && version >= 2) {
      final id = version == 2 ? _u(bytes, body + 4, 2) : _u(bytes, body + 4, 4);
      final type = body + 4 + (version == 2 ? 2 : 4) + 2;
      final name = String.fromCharCodes(bytes.range(type, type + 4));
      if (name == 'Exif') {
        kinds[id] = 'Exif';
      } else if (name == 'mime') {
        // The item's name, then its content type, each ended by a 0.
        var i = type + 4;
        while (i < at + size && bytes[i] != 0) {
          i++;
        }
        final content = i + 1;
        var j = content;
        while (j < at + size && bytes[j] != 0) {
          j++;
        }
        if (String.fromCharCodes(bytes.range(content, j)) ==
            'application/rdf+xml') {
          kinds[id] = 'XMP';
        }
      }
    }
    at += size;
  }
}

/// An `iloc` box's extents (from [from], its version first, to [end]), by
/// item: each its construction method (0 the file, 1 the `idat` box), offset
/// and length.
Map<int, List<(int, int, int)>> _heifLocations(
  PictureBytes bytes,
  int from,
  int end,
) {
  final version = bytes[from];
  final sizes = bytes[from + 4];
  final offsetSize = sizes >> 4;
  final lengthSize = sizes & 0x0F;
  final baseSize = bytes[from + 5] >> 4;
  final indexSize = version == 1 || version == 2 ? bytes[from + 5] & 0x0F : 0;
  var at = from + 6;
  final count = version < 2 ? _u(bytes, at, 2) : _u(bytes, at, 4);
  at += version < 2 ? 2 : 4;
  final items = <int, List<(int, int, int)>>{};
  for (var n = 0; n < count && at < end; n++) {
    final id = version < 2 ? _u(bytes, at, 2) : _u(bytes, at, 4);
    at += version < 2 ? 2 : 4;
    var method = 0;
    if (version == 1 || version == 2) {
      method = _u(bytes, at, 2) & 0x0F;
      at += 2;
    }
    at += 2; // data_reference_index
    final base = _u(bytes, at, baseSize);
    at += baseSize;
    final extents = _u(bytes, at, 2);
    at += 2;
    final parts = <(int, int, int)>[];
    // An extent of no bytes holds nothing; the walk ends at the box's end.
    final each = indexSize + offsetSize + lengthSize;
    for (var e = 0; e < extents && each > 0 && at + each <= end; e++) {
      at += indexSize;
      final offset = _u(bytes, at, offsetSize);
      at += offsetSize;
      final length = _u(bytes, at, lengthSize);
      at += lengthSize;
      parts.add((method, base + offset, length));
    }
    items[id] = parts;
  }
  return items;
}

void _gif(PictureBytes bytes, _Details details) {
  if (bytes.length < 13) return;
  var at = 13;
  if (bytes[10] & 0x80 != 0) at += 3 * (1 << ((bytes[10] & 7) + 1));
  // The sub-blocks from [from]: their data, kept up to [_readLimit] when
  // [keep], and where they end, their terminator included.
  (List<int>, int) subBlocks(int from, {bool keep = false}) {
    final data = <int>[];
    var i = from;
    while (true) {
      final size = bytes[i++];
      if (size == 0) return (data, i);
      if (keep && data.length + size <= _readLimit) {
        data.addAll(bytes.range(i, i + size));
      }
      i += size;
    }
  }

  while (at < bytes.length) {
    final introducer = bytes[at];
    if (introducer == 0x3B) return;
    if (introducer == 0x21) {
      final label = bytes[at + 1];
      if (label == 0xFE) {
        final (text, end) = subBlocks(at + 2, keep: true);
        details.comment(text);
        at = end;
      } else if (label == 0xFF && bytes[at + 2] == 11) {
        final name = String.fromCharCodes(bytes.range(at + 3, at + 14));
        final xmp = name == 'XMP DataXMP';
        final (data, end) = subBlocks(at + 14, keep: xmp);
        if (xmp) {
          // Stored raw, then a 258-byte "magic trailer" (1, then 255 down to
          // 0, then the terminator) that a walk by sub-blocks ends in, at
          // its last byte or, landing on its 0, the one before.
          final trailer = [
            end - 258,
            end - 257,
          ].where((i) => i > at + 14 && bytes[i] == 1 && bytes[i + 1] == 0xFF);
          if (trailer.isNotEmpty && trailer.first - at - 14 <= _readLimit) {
            details.xmp(bytes.range(at + 14, trailer.first));
          } else if (trailer.isEmpty) {
            details.xmp(Uint8List.fromList(data));
          }
        }
        at = end;
      } else {
        at = subBlocks(at + 2).$2;
      }
    } else if (introducer == 0x2C) {
      var i = at + 10;
      if (bytes[at + 9] & 0x80 != 0) i += 3 * (1 << ((bytes[at + 9] & 7) + 1));
      at = subBlocks(i + 1).$2;
    } else {
      return;
    }
  }
}

/// [data] inflated, up to [_readLimit]; null when it holds more or isn't
/// zlib.
Uint8List? _inflate(Uint8List data) {
  try {
    final filter = RawZLibFilter.inflateFilter()..process(data, 0, data.length);
    final out = BytesBuilder(copy: false);
    for (List<int>? chunk; (chunk = filter.processed(end: true)) != null;) {
      out.add(chunk!);
      if (out.length > _readLimit) return null;
    }
    return out.takeBytes();
  } catch (_) {
    return null;
  }
}

/// Sets, in the TIFF structure [tiff] (EXIF without its header), the
/// orientation to 1 and the EXIF pixel size to [width] by [height], where
/// each is one SHORT or LONG. Anything it can't read is left as it is.
void _uprightExif(Uint8List tiff, int width, int height) {
  if (tiff.length < 8) return;
  final Endian endian;
  if (tiff[0] == 0x49 && tiff[1] == 0x49) {
    endian = Endian.little;
  } else if (tiff[0] == 0x4D && tiff[1] == 0x4D) {
    endian = Endian.big;
  } else {
    return;
  }
  final data = ByteData.sublistView(tiff);
  // Sets [values]' tags in the directory at [at]; returns the Exif
  // directory's place when this one points to it.
  int? set(int at, Map<int, int> values) {
    if (at < 8 || at + 2 > tiff.length) return null;
    final count = data.getUint16(at, endian);
    int? exif;
    for (var i = 0; i < count; i++) {
      final entry = at + 2 + 12 * i;
      if (entry + 12 > tiff.length) break;
      final tag = data.getUint16(entry, endian);
      final type = data.getUint16(entry + 2, endian);
      final n = data.getUint32(entry + 4, endian);
      if (tag == 0x8769 && n == 1 && (type == 4 || type == 13)) {
        exif = data.getUint32(entry + 8, endian);
      }
      final value = values[tag];
      if (value == null || n != 1) continue;
      if (type == 3 && value <= 0xFFFF) {
        data.setUint16(entry + 8, value, endian);
      } else if (type == 4) {
        data.setUint32(entry + 8, value, endian);
      }
    }
    return exif;
  }

  final exif = set(data.getUint32(4, endian), {0x0112: 1});
  if (exif != null) set(exif, {0xA002: width, 0xA003: height});
}

/// [packet] with its tiff:Orientation, as an attribute or an element, made
/// 1; every other byte as it was.
Uint8List _uprightXmp(Uint8List packet) {
  final text = latin1.decode(packet);
  final upright = text
      .replaceAllMapped(
        RegExp(r'''(tiff:Orientation\s*=\s*["'])\s*[0-9](\s*["'])'''),
        (m) => '${m[1]}1${m[2]}',
      )
      .replaceAllMapped(
        RegExp(r'(<tiff:Orientation>\s*)[0-9](\s*</tiff:Orientation>)'),
        (m) => '${m[1]}1${m[2]}',
      );
  return upright == text ? packet : latin1.encode(upright);
}
