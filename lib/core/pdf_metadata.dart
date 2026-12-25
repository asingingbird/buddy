// Nothing in Buddy calls this file since the owner's answer of 2026-11-27,
// "let's just send the original attachment, do not remove anything": every
// attachment goes to a model as the user chose it. It and its tests stay
// for the owner to remove.

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart'
    show ArchiveLimitException, ZLibDecoder, ZLibEncoder;

import 'photo_metadata.dart' show blankJpegDetails;

/// [bytes], a PDF going to a model, without its document details: the
/// author, the creating and producing apps, the creation and modification
/// dates (with their UTC offset) and every other entry of its document
/// information dictionary, in every revision the file keeps, and every XMP
/// metadata stream (the document's, a page's, a picture's); and its JPEG
/// pictures lose their EXIF, XMP and comments, as a photo does (owner,
/// 2026-11-26, DATA-59 "PDF details" A).
///
/// Each value is overwritten where it is with a blank of the same length:
/// a string becomes `()` and spaces, an XMP stream an empty packet and
/// spaces, a picture's metadata segment a comment of zeros. Nothing moves,
/// so every offset the file's cross-reference holds stays true, and the
/// pages, their text, fonts and pictures are the same bytes. Where the
/// information dictionary sits in a compressed object stream, that stream is
/// compressed again, holding the same objects with the blanks, into the
/// space it had; the rest of that space becomes blank lines before
/// `endstream`. In an uncompressed one, its values are blanked where they
/// are, as anywhere else.
///
/// Comes back unchanged when it can't be cleaned safely: an encrypted PDF
/// (its strings are ciphertext, and the key would have to be worked out and
/// every value encrypted again), a file whose cross-reference can't be read
/// (readers rebuild one; Buddy doesn't), a file that would cost more to read
/// than its size allows ([_Budget]), or bytes that aren't a PDF. An
/// information dictionary in an object stream compressed other than by
/// Flate alone, or that doesn't fit its space compressed again, keeps its
/// values; the rest is cleaned. [bytes] itself is never changed.
Uint8List withoutPdfDetails(Uint8List bytes) {
  try {
    return _Pdf(bytes).clean() ?? bytes;
  } catch (_) {
    // Anything it can't read through goes out as it is, as an encrypted
    // file does.
    return bytes;
  }
}

/// What reading one PDF may cost before Buddy gives it up as a file it can't
/// read (DATA-60): work, a step for each byte read, searched for `endstream`,
/// inflated, or copied to blank a picture or an XMP stream, up to 16 times
/// the file's size and 16 MiB more; and memory held, each byte inflated and
/// 32 for each cross-reference entry, up to 4 times its size and 16 MiB
/// more. A real file stays far within both, as each of its objects is read
/// once; one made to have the same bytes read again and again, or a stream
/// inflated a thousandfold, stops there rather than run for hours or fill
/// memory, out of reach of Stop on the isolate it runs on.
class _Budget {
  _Budget(int length)
    : _work = 16 * length + (16 << 20),
      _held = 4 * length + (16 << 20);

  int _work;
  int _held;

  /// How many more bytes may be held.
  int get holdable => _held;

  void work(int steps) {
    if ((_work -= steps) < 0) throw const _TooCostly();
  }

  void hold(int bytes) {
    if ((_held -= bytes) < 0) throw const _TooCostly();
  }
}

/// Thrown when a PDF costs more to read than its [_Budget]: not a
/// [FormatException], which the readers of single objects catch, so it ends
/// the whole reading.
class _TooCostly implements Exception {
  const _TooCostly();
}

/// One cross-reference section, a revision of the file: where each
/// uncompressed object it lists is, the object stream each compressed one
/// is in, and its trailer.
class _Section {
  final plain = <int, int>{};
  final packed = <int, int>{};
  _Dict? trailer;
}

/// A PDF being read, with the edits that clean it.
class _Pdf {
  _Pdf(this.bytes) : _budget = _Budget(bytes.length);

