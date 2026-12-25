import 'dart:convert';
import 'dart:typed_data';

import 'package:charset/charset.dart';

/// The WHATWG Encoding Standard's labels
/// (https://encoding.spec.whatwg.org/#names-and-labels), grouped by encoding
/// under the name of the shipped decoder that reads it. A page's label means
/// what the standard says, even where the charset package's own aliases differ
/// (`iso-8859-9` is windows-1254, `utf-16` little-endian).
const _whatwgLabels = <String, List<String>>{
  'utf-8': [
    'unicode-1-1-utf-8',
    'unicode11utf8',
    'unicode20utf8',
    'utf-8',
    'utf8',
    'x-unicode20utf8',
  ],
  'ibm866': ['866', 'cp866', 'csibm866', 'ibm866'],
  'iso-8859-2': [
    'csisolatin2',
    'iso-8859-2',
    'iso-ir-101',
    'iso8859-2',
    'iso88592',
    'iso_8859-2',
    'iso_8859-2:1987',
    'l2',
    'latin2',
  ],
  'iso-8859-3': [
    'csisolatin3',
    'iso-8859-3',
    'iso-ir-109',
    'iso8859-3',
    'iso88593',
    'iso_8859-3',
    'iso_8859-3:1988',
    'l3',
    'latin3',
  ],
  'iso-8859-4': [
    'csisolatin4',
    'iso-8859-4',
    'iso-ir-110',
    'iso8859-4',
    'iso88594',
    'iso_8859-4',
    'iso_8859-4:1988',
    'l4',
    'latin4',
  ],
  'iso-8859-5': [
    'csisolatincyrillic',
    'cyrillic',
    'iso-8859-5',
    'iso-ir-144',
    'iso8859-5',
    'iso88595',
    'iso_8859-5',
    'iso_8859-5:1988',
  ],
  'iso-8859-6': [
    'arabic',
    'asmo-708',
    'csiso88596e',
    'csiso88596i',
    'csisolatinarabic',
    'ecma-114',
    'iso-8859-6',
    'iso-8859-6-e',
    'iso-8859-6-i',
    'iso-ir-127',
    'iso8859-6',
    'iso88596',
    'iso_8859-6',
    'iso_8859-6:1987',
  ],
  'iso-8859-7': [
    'csisolatingreek',
    'ecma-118',
    'elot_928',
    'greek',
    'greek8',
    'iso-8859-7',
    'iso-ir-126',
    'iso8859-7',
    'iso88597',
    'iso_8859-7',
    'iso_8859-7:1987',
    'sun_eu_greek',
  ],
  // ISO-8859-8-I (logical order) shares ISO-8859-8's bytes.
  'iso-8859-8': [
    'csiso88598e',
    'csisolatinhebrew',
    'hebrew',
    'iso-8859-8',
    'iso-8859-8-e',
    'iso-ir-138',
    'iso8859-8',
    'iso88598',
    'iso_8859-8',
    'iso_8859-8:1988',
    'visual',
    'csiso88598i',
    'iso-8859-8-i',
    'logical',
  ],
  'iso-8859-10': [
    'csisolatin6',
    'iso-8859-10',
    'iso-ir-157',
    'iso8859-10',
    'iso885910',
    'l6',
    'latin6',
  ],
  'iso-8859-13': ['iso-8859-13', 'iso8859-13', 'iso885913'],
  'iso-8859-14': ['iso-8859-14', 'iso8859-14', 'iso885914'],
  'iso-8859-15': [
    'csisolatin9',
    'iso-8859-15',
    'iso8859-15',
    'iso885915',
    'iso_8859-15',
    'l9',
  ],
  'iso-8859-16': ['iso-8859-16'],
  'windows-874': [
    'dos-874',
    'iso-8859-11',
    'iso8859-11',
    'iso885911',
    'tis-620',
    'windows-874',
  ],
  'windows-1250': ['cp1250', 'windows-1250', 'x-cp1250'],
  'windows-1251': ['cp1251', 'windows-1251', 'x-cp1251'],
  'windows-1252': [
    'ansi_x3.4-1968',
    'ascii',
    'cp1252',
    'cp819',
    'csisolatin1',
    'ibm819',
    'iso-8859-1',
    'iso-ir-100',
    'iso8859-1',
    'iso88591',
    'iso_8859-1',
    'iso_8859-1:1987',
    'l1',
    'latin1',
    'us-ascii',
    'windows-1252',
    'x-cp1252',
    // Not in the standard: Python's codec name, read as Latin-1 before.
    'iso8859_1',
  ],
  'windows-1253': ['cp1253', 'windows-1253', 'x-cp1253'],
  'windows-1254': [
    'cp1254',
    'csisolatin5',
    'iso-8859-9',
    'iso-ir-148',
    'iso8859-9',
    'iso88599',
    'iso_8859-9',
    'iso_8859-9:1989',
    'l5',
    'latin5',
    'windows-1254',
    'x-cp1254',
  ],
  'windows-1255': ['cp1255', 'windows-1255', 'x-cp1255'],
  'windows-1256': ['cp1256', 'windows-1256', 'x-cp1256'],
  'windows-1257': ['cp1257', 'windows-1257', 'x-cp1257'],
  'windows-1258': ['cp1258', 'windows-1258', 'x-cp1258'],
  'gbk': [
    'chinese',
    'csgb2312',
    'csiso58gb231280',
    'gb2312',
    'gb_2312',
    'gb_2312-80',
    'gbk',
    'iso-ir-58',
    'x-gbk',
  ],
  'gb18030': ['gb18030'],
  'euc-jp': ['cseucpkdfmtjapanese', 'euc-jp', 'x-euc-jp'],
  'shift_jis': [
    'csshiftjis',
    'ms932',
    'ms_kanji',
    'shift-jis',
    'shift_jis',
    'sjis',
    'windows-31j',
    'x-sjis',
  ],
  'euc-kr': [
    'cseuckr',
    'csksc56011987',
    'euc-kr',
    'iso-ir-149',
    'korean',
    'ks_c_5601-1987',
    'ks_c_5601-1989',
    'ksc5601',
    'ksc_5601',
    'windows-949',
  ],
  'utf-16be': ['unicodefffe', 'utf-16be'],
  'utf-16le': [
    'csunicode',
    'iso-10646-ucs-2',
    'ucs-2',
    'unicode',
    'unicodefeff',
    'utf-16',
    'utf-16le',
  ],
};