  final Uint8List bytes;
  final _Budget _budget;

  /// The copy the edits are made in, once there is one; [bytes] is what is
  /// read.
  Uint8List? _copy;

  /// The sections, newest first.
  final _sections = <_Section>[];

  /// Where each information dictionary is, with the revision it belongs
  /// to: uncompressed ones by offset, compressed ones by their object
  /// stream's offset and their number.
  final _infoAt = <int, int>{};
  final _packedInfo = <(int, int), int>{};

  /// Where each string an information dictionary refers to is, the same
  /// way.
  final _stringAt = <int>{};
  final _packedStrings = <(int, int)>{};

  Uint8List? clean() {
    if (!_startsAsPdf()) return null;
    if (!_readCrossReference()) return null;
    final offsets = {
      for (final section in _sections) ...section.plain.values,
    }.toList()..sort();
    final objectStreams = <int>{};
    for (final offset in offsets) {
      final object = _objectAt(offset);
      if (object == null) continue;
      final value = object.value;
      if (object.stream == null) {
        final revision = _infoAt[offset];
        if (revision != null && value is _Dict) {
          _blankInfo(value, revision, _edit);
        }
        continue;
      }
      final dict = value as _Dict;
      final type = dict.name('Type');
      if (type == 'Metadata' || dict.name('Subtype') == 'XML') {
        _blankXmp(object);
      } else if (type == 'ObjStm') {
        objectStreams.add(offset);
      } else if (dict.name('Subtype') == 'Image' &&
          dict.filters.length == 1 &&
          dict.filters.single == 'DCTDecode') {
        _blankPicture(object);
      }
    }
    // Only the object streams that hold an information dictionary, or a
    // string one refers to, are read, each once.
    final read = <int, _ObjectStream?>{};
    _ObjectStream? objectStream(int offset) => read.putIfAbsent(
      offset,
      () => objectStreams.contains(offset) ? _objectStream(offset) : null,
    );
    // The references of the information dictionaries in object streams,
    // which can point at strings anywhere; what changes in a stream is
    // written when it is compressed again, below.
    for (final MapEntry(key: (stream, number), value: revision)
        in _packedInfo.entries) {
      final members = objectStream(stream);
      final info = members == null ? null : _member(members, number);
      if (info is _Dict) _blankInfo(info, revision, (_, _) {});
    }
    for (final offset in _stringAt) {
      final value = _objectAt(offset)?.value;
      if (value is _String) _blankValue(value, _edit);
    }
    for (final offset in {
      for (final (stream, _) in _packedInfo.keys) stream,
      for (final (stream, _) in _packedStrings) stream,
    }) {
      final members = objectStream(offset);
      if (members != null) _cleanObjectStream(offset, members);
    }
    return _copy ?? bytes;
  }

  /// Writes [replacement] at [at] in the copy, made at the first edit.
  void _edit(int at, Uint8List replacement) =>
      (_copy ??= Uint8List.fromList(bytes)).setAll(at, replacement);

  bool _startsAsPdf() {
    final head = bytes.length < 1024 ? bytes.length : 1024;
    return _indexOf(bytes, '%PDF-', 0, head) >= 0;
  }

  /// Where object [number] is as revision [section] has it: the newest
  /// entry for it from that section back.
  ({int? offset, int? stream})? _where(int section, int number) {
    for (var i = section; i < _sections.length; i++) {
      final plain = _sections[i].plain[number];
      if (plain != null) return (offset: plain, stream: null);
      final packed = _sections[i].packed[number];
      if (packed != null) {
        for (var j = i; j < _sections.length; j++) {
          final stream = _sections[j].plain[packed];
          if (stream != null) return (offset: null, stream: stream);
        }
        return null;
      }
    }
    return null;
  }

  /// Reads every cross-reference section, newest first, following each
  /// trailer's /Prev and a hybrid file's /XRefStm, then finds each
  /// revision's information dictionary. False when there is none to read,
  /// or the file is encrypted.
  bool _readCrossReference() {
    final tail = bytes.length < 2048 ? 0 : bytes.length - 2048;
    final mark = _lastIndexOf(bytes, 'startxref', tail);
    if (mark < 0) return false;
    final lexer = _Lexer(bytes, mark + 9, bytes.length, _budget)..space();
    int? next = int.tryParse(lexer.word());
    final seen = <int>{};
    while (next != null) {
      final offset = next;
      next = null;
      if (offset < 0 || offset >= bytes.length || !seen.add(offset)) break;
      if (seen.length > 256) return false;
      final section = _Section();
      final _Dict trailer;
      final at = _Lexer(bytes, offset, bytes.length, _budget)..space();
      if (at.startsWith('xref')) {
        at.at += 4;
        trailer = _readTable(at, section);
        // A hybrid file's stream adds what its table leaves out.
        if (trailer.entries['XRefStm'] case _Num(:final int value)) {
          final stream = _xrefStream(value);
          if (stream != null) _readStreamEntries(stream, section);
        }
      } else {
        final stream = _xrefStream(offset);
        if (stream == null) return false;
        _readStreamEntries(stream, section);
        trailer = stream.value as _Dict;
      }
      if (trailer.entries.containsKey('Encrypt')) return false;
      section.trailer = trailer;
      _sections.add(section);
      if (trailer.entries['Prev'] case _Num(:final int value)) next = value;
    }
    if (_sections.isEmpty) return false;
    for (var i = 0; i < _sections.length; i++) {
      switch (_sections[i].trailer!.entries['Info']) {
        case _Ref(:final number):
          final where = _where(i, number);
          if (where?.offset case final offset?) _infoAt[offset] = i;
          if (where?.stream case final stream?) {
            _packedInfo[(stream, number)] = i;
          }
        case final _Dict info:
          _blankInfo(info, i, _edit);
        default:
      }
    }
    return true;
  }

  /// The cross-reference stream at [offset], or null when there is none.
  _Object? _xrefStream(int offset) {
    final object = _objectAt(offset);
    final dict = object?.value;
    return object?.stream != null &&
            dict is _Dict &&
            dict.name('Type') == 'XRef'
        ? object
        : null;
  }

  /// A classic cross-reference table's entries, from after `xref`, and the
  /// trailer that follows them.
  _Dict _readTable(_Lexer lexer, _Section section) {
    while (true) {
      lexer.space();
      if (lexer.startsWith('trailer')) {
        lexer.at += 7;
        final trailer = lexer.value();
        if (trailer is! _Dict) lexer.bad();
        return trailer;
      }
      final first = int.tryParse(lexer.word());
      lexer.space();
      final count = int.tryParse(lexer.word());
      if (first == null || count == null) lexer.bad();
      for (var i = 0; i < count; i++) {
        lexer.space();
        final offset = int.tryParse(lexer.word());
        lexer.space();
        lexer.word();
        lexer.space();
        final kind = lexer.word();
        if (offset == null) lexer.bad();
        if (kind == 'n' && offset > 0 && offset < bytes.length) {
          _note(section.plain, first + i, offset);
        }
      }
    }
  }

  /// Notes in [entries] that object [number] is at [value], unless it has
  /// an entry already, holding its cost.
  void _note(Map<int, int> entries, int number, int value) {
    if (entries.containsKey(number)) return;
    _budget.hold(32);
    entries[number] = value;
  }