final _decoderNames = {
  for (final MapEntry(key: name, value: labels) in _whatwgLabels.entries)
    for (final label in labels) label: name,
};

/// The standard's labels of encodings Buddy has no decoder for (Big5,
/// ISO-2022-JP, KOI8-R/U, macintosh, x-mac-cyrillic, x-user-defined) and of
/// its "replacement" encoding, which never decodes as text. Refused rather
/// than passed to the model as mojibake.
const _unsupportedLabels = {
  'big5',
  'big5-hkscs',
  'cn-big5',
  'csbig5',
  'x-x-big5',
  'csiso2022jp',
  'iso-2022-jp',
  'cskoi8r',
  'koi',
  'koi8',
  'koi8-r',
  'koi8_r',
  'koi8-ru',
  'koi8-u',
  'csmacintosh',
  'mac',
  'macintosh',
  'x-mac-roman',
  'x-mac-cyrillic',
  'x-mac-ukrainian',
  'x-user-defined',
  'csiso2022kr',
  'hz-gb-2312',
  'iso-2022-cn',
  'iso-2022-cn-ext',
  'iso-2022-kr',
  'replacement',
};

/// Whether [charset] names an encoding: a label of the standard (one Buddy
/// decodes or refuses) or one a shipped decoder knows. `none`, `binary` or
/// `utf8mb4` name none, so a page's `<meta charset>` outranks them.
bool namesPageEncoding(String charset) {
  final label = charset.trim().toLowerCase();
  return _decoderNames.containsKey(label) ||
      _unsupportedLabels.contains(label) ||
      Charset.getByName(label) != null;
}

/// The label to decode a page with whose `<meta charset>` says [label], as
/// the HTML Standard's prescan reads it: "If charset is UTF-16BE/LE, then set
/// charset to UTF-8. If charset is x-user-defined, then set charset to
/// windows-1252." A meta read from the bytes as ASCII can't be in UTF-16, nor
/// in UTF-32, so the charset package's own UTF-16 and UTF-32 labels (`utf16`,
/// `csUTF16LE`, `utf-32`), which browsers don't know, mean UTF-8 too.
String metaPageEncoding(String label) {
  if (label.trim().toLowerCase() == 'x-user-defined') return 'windows-1252';
  return _readAsAscii(label);
}

/// [label], or UTF-8 for a UTF-16 or UTF-32 label, the standard's and the
/// charset package's own, found in bytes read as ASCII.
String _readAsAscii(String label) {
  final name = label.trim().toLowerCase();
  return switch (_decoderNames[name]) {
    'utf-16be' || 'utf-16le' => 'utf-8',
    null => switch (Charset.getByName(name)) {
      Utf16Codec() || Utf32Codec() => 'utf-8',
      _ => label,
    },
    _ => label,
  };
}

/// The `<meta>` label in a page's first 1024 bytes, found as the HTML
/// Standard's prescan finds it
/// (https://html.spec.whatwg.org/multipage/parsing.html#prescan-a-byte-stream-to-determine-its-encoding):
/// comments and other tags are skipped, a `content` attribute's charset counts
/// only with `http-equiv="content-type"`, and a meta whose label names no
/// encoding ([namesPageEncoding]) is passed over for the next one. When no
/// meta names one, the first label found, so that a page that isn't UTF-8 is
/// still refused rather than read as mojibake (decodePageBytes); null when
/// there is none. The label is as the page wrote it; [metaPageEncoding] says
/// what it means.
String? prescanMetaCharset(List<int> bytes) {
  final scan = _Prescan(bytes);
  String? unknown;
  for (final label in scan.labels()) {
    if (namesPageEncoding(label)) return label;
    unknown ??= label;
  }
  return unknown;
}

/// The label to read a page with whose header charset names no encoding, from
/// its first 1024 bytes as the HTML Standard's prescan reads them: a UTF-16
/// `<?x` at the start is UTF-16, else a `<meta>` ([prescanMetaCharset], as
/// [metaPageEncoding] reads it), else the `encoding` of a leading
/// `<?xml … ?>` ([xmlDeclarationEncoding]; UTF-16 there means UTF-8)
/// (LLM-29.2). An XML document ([xml]: `text/xml`, `application/xml` or a
/// `+xml` type) is read by its declaration, so there the declaration
/// outranks a meta. When neither names an encoding, the first label found,
/// so that a page that isn't UTF-8 is still refused rather than read as
/// mojibake (decodePageBytes); null when there is none.
String? prescanPageEncoding(List<int> bytes, {bool xml = false}) {
  // "Prescan for UTF-16 XML declarations": `<?x` in UTF-16LE or UTF-16BE.
  bool starts(List<int> pattern) {
    if (bytes.length < pattern.length) return false;
    for (var i = 0; i < pattern.length; i++) {
      if (bytes[i] != pattern[i]) return false;
    }
    return true;
  }

  if (starts(const [0x3c, 0x00, 0x3f, 0x00, 0x78, 0x00])) return 'utf-16le';
  if (starts(const [0x00, 0x3c, 0x00, 0x3f, 0x00, 0x78])) return 'utf-16be';
  final declaration = xmlDeclarationEncoding(bytes);
  final declared = declaration != null && namesPageEncoding(declaration)
      ? _readAsAscii(declaration)
      : null;
  if (xml && declared != null) return declared;
  final meta = prescanMetaCharset(bytes);
  if (meta != null && namesPageEncoding(meta)) return metaPageEncoding(meta);
  if (declared != null) return declared;
  return xml ? declaration ?? meta : meta ?? declaration;
}

/// The HTML Standard's "get an XML encoding"
/// (https://html.spec.whatwg.org/multipage/parsing.html#concept-get-xml-encoding-when-sniffing):
/// the `encoding` label of the `<?xml … ?>` declaration the page's first
/// 1024 bytes start with, as the page wrote it, or null for none.
String? xmlDeclarationEncoding(List<int> bytes) {
  final end = bytes.length < 1024 ? bytes.length : 1024;
  bool at(int i, String ascii) {
    if (i + ascii.length > end) return false;
    for (var k = 0; k < ascii.length; k++) {
      if (bytes[i + k] != ascii.codeUnitAt(k)) return false;
    }
    return true;
  }

  if (!at(0, '<?xml')) return null;
  var declarationEnd = 5;
  while (declarationEnd < end && bytes[declarationEnd] != 0x3e) {
    declarationEnd++;
  }
  if (declarationEnd >= end) return null;
  // The first `encoding` before the declaration's '>'.
  var i = 5;
  while (true) {
    if (i + 8 > declarationEnd) return null;
    if (at(i, 'encoding')) break;
    i++;
  }
  i += 8;
  while (i < end && bytes[i] <= 0x20) {
    i++;
  }
  if (i >= end || bytes[i] != 0x3d) return null;
  i++;
  while (i < end && bytes[i] <= 0x20) {
    i++;
  }
  if (i >= end) return null;
  final quote = bytes[i];
  if (quote != 0x22 && quote != 0x27) return null;
  final from = i + 1;
  var to = from;
  while (to < end && bytes[to] != quote) {
    if (bytes[to] <= 0x20) return null;
    to++;
  }
  if (to >= end || to == from) return null;
  return String.fromCharCodes(bytes, from, to);
}

/// The byte walk of the prescan, over at most 1024 bytes.
class _Prescan {
  _Prescan(this._bytes) : _end = _bytes.length < 1024 ? _bytes.length : 1024;
  final List<int> _bytes;
  final int _end;
  var _at = 0;

  static bool _isSpace(int byte) =>
      byte == 0x09 ||
      byte == 0x0a ||
      byte == 0x0c ||
      byte == 0x0d ||
      byte == 0x20;

  static bool _isLetter(int byte) =>
      (byte | 0x20) >= 0x61 && (byte | 0x20) <= 0x7a;

  static int _lower(int byte) =>
      byte >= 0x41 && byte <= 0x5a ? byte + 0x20 : byte;

  /// Whether the bytes at [_at] are [text] (lowercase ASCII), ignoring case.
  bool _startsWith(String text) {
    if (_at + text.length > _end) return false;
    for (var i = 0; i < text.length; i++) {
      if (_lower(_bytes[_at + i]) != text.codeUnitAt(i)) return false;
    }
    return true;
  }

  /// Where [text] (ASCII) next starts from [from], or -1.
  int _indexOf(String text, int from) {
    for (var i = from; i + text.length <= _end; i++) {
      var found = true;
      for (var k = 0; k < text.length && found; k++) {
        found = _bytes[i + k] == text.codeUnitAt(k);
      }
      if (found) return i;
    }
    return -1;
  }

  /// The non-empty charset label of each meta the prescan would act on, in
  /// order. The prescan itself stops at the first that names an encoding.
  Iterable<String> labels() sync* {
    while (_at < _end) {
      if (_startsWith('<!--')) {
        // To the '>' of the first "-->", whose dashes may be the comment's own.
        final close = _indexOf('-->', _at + 2);
        if (close < 0) return;
        _at = close + 2;
      } else if (_startsWith('<meta') &&
          _at + 5 < _end &&
          (_isSpace(_bytes[_at + 5]) || _bytes[_at + 5] == 0x2f)) {
        _at += 6;
        final label = _meta();
        if (label != null && label.trim().isNotEmpty) yield label.trim();
      } else if (_startsWith('<') &&
          _at + 1 < _end &&
          (_isLetter(_bytes[_at + 1]) ||
              (_bytes[_at + 1] == 0x2f &&
                  _at + 2 < _end &&
                  _isLetter(_bytes[_at + 2])))) {
        while (_at < _end && !_isSpace(_bytes[_at]) && _bytes[_at] != 0x3e) {
          _at++;
        }
        while (_attribute() != null) {}
      } else if (_startsWith('<!') || _startsWith('</') || _startsWith('<?')) {
        final close = _indexOf('>', _at + 1);
        if (close < 0) return;
        _at = close;
      }
      _at++;
    }
  }

  /// The meta's charset label if the prescan would use it (with the pragma
  /// its `content` attribute needs), else null.
  String? _meta() {
    final seen = <String>{};
    var gotPragma = false;
    bool? needPragma;
    String? charset;
    String? unknownContent;
    for (
      var attribute = _attribute();
      attribute != null;
      attribute = _attribute()
    ) {
      final (name, value) = attribute;
      if (!seen.add(name)) continue;
      switch (name) {
        case 'http-equiv':
          if (value.toLowerCase() == 'content-type') gotPragma = true;
        case 'content':
          if (charset == null) {
            final label = _charsetInContent(value);
            if (label != null && namesPageEncoding(label)) {
              charset = label;
              needPragma = true;
            } else {
              unknownContent ??= label;
            }
          }
        case 'charset':
          charset = value;
          needPragma = false;
      }
    }
    if (needPragma == null) return gotPragma ? unknownContent : null;
    if (needPragma && !gotPragma) return null;
    return charset;
  }