  /// A cross-reference stream's entries, by /W's widths: a type (1 for an
  /// uncompressed object, 2 for one in an object stream), then its offset or
  /// its object stream's number. Rows of no bytes, which would list any
  /// number of objects from nothing, make it unreadable (DATA-60).
  void _readStreamEntries(_Object object, _Section section) {
    final dict = object.value as _Dict;
    final data = _decoded(object, dict, predictors: true);
    if (data == null) throw const FormatException('Unreadable xref stream');
    final widths = [
      for (final width in (dict.entries['W'] as _Array).items)
        (width as _Num).value as int,
    ];
    if (widths.length != 3 ||
        widths.any((w) => w < 0 || w > 8) ||
        widths[0] + widths[1] + widths[2] == 0) {
      throw const FormatException('Invalid xref widths');
    }
    final size = (dict.entries['Size'] as _Num).value as int;
    final index = switch (dict.entries['Index']) {
      _Array(:final items) => [for (final n in items) (n as _Num).value as int],
      _ => [0, size],
    };
    final row = widths[0] + widths[1] + widths[2];
    // A row read costs a few steps more than its bytes, every time a
    // revision reads the stream.
    _budget.work(8 * (data.length ~/ row));
    var at = 0;
    int field(int width, int fallback) {
      if (width == 0) return fallback;
      var value = 0;
      for (var i = 0; i < width; i++) {
        value = value * 256 + data[at++];
      }
      return value;
    }

    for (var i = 0; i + 1 < index.length; i += 2) {
      for (var n = 0; n < index[i + 1]; n++) {
        if (at + row > data.length) return;
        final type = field(widths[0], 1);
        final second = field(widths[1], 0);
        field(widths[2], 0);
        final number = index[i] + n;
        if (type == 1 && second > 0 && second < bytes.length) {
          _note(section.plain, number, second);
        } else if (type == 2) {
          _note(section.packed, number, second);
        }
      }
    }
  }

  /// The indirect object at [offset], or null when there is none.
  _Object? _objectAt(int offset) {
    try {
      final lexer = _Lexer(bytes, offset, bytes.length, _budget)..space();
      final number = int.tryParse(lexer.word());
      lexer.space();
      final generation = int.tryParse(lexer.word());
      lexer.space();
      if (number == null || generation == null || lexer.word() != 'obj') {
        return null;
      }
      final value = lexer.value();
      lexer.space();
      int? stream;
      if (value is _Dict && lexer.startsWith('stream')) {
        stream = lexer.at + 6;
        if (stream < bytes.length && bytes[stream] == 13) stream++;
        if (stream < bytes.length && bytes[stream] == 10) stream++;
      }
      return _Object(number, value, stream);
    } on FormatException {
      return null;
    }
  }

  /// Where a stream's data ends: after /Length bytes when `endstream`
  /// follows them, else before the first `endstream`.
  int? _streamEnd(_Object object) {
    final start = object.stream!;
    final length = _length(object.value as _Dict)?.$1;
    if (length != null && length >= 0 && start + length <= bytes.length) {
      final after = _Lexer(bytes, start + length, bytes.length, _budget)
        ..space();
      if (after.startsWith('endstream')) return start + length;
    }
    var end = _indexOf(bytes, 'endstream', start, bytes.length);
    _budget.work((end < 0 ? bytes.length : end) - start);
    if (end < 0) return null;
    if (end > start && bytes[end - 1] == 10) end--;
    if (end > start && bytes[end - 1] == 13) end--;
    return end;
  }

  /// A stream's /Length, and where its number is written: in the stream's
  /// dictionary, or in the object it refers to.
  (int, int, int)? _length(_Dict dict) {
    var value = dict.entries['Length'];
    if (value is _Ref) {
      final offset = _sections.isEmpty ? null : _where(0, value.number)?.offset;
      value = offset == null ? null : _objectAt(offset)?.value;
    }
    return value is _Num && value.value is int
        ? (value.value as int, value.start, value.end)
        : null;
  }