  /// The HTML Standard's "get an attribute": the next attribute's name
  /// (lowercase) and value, or null at the tag's end. The value keeps its
  /// case; everything that reads it ignores case.
  (String, String)? _attribute() {
    while (_at < _end && (_isSpace(_bytes[_at]) || _bytes[_at] == 0x2f)) {
      _at++;
    }
    if (_at >= _end || _bytes[_at] == 0x3e) return null;
    final name = StringBuffer();
    while (true) {
      if (_at >= _end) return (name.toString(), '');
      final byte = _bytes[_at];
      if (byte == 0x3d && name.isNotEmpty) break;
      if (_isSpace(byte)) {
        while (_at < _end && _isSpace(_bytes[_at])) {
          _at++;
        }
        if (_at >= _end || _bytes[_at] != 0x3d) return (name.toString(), '');
        break;
      }
      if (byte == 0x2f || byte == 0x3e) return (name.toString(), '');
      name.writeCharCode(_lower(byte));
      _at++;
    }
    // Past the '=' and the spaces after it.
    _at++;
    while (_at < _end && _isSpace(_bytes[_at])) {
      _at++;
    }
    if (_at >= _end) return (name.toString(), '');
    final value = StringBuffer();
    final first = _bytes[_at];
    if (first == 0x22 || first == 0x27) {
      while (true) {
        _at++;
        if (_at >= _end) return (name.toString(), value.toString());
        if (_bytes[_at] == first) {
          _at++;
          return (name.toString(), value.toString());
        }
        value.writeCharCode(_bytes[_at]);
      }
    }
    if (first == 0x3e) return (name.toString(), '');
    while (_at < _end && !_isSpace(_bytes[_at]) && _bytes[_at] != 0x3e) {
      value.writeCharCode(_bytes[_at]);
      _at++;
    }
    return (name.toString(), value.toString());
  }

  /// The HTML Standard's "extracting a character encoding from a meta
  /// element": the label after `charset=` in a `content` attribute, or null.
  static String? _charsetInContent(String content) {
    final lower = content.toLowerCase();
    var from = 0;
    while (true) {
      final found = lower.indexOf('charset', from);
      if (found < 0) return null;
      var i = found + 7;
      while (i < content.length && _isSpace(content.codeUnitAt(i))) {
        i++;
      }
      if (i >= content.length || content.codeUnitAt(i) != 0x3d) {
        from = i;
        continue;
      }
      i++;
      while (i < content.length && _isSpace(content.codeUnitAt(i))) {
        i++;
      }
      if (i >= content.length) return null;
      final first = content.codeUnitAt(i);
      if (first == 0x22 || first == 0x27) {
        final close = content.indexOf(String.fromCharCode(first), i + 1);
        return close < 0 ? null : content.substring(i + 1, close);
      }
      var stop = i;
      while (stop < content.length &&
          !_isSpace(content.codeUnitAt(stop)) &&
          content.codeUnitAt(stop) != 0x3b) {
        stop++;
      }
      return content.substring(i, stop);
    }
  }
}

/// [bytes] as the WHATWG Encoding Standard decodes them with the encoding
/// [charset] names, malformed bytes becoming U+FFFD. Throws a
/// [FormatException] for an encoding Buddy has no decoder for.
String decodePageBytes(List<int> bytes, String charset) {
  // As in the standard, a byte order mark outranks the label.
  if (bytes.length >= 3 &&
      bytes[0] == 0xef &&
      bytes[1] == 0xbb &&
      bytes[2] == 0xbf) {
    return const Utf8Decoder(allowMalformed: true).convert(bytes, 3);
  }
  if (hasUtf16BeBom(bytes)) return _decodeUtf16(bytes, 2, bigEndian: true);
  if (hasUtf16LeBom(bytes)) return _decodeUtf16(bytes, 2, bigEndian: false);
  final label = charset.trim().toLowerCase();
  if (_unsupportedLabels.contains(label)) {
    throw FormatException('Unsupported page charset: $charset');
  }
  final name = _decoderNames[label] ?? label;
  if (name == 'utf-16be') return _decodeUtf16(bytes, 0, bigEndian: true);
  if (name == 'utf-16le') return _decodeUtf16(bytes, 0, bigEndian: false);
  final encoding = Charset.getByName(name);
  if (encoding == null) {
    // No decoder knows the label. Valid UTF-8 still reads as such; anything
    // else would reach the model as mojibake.
    try {
      return utf8.decode(bytes);
    } on FormatException {
      throw FormatException('Unsupported page charset: $charset');
    }
  }
  if (encoding is Utf8Codec) return utf8.decode(bytes, allowMalformed: true);
  if (encoding is CodePage) {
    final characters = _codePageCharacters(encoding);
    final units = Uint16List(bytes.length);
    for (var i = 0; i < bytes.length; i++) {
      units[i] = characters.codeUnitAt(bytes[i]);
    }
    return String.fromCharCodes(units);
  }
  if (encoding is GbkCodec) return _decodeGb18030(bytes);
  if (encoding is ShiftJISCodec) return _decodeShiftJis(bytes);
  if (encoding is EucJPCodec) return _decodeEucJp(bytes);
  if (encoding is EucKRCodec) return _decodeEucKr(bytes);
  try {
    return encoding.decode(bytes);
  } catch (_) {
    return utf8.decode(bytes, allowMalformed: true);
  }
}

/// UTF-16 from [start] as the WHATWG decoder reads it: a lone surrogate is
/// one U+FFFD and the code unit after it is read on its own, and an odd last
/// byte is one U+FFFD, the same one as a high surrogate before it. The
/// package's decoder drops the code unit after a lone high surrogate.
String _decodeUtf16(List<int> bytes, int start, {required bool bigEndian}) {
  final units = Uint16List((bytes.length - start) ~/ 2);
  for (var k = 0; k < units.length; k++) {
    final i = start + 2 * k;
    units[k] = bigEndian
        ? (bytes[i] << 8) | bytes[i + 1]
        : (bytes[i + 1] << 8) | bytes[i];
  }
  final oddByte = (bytes.length - start).isOdd;
  final text = StringBuffer();
  var from = 0;
  var endsInLoneHigh = false;
  for (var k = 0; k < units.length; k++) {
    final unit = units[k];
    if (unit < 0xd800 || unit > 0xdfff) continue;
    if (unit < 0xdc00 &&
        k + 1 < units.length &&
        units[k + 1] >= 0xdc00 &&
        units[k + 1] <= 0xdfff) {
      k++;
      continue;
    }
    text
      ..write(String.fromCharCodes(units, from, k))
      ..writeCharCode(0xfffd);
    from = k + 1;
    endsInLoneHigh = unit < 0xdc00 && from == units.length;
  }
  if (from == 0 && !oddByte) return String.fromCharCodes(units);
  text.write(String.fromCharCodes(units, from));
  if (oddByte && !endsInLoneHigh) text.writeCharCode(0xfffd);
  return text.toString();
}