  /// A stream's data decoded: as it is, or Flate-decompressed, and with
  /// PNG predictors undone when [predictors]. Null for any other encoding.
  /// What it inflates is held against the [_Budget], and inflating stops
  /// where the budget does.
  Uint8List? _decoded(_Object object, _Dict dict, {bool predictors = false}) {
    final end = _streamEnd(object);
    if (end == null) return null;
    final raw = Uint8List.sublistView(bytes, object.stream!, end);
    final filters = dict.filters;
    if (filters.isEmpty) return raw;
    if (filters.length != 1 || filters.single != 'FlateDecode') return null;
    final Uint8List inflated;
    try {
      inflated = ZLibDecoder().decodeBytes(
        raw,
        maxOutputSize: _budget.holdable,
      );
    } on ArchiveLimitException {
      throw const _TooCostly();
    }
    _budget
      ..hold(inflated.length)
      ..work(inflated.length);
    final parameters = switch (dict.entries['DecodeParms']) {
      final _Dict d => d,
      _Array(items: [final _Dict d]) => d,
      _ => null,
    };
    final predictor = switch (parameters?.entries['Predictor']) {
      _Num(:final int value) => value,
      _ => 1,
    };
    if (predictor == 1) return inflated;
    if (!predictors || predictor < 10) return null;
    int number(String key, int fallback) => switch (parameters!.entries[key]) {
      _Num(:final int value) => value,
      _ => fallback,
    };
    final pixel =
        (number('Colors', 1) * number('BitsPerComponent', 8) + 7) ~/ 8;
    final width =
        (number('Columns', 1) *
                number('Colors', 1) *
                number('BitsPerComponent', 8) +
            7) ~/
        8;
    return _unpredict(inflated, width, pixel);
  }

  /// Blanks an XMP metadata stream: its data becomes an empty packet and
  /// spaces, no longer compressed, so its /Filter goes too.
  void _blankXmp(_Object object) {
    final end = _streamEnd(object);
    if (end == null) return;
    final start = object.stream!;
    _budget.work(end - start);
    final blank = Uint8List(end - start)..fillRange(0, end - start, 0x20);
    final packet = ascii.encode(_emptyXmp);
    if (packet.length <= blank.length) blank.setAll(0, packet);
    _edit(start, blank);
    final dict = object.value as _Dict;
    for (final key in const ['Filter', 'DecodeParms', 'DL']) {
      final value = dict.entries[key];
      final at = dict.keys[key];
      if (value != null && at != null) _edit(at, _spaces(value.end - at));
    }
  }

  /// Blanks a JPEG picture's metadata segments where they are.
  void _blankPicture(_Object object) {
    final end = _streamEnd(object);
    if (end == null) return;
    final start = object.stream!;
    _budget.work(end - start);
    final copy = Uint8List.fromList(Uint8List.sublistView(bytes, start, end));
    blankJpegDetails(copy, 0, copy.length);
    for (var i = 0; i < copy.length; i++) {
      if (copy[i] != bytes[start + i]) {
        _edit(start, copy);
        return;
      }
    }
  }

  /// The object stream at [offset], its data inflated. Null when it can't
  /// be read.
  _ObjectStream? _objectStream(int offset) {
    final stream = _objectAt(offset);
    final dict = stream?.value;
    if (stream?.stream == null || dict is! _Dict) return null;
    try {
      final data = _decoded(stream!, dict);
      if (data == null) return null;
      return _ObjectStream(
        stream,
        data,
        (dict.entries['N'] as _Num).value as int,
        (dict.entries['First'] as _Num).value as int,
      );
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  /// The value of member [number] of an object stream, found in its header
  /// (the last entry for it), or null when it has none, or it can't be
  /// read. Only the members a cleaning needs are read, never all of them.
  _Value? _member(_ObjectStream stream, int number) {
    try {
      final header = _Lexer(stream.data, 0, stream.first, _budget);
      int? start;
      for (var i = 0; i < stream.count; i++) {
        header.space();
        final member = int.parse(header.word());
        header.space();
        final offset = int.parse(header.word());
        if (member == number) start = stream.first + offset;
      }
      if (start == null) return null;
      return _Lexer(stream.data, start, stream.data.length, _budget).value();
    } on FormatException {
      return null;
    }
  }

  /// Blanks the information dictionaries in an object stream, at [offset],
  /// and the strings they refer to there. An uncompressed stream's data,
  /// read as it is, is written back as it is, the same length (DATA-62
  /// line 12). A compressed one's is compressed again into the space it
  /// had, when it fits: the shorter data's /Length is written where the old
  /// one was, and blank lines fill the rest.
  void _cleanObjectStream(int offset, _ObjectStream read) {
    final copy = Uint8List.fromList(read.data);
    var changed = false;
    void edit(int at, Uint8List replacement) {
      copy.setAll(at, replacement);
      changed = true;
    }

    for (final MapEntry(key: (stream, number), value: revision)
        in _packedInfo.entries) {
      if (stream != offset) continue;
      final info = _member(read, number);
      if (info is _Dict) _blankInfo(info, revision, edit);
    }
    for (final (stream, number) in _packedStrings) {
      if (stream != offset) continue;
      final value = _member(read, number);
      if (value is _String) _blankValue(value, edit);
    }
    if (!changed) return;
    final stream = read.object;
    final start = stream.stream!;
    // No /Filter to say the data is compressed: compressing it would leave
    // it unreadable.
    if ((stream.value as _Dict).filters.isEmpty) {
      _edit(start, copy);
      return;
    }
    final end = _streamEnd(stream);
    final length = _length(stream.value as _Dict);
    if (end == null || length == null) return;
    final packed = ZLibEncoder().encodeBytes(copy, level: 9);
    final digits = ascii.encode('${packed.length}');
    if (packed.length > end - start || digits.length > length.$3 - length.$2) {
      return;
    }
    final space = Uint8List(end - start)..fillRange(0, end - start, 0x0a);
    _edit(start, space..setAll(0, packed));
    _edit(length.$2, _spaces(length.$3 - length.$2)..setAll(0, digits));
  }

  /// Blanks each string in an information dictionary of [revision], and
  /// each reference, noting where the string it refers to is so that is
  /// blanked too. Names and numbers (/Trapped) stay.
  void _blankInfo(
    _Value value,
    int revision,
    void Function(int at, Uint8List replacement) edit,
  ) {
    switch (value) {
      case _String():
        _blankValue(value, edit);
      case _Ref(:final number):
        _blankValue(value, edit);
        final where = _where(revision, number);
        if (where?.offset case final offset?) _stringAt.add(offset);
        if (where?.stream case final stream?) {
          _packedStrings.add((stream, number));
        }
      case _Dict(:final entries):
        for (final item in entries.values) {
          _blankInfo(item, revision, edit);
        }
      case _Array(:final items):
        for (final item in items) {
          _blankInfo(item, revision, edit);
        }
      default:
    }
  }

  /// `()` and spaces where [value] was, its length.
  void _blankValue(
    _Value value,
    void Function(int at, Uint8List replacement) edit,
  ) {
    final blank = _spaces(value.end - value.start);
    blank[0] = 0x28;
    blank[1] = 0x29;
    edit(value.start, blank);
  }
}

/// An XMP packet with nothing in it.
const _emptyXmp =
    '<?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>'
    '<x:xmpmeta xmlns:x="adobe:ns:meta/"/>'
    '<?xpacket end="w"?>';

Uint8List _spaces(int length) => Uint8List(length)..fillRange(0, length, 0x20);

/// [data] with PNG predictors undone: rows of [width] bytes, each after the
/// byte that names its filter, with [pixel] bytes to a pixel.
Uint8List _unpredict(Uint8List data, int width, int pixel) {
  final rows = data.length ~/ (width + 1);
  final out = Uint8List(rows * width);
  for (var row = 0; row < rows; row++) {
    final filter = data[row * (width + 1)];
    final from = row * (width + 1) + 1;
    final at = row * width;
    for (var i = 0; i < width; i++) {
      final raw = data[from + i];
      final left = i >= pixel ? out[at + i - pixel] : 0;
      final up = row > 0 ? out[at - width + i] : 0;
      final upLeft = row > 0 && i >= pixel ? out[at - width + i - pixel] : 0;
      out[at + i] = switch (filter) {
        0 => raw,
        1 => raw + left,
        2 => raw + up,
        3 => raw + ((left + up) >> 1),
        4 => raw + _paeth(left, up, upLeft),
        _ => throw const FormatException('Unknown PNG predictor'),
      };
    }
  }
  return out;
}

int _paeth(int a, int b, int c) {
  final p = a + b - c;
  final pa = (p - a).abs();
  final pb = (p - b).abs();
  final pc = (p - c).abs();
  if (pa <= pb && pa <= pc) return a;
  return pb <= pc ? b : c;
}

int _indexOf(Uint8List bytes, String text, int from, int to) {
  final first = text.codeUnitAt(0);
  outer:
  for (var i = from; i + text.length <= to; i++) {
    if (bytes[i] != first) continue;
    for (var j = 1; j < text.length; j++) {
      if (bytes[i + j] != text.codeUnitAt(j)) continue outer;
    }
    return i;
  }
  return -1;
}

int _lastIndexOf(Uint8List bytes, String text, int from) {
  for (var i = bytes.length - text.length; i >= from; i--) {
    if (_indexOf(bytes, text, i, i + text.length) == i) return i;
  }
  return -1;
}

/// An object stream read: the object, its data inflated, how many members
/// its header lists, and where the first member starts.
class _ObjectStream {
  _ObjectStream(this.object, this.data, this.count, this.first);
  final _Object object;
  final Uint8List data;
  final int count;
  final int first;
}

/// One indirect object: its number, its value, and where its stream's data
/// starts, when it has one.
class _Object {
  _Object(this.number, this.value, this.stream);
  final int number;
  final _Value value;
  final int? stream;
}

/// A value read from a PDF, with where it starts and ends.
sealed class _Value {
  const _Value(this.start, this.end);
  final int start;
  final int end;
}

class _String extends _Value {
  const _String(super.start, super.end);
}

class _Name extends _Value {
  const _Name(super.start, super.end, this.name);
  final String name;
}

class _Num extends _Value {
  const _Num(super.start, super.end, this.value);
  final num value;
}

class _Ref extends _Value {
  const _Ref(super.start, super.end, this.number);
  final int number;
}

class _Word extends _Value {
  const _Word(super.start, super.end);
}

class _Array extends _Value {
  const _Array(super.start, super.end, this.items);
  final List<_Value> items;
}

class _Dict extends _Value {
  const _Dict(super.start, super.end, this.entries, this.keys);

  /// Each value by its key, and where each key starts.
  final Map<String, _Value> entries;
  final Map<String, int> keys;

  String? name(String key) => switch (entries[key]) {
    _Name(:final name) => name,
    _ => null,
  };

  /// The stream's filters, in order.
  List<String> get filters => switch (entries['Filter']) {
    _Name(:final name) => [name],
    _Array(:final items) => [
      for (final item in items)
        if (item is _Name) item.name,
    ],
    _ => const [],
  };
}

/// Reads PDF values from [bytes], from [at] up to [end], each byte it reads
/// a step of [budget]'s work and each value it makes 32 more. One value
/// holds at most a million others (DATA-60): a real PDF's largest, a long
/// array, holds far fewer.
class _Lexer {
  _Lexer(this.bytes, this.at, this.end, this.budget);

  final Uint8List bytes;
  int at;
  final int end;
  final _Budget budget;
  var _depth = 0;
  var _values = 0;

  Never bad() => throw const FormatException('Invalid PDF syntax');

  static final _digits = RegExp(r'^\d+$');

  static bool _white(int c) =>
      c == 0 || c == 9 || c == 10 || c == 12 || c == 13 || c == 32;

  static bool _delimiter(int c) =>
      c == 0x28 ||
      c == 0x29 ||
      c == 0x3c ||
      c == 0x3e ||
      c == 0x5b ||
      c == 0x5d ||
      c == 0x7b ||
      c == 0x7d ||
      c == 0x2f ||
      c == 0x25;

  /// Skips white space and comments.
  void space() {
    final from = at;
    while (at < end) {
      final c = bytes[at];
      if (_white(c)) {
        at++;
      } else if (c == 0x25) {
        while (at < end && bytes[at] != 10 && bytes[at] != 13) {
          at++;
        }
      } else {
        break;
      }
    }
    budget.work(at - from);
  }

  bool startsWith(String text) =>
      at + text.length <= end &&
      _indexOf(bytes, text, at, at + text.length) == at;

  /// The run of regular characters at [at].
  String word() {
    final from = at;
    while (at < end && !_white(bytes[at]) && !_delimiter(bytes[at])) {
      at++;
    }
    budget.work(at - from);
    return String.fromCharCodes(bytes, from, at);
  }

  _Value value() {
    space();
    if (at >= end) bad();
    // A value costs more than its bytes to make, about as much as 32.
    budget.work(32);
    if (++_values > 1 << 20) throw const _TooCostly();
    final start = at;
    switch (bytes[at]) {
      case 0x28: // a literal string, its parentheses balanced
        at++;
        var depth = 1;
        while (depth > 0) {
          if (at >= end) {
            budget.work(at - start);
            bad();
          }
          final c = bytes[at++];
          if (c == 0x5c) {
            at++;
          } else if (c == 0x28) {
            depth++;
          } else if (c == 0x29) {
            depth--;
          }
        }
        budget.work(at - start);
        if (at > end) bad();
        return _String(start, at);
      case 0x3c:
        if (at + 1 < end && bytes[at + 1] == 0x3c) return _dict();
        // A hex string.
        while (at < end && bytes[at] != 0x3e) {
          at++;
        }
        budget.work(at - start);
        if (at >= end) bad();
        return _String(start, ++at);
      case 0x5b:
        if (++_depth > 64) bad();
        at++;
        final items = <_Value>[];
        while (true) {
          space();
          if (at >= end) bad();
          if (bytes[at] == 0x5d) break;
          items.add(value());
        }
        _depth--;
        return _Array(start, ++at, items);
      case 0x2f:
        at++;
        // Read first: [at] is the name's end only once [word] has passed it.
        final name = _unescape(word());
        return _Name(start, at, name);
      case final c when _delimiter(c):
        bad();
    }
    final text = word();
    if (text.isEmpty) bad();
    final number = num.tryParse(text);
    if (number == null) return _Word(start, at);
    // A reference: two whole numbers and R.
    if (number is int && _digits.hasMatch(text)) {
      final after = at;
      space();
      final generation = word();
      space();
      if (_digits.hasMatch(generation) &&
          at < end &&
          bytes[at] == 0x52 &&
          (at + 1 >= end ||
              _white(bytes[at + 1]) ||
              _delimiter(bytes[at + 1]))) {
        return _Ref(start, ++at, number);
      }
      at = after;
    }
    return _Num(start, at, number);
  }

  _Dict _dict() {
    final start = at;
    if (++_depth > 64) bad();
    at += 2;
    final entries = <String, _Value>{};
    final keys = <String, int>{};
    while (true) {
      space();
      if (at + 1 < end && bytes[at] == 0x3e && bytes[at + 1] == 0x3e) break;
      if (at >= end || bytes[at] != 0x2f) bad();
      final key = value() as _Name;
      entries[key.name] = value();
      keys[key.name] = key.start;
    }
    _depth--;
    at += 2;
    return _Dict(start, at, entries, keys);
  }

  /// A name with its `#xx` escapes read.
  static String _unescape(String name) => name.contains('#')
      ? name.replaceAllMapped(
          RegExp('#([0-9A-Fa-f]{2})'),
          (m) => String.fromCharCode(int.parse(m[1]!, radix: 16)),
        )
      : name;
}