/// Where WHATWG's indexes correct the package's code pages, as the byte the
/// correction starts at and its characters: its windows-874 has one U+FFFD
/// too many before ‘, so 0x91–0x98 read one byte off (0x98, a C1 control in
/// the index, is U+FFFD like the package's other C1 bytes), and its
/// ISO-8859-3 has ¤ at 0xA5, which the index leaves unassigned, instead of
/// 0xA4.
final _codePageFixes = {
  windows874: (0x91, '‘’“”•–—\uFFFD'),
  latin3: (0xa4, '¤\uFFFD'),
};

final _codePageTables = <CodePage, String>{};

/// The 256 characters Buddy reads [page]'s bytes as: the package's, with
/// [_codePageFixes], and 0x7F as itself, which the standard reads as ASCII
/// and every package table as U+FFFD.
String _codePageCharacters(CodePage page) =>
    _codePageTables.putIfAbsent(page, () {
      final (from, chars) = _codePageFixes[page] ?? (0, '');
      return String.fromCharCodes([
        for (var byte = 0; byte < 256; byte++)
          if (byte == 0x7f)
            byte
          else if (byte >= from && byte < from + chars.length)
            chars.codeUnitAt(byte - from)
          else
            page[byte],
      ]);
    });

/// EUC-KR as the WHATWG decoder reads it: a lead byte and the byte after it
/// that make no code are one U+FFFD, an ASCII byte among them read again.
String _decodeEucKr(List<int> bytes) {
  final text = StringBuffer();
  for (var index = 0; index < bytes.length; index++) {
    final lead = bytes[index];
    if (lead < 0x80) {
      text.writeCharCode(lead);
      continue;
    }
    if (lead < 0x81 || lead > 0xfe || index + 1 == bytes.length) {
      text.writeCharCode(0xfffd);
      continue;
    }
    final trail = bytes[index + 1];
    // The package's tables are the wrong way round, so its encoder is what
    // reads a code: given it as one UTF-16 code unit, it returns the code's
    // character as two bytes.
    final mapped = trail >= 0x41 && trail <= 0xfe
        ? eucKr.encode(String.fromCharCode((lead << 8) | trail))
        : const <int>[];
    if (mapped.length == 2) {
      text.writeCharCode((mapped[0] << 8) | mapped[1]);
      index++;
      continue;
    }
    text.writeCharCode(0xfffd);
    // As in the standard, an ASCII byte after a lead byte without a code is
    // read on its own.
    if (trail >= 0x80) index++;
  }
  return text.toString();
}

/// gb18030, which the standard also reads GBK and gb2312 with, as its
/// decoder does. The package's GBK decoder takes any byte above 0x7F as a
/// lead byte and the next as its trail, whatever they are, and has no
/// four-byte codes, so here it only reads the stretches of ASCII and
/// two-byte codes between the rest. Its table follows index-gb18030 but for
/// the codes GB18030-2022 took off private use ([_gb18030Changes]).
String _decodeGb18030(List<int> bytes) {
  const decoder = GbkDecoder(allowMalformed: true);
  final text = StringBuffer();
  var start = 0;
  var i = 0;
  while (i < bytes.length) {
    final lead = bytes[i];
    if (lead < 0x80) {
      i++;
      continue;
    }
    final trail = i + 1 < bytes.length ? bytes[i + 1] : -1;
    // The character the bytes from [i] make, and where the next one starts.
    final (int, int) read;
    if (lead == 0x80) {
      read = (0x20ac, i + 1);
    } else if (lead == 0xff || trail < 0) {
      read = (0xfffd, i + 1);
    } else if (trail >= 0x30 && trail <= 0x39) {
      read = _gb18030FourByte(bytes, i);
    } else if ((trail >= 0x40 && trail <= 0x7e) ||
        (trail >= 0x80 && trail <= 0xfe)) {
      final change = _gb18030Changes[(lead << 8) | trail];
      if (change == null) {
        i += 2;
        continue;
      }
      read = (change, i + 2);
    } else {
      // As in the standard, an ASCII byte after a lead byte without a code
      // is read on its own.
      read = (0xfffd, trail < 0x80 ? i + 1 : i + 2);
    }
    text
      ..write(decoder.convert(bytes, start, i))
      ..writeCharCode(read.$1);
    start = i = read.$2;
  }
  if (start == 0) return decoder.convert(bytes);
  text.write(decoder.convert(bytes, start));
  return text.toString();
}

/// The character of the four-byte gb18030 code at [i] (a lead byte and a
/// digit), and where the next one starts. As in the standard, a broken code
/// is one U+FFFD and the bytes after its lead byte are read again, unless
/// the page ends inside it.
(int, int) _gb18030FourByte(List<int> bytes, int i) {
  if (i + 2 == bytes.length) return (0xfffd, i + 2);
  final third = bytes[i + 2];
  if (third < 0x81 || third > 0xfe) return (0xfffd, i + 1);
  if (i + 3 == bytes.length) return (0xfffd, i + 3);
  final fourth = bytes[i + 3];
  if (fourth < 0x30 || fourth > 0x39) return (0xfffd, i + 1);
  final pointer =
      (bytes[i] - 0x81) * 12600 +
      (bytes[i + 1] - 0x30) * 1260 +
      (third - 0x81) * 10 +
      fourth -
      0x30;
  return (_gb18030RangesCodePoint(pointer) ?? 0xfffd, i + 4);
}

/// The standard's "index gb18030 ranges code point" for [pointer], or null.
int? _gb18030RangesCodePoint(int pointer) {
  if ((pointer > 39419 && pointer < 189000) || pointer > 1237575) return null;
  if (pointer == 7457) return 0xe7c7;
  // The last range that starts at or before [pointer].
  var low = 0;
  var high = _gb18030Ranges.length ~/ 2 - 1;
  while (low < high) {
    final middle = (low + high + 1) ~/ 2;
    if (_gb18030Ranges[middle * 2] <= pointer) {
      low = middle;
    } else {
      high = middle - 1;
    }
  }
  return _gb18030Ranges[low * 2 + 1] + pointer - _gb18030Ranges[low * 2];
}

/// Shift_JIS through the package's tolerant decoder, except where it falls
/// short of the WHATWG decoder: it indexes past a lead byte at the end, reads
/// 0x80 as U+FFFD (the standard: U+0080), swallows an ASCII byte that makes no
/// code with the lead byte before it, and reads a lead byte 0xF0–0xFC alone,
/// where the standard reads a pair: the user-defined codes 0xF040–0xF9FC as
/// private use (U+E000–U+E757), the IBM extensions ([_ibmExtension]), and any
/// other pair as one U+FFFD. Each stretch between those goes to the package
/// whole, so no valid byte sequence is split.
String _decodeShiftJis(List<int> bytes) {
  const decoder = ShiftJISDecoder(allowMalformed: true);
  final text = StringBuffer();
  var start = 0;
  // The package's reading of the stretch up to [end], then [char].
  void writeUpTo(int end, String char) {
    text
      ..write(decoder.convert(bytes.sublist(start, end)))
      ..write(char);
  }

  for (var i = 0; i < bytes.length; i++) {
    final lead = bytes[i];
    if (lead == 0x80) {
      writeUpTo(i, '\u0080');
      start = i + 1;
      continue;
    }
    // The package reads these lead bytes with a trail byte, and 0xF0–0xFC
    // alone.
    final paired =
        (lead >= 0x81 && lead <= 0x9f) || (lead >= 0xe0 && lead <= 0xef);
    if (!paired && (lead < 0xf0 || lead > 0xfc)) continue;
    if (i + 1 == bytes.length) {
      writeUpTo(i, '\uFFFD');
      return text.toString();
    }
    final trail = bytes[i + 1];
    final pointer = _shiftJisPointer(lead, trail);
    // Pointers 8836–10715 (0xF040–0xF9FC) are the user-defined codes.
    final char = pointer >= 8836 && pointer <= 10715
        ? String.fromCharCode(0xe000 - 8836 + pointer)
        : _ibmExtension(pointer);
    // The package reads the other pairs of these lead bytes as the standard
    // does, unless an ASCII trail byte makes no code.
    if (char == null &&
        paired &&
        (trail >= 0x80 ||
            (pointer >= 0 && decoder.convert([lead, trail]) != '\uFFFD'))) {
      i++;
      continue;
    }
    writeUpTo(i, char ?? '\uFFFD');
    // As in the standard, an ASCII byte after a lead byte without a code is
    // read on its own.
    if (char == null && trail < 0x80) {
      start = i + 1;
    } else {
      start = i + 2;
      i++;
    }
  }
  if (start == 0) return decoder.convert(bytes);
  text.write(decoder.convert(bytes.sublist(start)));
  return text.toString();
}

/// The index-jis0208 pointer of a Shift_JIS byte pair, or -1 when [trail] is
/// no trail byte.
int _shiftJisPointer(int lead, int trail) {
  if (trail < 0x40 || trail == 0x7f || trail > 0xfc) return -1;
  return (lead - (lead < 0xa0 ? 0x81 : 0xc1)) * 188 +
      trail -
      (trail < 0x7f ? 0x40 : 0x41);
}

/// EUC-JP as the WHATWG decoder reads it: a malformed sequence becomes one
/// U+FFFD, and an ASCII byte that cut it short is kept. The package's decoder
/// throws on any unmapped code (in both modes) and reads past a lead byte at
/// the end, so it only maps one well-formed sequence at a time here, and only
/// half-width katakana and JIS X 0212 (whose table differs from
/// index-jis0212 only at 0x8FA2B7, and which is read once, [_jis0212]): a
/// two-byte code is read from the standard's index-jis0208 ([_jis0208]),
/// which its table doesn't follow.
String _decodeEucJp(List<int> bytes) {
  final text = StringBuffer();
  var index = 0;
  while (index < bytes.length) {
    final lead = bytes[index++];
    if (lead < 0x80) {
      text.writeCharCode(lead);
      continue;
    }
    final sequence = [lead];
    if (lead == 0x8e || lead == 0x8f || (lead >= 0xa1 && lead <= 0xfe)) {
      final length = lead == 0x8f ? 3 : 2;
      // Half-width katakana (after 0x8E) end at 0xDF.
      final last = lead == 0x8e ? 0xdf : 0xfe;
      while (sequence.length < length && index < bytes.length) {
        final byte = bytes[index];
        if (byte < 0xa1 || byte > last) {
          if (byte >= 0x80) index++;
          break;
        }
        sequence.add(byte);
        index++;
      }
      if (sequence.length == length) {
        if (lead >= 0xa1) {
          text.write(_jis0208((lead - 0xa1) * 94 + sequence[1] - 0xa1));
          continue;
        }
        // The package's table reads this code as ~ (U+007E), where
        // index-jis0212 has ～ (U+FF5E).
        if (lead == 0x8f && sequence[1] == 0xa2 && sequence[2] == 0xb7) {
          text.writeCharCode(0xff5e);
          continue;
        }
        if (lead == 0x8f) {
          final char = _jis0212[(sequence[1] - 0xa1) * 94 + sequence[2] - 0xa1];
          if (char != null) {
            text.write(char);
            continue;
          }
        } else {
          try {
            text.write(eucJp.decode(sequence));
            continue;
          } on FormatException {
            // Unassigned code: replaced below.
          }
        }
      }
    }
    text.writeCharCode(0xfffd);
  }
  return text.toString();
}

/// The package's JIS X 0212 character for each three-byte EUC-JP code 0x8F
/// b2 b3, at (b2 - 0xA1) × 94 + b3 - 0xA1, or null where
/// it has none. Built once, on the first such code a page holds: the
/// package's decoder throws on an unassigned code, and a page of them would
/// otherwise cost a thrown error each, seconds for a large page (LLM-27).
final _jis0212 = List<String?>.generate(94 * 94, (pointer) {
  try {
    return eucJp.decode([0x8f, 0xa1 + pointer ~/ 94, 0xa1 + pointer % 94]);
  } on FormatException {
    return null;
  }
}, growable: false);

/// index-jis0208's character at a [pointer] EUC-JP reaches (below 8836), or
/// U+FFFD. Shift_JIS shares the index, and the package's Shift_JIS table
/// follows it but for the IBM extensions ([_ibmExtension]), while its EUC-JP
/// table lacks row 13 (①, Ⅰ, ㈱) and keeps JIS X 0208's own mapping for seven
/// symbols (0xA1C1 〜 U+301C, where the index has ～ U+FF5E).
String _jis0208(int pointer) {
  if (_ibmExtension(pointer) case final char?) return char;
  final row = pointer ~/ 188;
  final cell = pointer % 188;
  return const ShiftJISDecoder(allowMalformed: true).convert([
    row + (row < 0x1f ? 0x81 : 0xc1),
    cell + (cell < 0x3f ? 0x40 : 0x41),
  ]);
}

/// The IBM extension of index-jis0208 at [pointer], which neither package
/// table has, or null. Both runs hold the same 360 kanji, [_ibmKanji].
String? _ibmExtension(int pointer) {
  final String char;
  if (pointer >= 8272 && pointer < 8272 + _necSelectedIbmExtensions.length) {
    char = _necSelectedIbmExtensions[pointer - 8272];
  } else if (pointer >= 10716 && pointer < 10716 + _ibmExtensions.length) {
    char = _ibmExtensions[pointer - 10716];
  } else {
    return null;
  }
  return char == '\uFFFD' ? null : char;
}

/// Pointers 8272–8647 (Shift_JIS 0xED40–0xEEFC, EUC-JP rows 89–92, 0xF9A1–
/// 0xFCFE): the NEC-selected IBM extensions; two codes are unassigned.
const _necSelectedIbmExtensions = '$_ibmKanji\uFFFD\uFFFDⅰⅱⅲⅳⅴⅵⅶⅷⅸⅹ￢￤＇＂';

/// Pointers 10716–11103 (Shift_JIS 0xFA40–0xFC4B): the IBM extensions.
const _ibmExtensions = 'ⅰⅱⅲⅳⅴⅵⅶⅷⅸⅹⅠⅡⅢⅣⅤⅥⅦⅧⅨⅩ￢￤＇＂㈱№℡∵$_ibmKanji';

/// From https://encoding.spec.whatwg.org/index-jis0208.txt (2024-09-18),
/// pointers 8272–8631, with the compatibility ideographs (U+F900–U+FAFF)
/// escaped, since Unicode normalization would turn most into other kanji.
const _ibmKanji =
    '纊褜鍈銈蓜俉炻昱棈鋹曻彅丨仡仼伀伃伹佖侒侊侚侔俍偀倢俿倞偆偰'
    '偂傔僴僘兊兤冝冾凬刕劜劦勀勛匀匇匤卲厓厲叝\uFA0E咜咊咩哿喆坙坥垬'
    '埈埇\uFA0F\uFA10增墲夋奓奛奝奣妤妺孖寀甯寘寬尞岦岺峵崧嵓\uFA11嵂嵭嶸嶹巐'
    '弡弴彧德忞恝悅悊惞惕愠惲愑愷愰憘戓抦揵摠撝擎敎昀昕昻昉昮昞昤'
    '晥晗晙\uFA12晳暙暠暲暿曺朎\uF929杦枻桒柀栁桄棏\uFA13楨\uFA14榘槢樰橫橆橳橾櫢'
    '櫤毖氿汜沆汯泚洄涇浯涖涬淏淸淲淼渹湜渧渼溿澈澵濵瀅瀇瀨炅炫焏'
    '焄煜煆煇\uFA15燁燾犱犾猤\uFA16獷玽珉珖珣珒琇珵琦琪琩琮瑢璉璟甁畯皂皜'
    '皞皛皦\uFA17睆劯砡硎硤硺礰\uFA18\uFA19\uFA1A禔\uFA1B禛竑竧\uFA1C竫箞\uFA1D絈絜綷綠緖繒罇'
    '羡\uFA1E茁荢荿菇菶葈蒴蕓蕙蕫\uFA1F薰\uFA20\uFA21蠇裵訒訷詹誧誾諟\uFA22諶譓譿賰賴'
    '贒赶\uFA23軏\uFA24\uFA25遧郞\uFA26鄕鄧釚釗釞釭釮釤釥鈆鈐鈊鈺鉀鈼鉎鉙鉑鈹鉧銧'
    '鉷鉸鋧鋗鋙鋐\uFA27鋕鋠鋓錥錡鋻\uFA28錞鋿錝錂鍰鍗鎤鏆鏞鏸鐱鑅鑈閒\uF9DC\uFA29'
    '隝隯霳霻靃靍靏靑靕顗顥\uFA2A\uFA2B餧\uFA2C馞驎髙髜魵魲鮏鮱鮻鰀鵰鵫\uFA2D鸙黑';

/// The two-byte codes GB18030-2022 took off private use, with their
/// characters in https://encoding.spec.whatwg.org/index-gb18030.txt
/// (2024-09-18): vertical punctuation, eight ideographs, ḿ and the
/// ideographic space. The package's table has GB18030-2005's private-use
/// characters for them.
const _gb18030Changes = {
  0xa6d9: 0xfe10,
  0xa6da: 0xfe12,
  0xa6db: 0xfe11,
  0xa6dc: 0xfe13,
  0xa6dd: 0xfe14,
  0xa6de: 0xfe15,
  0xa6df: 0xfe16,
  0xa6ec: 0xfe17,
  0xa6ed: 0xfe18,
  0xa6f3: 0xfe19,
  0xfe59: 0x9fb4,
  0xfe61: 0x9fb5,
  0xfe66: 0x9fb6,
  0xfe67: 0x9fb7,
  0xfe6d: 0x9fb8,
  0xfe7e: 0x9fb9,
  0xfe90: 0x9fba,
  0xfea0: 0x9fbb,
  0xa8bc: 0x1e3f,
  0xa3a0: 0x3000,
};

// dart format off
/// https://encoding.spec.whatwg.org/index-gb18030-ranges.txt (2024-09-18):
/// each range's first pointer, then its first code point.
const _gb18030Ranges = [
  0, 0x0080, 36, 0x00a5, 38, 0x00a9, 45, 0x00b2, 50, 0x00b8, 81, 0x00d8,
  89, 0x00e2, 95, 0x00eb, 96, 0x00ee, 100, 0x00f4, 103, 0x00f8, 104, 0x00fb,
  105, 0x00fd, 109, 0x0102, 126, 0x0114, 133, 0x011c, 148, 0x012c, 172, 0x0145,
  175, 0x0149, 179, 0x014e, 208, 0x016c, 306, 0x01cf, 307, 0x01d1, 308, 0x01d3,
  309, 0x01d5, 310, 0x01d7, 311, 0x01d9, 312, 0x01db, 313, 0x01dd, 341, 0x01fa,
  428, 0x0252, 443, 0x0262, 544, 0x02c8, 545, 0x02cc, 558, 0x02da, 741, 0x03a2,
  742, 0x03aa, 749, 0x03c2, 750, 0x03ca, 805, 0x0402, 819, 0x0450, 820, 0x0452,
  7922, 0x2011, 7924, 0x2017, 7925, 0x201a, 7927, 0x201e, 7934, 0x2027,
  7943, 0x2031, 7944, 0x2034, 7945, 0x2036, 7950, 0x203c, 8062, 0x20ad,
  8148, 0x2104, 8149, 0x2106, 8152, 0x210a, 8164, 0x2117, 8174, 0x2122,
  8236, 0x216c, 8240, 0x217a, 8262, 0x2194, 8264, 0x219a, 8374, 0x2209,
  8380, 0x2210, 8381, 0x2212, 8384, 0x2216, 8388, 0x221b, 8390, 0x2221,
  8392, 0x2224, 8393, 0x2226, 8394, 0x222c, 8396, 0x222f, 8401, 0x2238,
  8406, 0x223e, 8416, 0x2249, 8419, 0x224d, 8424, 0x2253, 8437, 0x2262,
  8439, 0x2268, 8445, 0x2270, 8482, 0x2296, 8485, 0x229a, 8496, 0x22a6,
  8521, 0x22c0, 8603, 0x2313, 8936, 0x246a, 8946, 0x249c, 9046, 0x254c,
  9050, 0x2574, 9063, 0x2590, 9066, 0x2596, 9076, 0x25a2, 9092, 0x25b4,
  9100, 0x25be, 9108, 0x25c8, 9111, 0x25cc, 9113, 0x25d0, 9131, 0x25e6,
  9162, 0x2607, 9164, 0x260a, 9218, 0x2641, 9219, 0x2643, 11329, 0x2e82,
  11331, 0x2e85, 11334, 0x2e89, 11336, 0x2e8d, 11346, 0x2e98, 11361, 0x2ea8,
  11363, 0x2eab, 11366, 0x2eaf, 11370, 0x2eb4, 11372, 0x2eb8, 11375, 0x2ebc,
  11389, 0x2ecb, 11682, 0x2ffc, 11686, 0x3004, 11687, 0x3018, 11692, 0x301f,
  11694, 0x302a, 11714, 0x303f, 11716, 0x3094, 11723, 0x309f, 11725, 0x30f7,
  11730, 0x30ff, 11736, 0x312a, 11982, 0x322a, 11989, 0x3232, 12102, 0x32a4,
  12336, 0x3390, 12348, 0x339f, 12350, 0x33a2, 12384, 0x33c5, 12393, 0x33cf,
  12395, 0x33d3, 12397, 0x33d6, 12510, 0x3448, 12553, 0x3474, 12851, 0x359f,
  12962, 0x360f, 12973, 0x361b, 13738, 0x3919, 13823, 0x396f, 13919, 0x39d1,
  13933, 0x39e0, 14080, 0x3a74, 14298, 0x3b4f, 14585, 0x3c6f, 14698, 0x3ce1,
  15583, 0x4057, 15847, 0x4160, 16318, 0x4338, 16434, 0x43ad, 16438, 0x43b2,
  16481, 0x43de, 16729, 0x44d7, 17102, 0x464d, 17122, 0x4662, 17315, 0x4724,
  17320, 0x472a, 17402, 0x477d, 17418, 0x478e, 17859, 0x4948, 17909, 0x497b,
  17911, 0x497e, 17915, 0x4984, 17916, 0x4987, 17936, 0x499c, 17939, 0x49a0,
  17961, 0x49b8, 18664, 0x4c78, 18703, 0x4ca4, 18814, 0x4d1a, 18962, 0x4daf,
  19043, 0x9fa6, 33469, 0xe76c, 33470, 0xe7c8, 33471, 0xe7e7, 33484, 0xe815,
  33485, 0xe819, 33490, 0xe81f, 33497, 0xe827, 33501, 0xe82d, 33505, 0xe833,
  33513, 0xe83c, 33520, 0xe844, 33536, 0xe856, 33550, 0xe865, 37845, 0xf92d,
  37921, 0xf97a, 37948, 0xf996, 38029, 0xf9e8, 38038, 0xf9f2, 38064, 0xfa10,
  38065, 0xfa12, 38066, 0xfa15, 38069, 0xfa19, 38075, 0xfa22, 38076, 0xfa25,
  38078, 0xfa2a, 39108, 0xfe32, 39109, 0xfe45, 39113, 0xfe53, 39114, 0xfe58,
  39115, 0xfe67, 39116, 0xfe6c, 39265, 0xff5f, 39394, 0xffe6, 189000, 0x10000,
];
// dart format on
