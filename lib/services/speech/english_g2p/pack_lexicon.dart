// Compact in-memory form of the Kokoro pack's American English lexicon
// (`lexicon-us-en.txt`, one `word p h o n e m e s` entry per line,
// lowercase keys).
//
// [PackLexicon.entry] is a Dart adaptation of `grow_dictionary` in
// hexgrad/misaki/misaki/en.py at fba1236595f2d2bf21d414ba6e57d25256afada3
// (Misaki 0.9.4, Apache-2.0), via misakid 0.1.0
// lib/src/languages/en/lexicon_data.dart (Apache-2.0).
//
// Modifications: one flat table parsed from the American pack lexicon
// instead of misakid's embedded gold/silver JSON for both dialects; the pack
// already lowercased every key, so the capitalised-alias rule maps Title-case
// and single capital letters onto the lowercase keys, and the capital letter
// A (which the pack folded into the article `a`) is restored to its letter
// name.

import 'dart:convert';
import 'dart:typed_data';

/// The letter name of capital A, which the pack folded into the article `a`.
const String _letterA = 'ˈA';

/// Immutable word -> phoneme table with the spaces of the pack removed.
///
/// Keys are stored as their UTF-8 bytes and values as UTF-16 code units in
/// two flat buffers indexed by an open-addressing hash table, so the 180k-line
/// pack costs a few megabytes instead of hundreds of thousands of objects.
final class PackLexicon {
  PackLexicon._(
    this._keys,
    this._keyOffsets,
    this._values,
    this._valueOffsets,
    this._slots,
  );

  /// Parses pack lexicon [bytes] (UTF-8).
  ///
  /// Blank lines are skipped. Throws a [FormatException] for a line with no
  /// phonemes or with malformed UTF-8. A repeated key keeps its last entry.
  factory PackLexicon.parse(Uint8List bytes) {
    var entries = 0;
    var keyBytes = 0;
    var valueUnits = 0;
    _forEachLine(bytes, (lineNumber, start, keyEnd, end) {
      final units = _countUnits(bytes, keyEnd, end);
      if (units == 0) {
        throw FormatException('Lexicon line $lineNumber has no phonemes.');
      }
      entries++;
      keyBytes += keyEnd - start;
      valueUnits += units;
    });

    final keys = Uint8List(keyBytes);
    final keyOffsets = Int32List(entries + 1);
    final values = Uint16List(valueUnits);
    final valueOffsets = Int32List(entries + 1);
    var entry = 0;
    var keyCursor = 0;
    var valueCursor = 0;
    _forEachLine(bytes, (lineNumber, start, keyEnd, end) {
      keys.setRange(keyCursor, keyCursor + keyEnd - start, bytes, start);
      keyCursor += keyEnd - start;
      valueCursor = _decodeValue(bytes, keyEnd, end, values, valueCursor, () {
        throw FormatException('Lexicon line $lineNumber is not valid UTF-8.');
      });
      entry++;
      keyOffsets[entry] = keyCursor;
      valueOffsets[entry] = valueCursor;
    });

    var capacity = 16;
    while (capacity < entries * 2) {
      capacity <<= 1;
    }
    final slots = Int32List(capacity);
    final lexicon = PackLexicon._(
      keys,
      keyOffsets,
      values,
      valueOffsets,
      slots,
    );
    for (var index = 0; index < entries; index++) {
      lexicon._insert(index);
    }
    return lexicon;
  }

  /// Parses pack-format [lines] (used by tests).
  factory PackLexicon.fromLines(Iterable<String> lines) =>
      PackLexicon.parse(utf8.encode(lines.join('\n')));

  final Uint8List _keys;
  final Int32List _keyOffsets;
  final Uint16List _values;
  final Int32List _valueOffsets;
  // Entry index + 1 per slot; 0 is empty.
  final Int32List _slots;

  /// Exact lookup of a pack key (already lowercase).
  String? operator [](String key) => _value(_find(key));

  /// Whether the exact pack [key] exists (no value is decoded).
  bool containsKey(String key) => _find(key) >= 0;

  /// Misaki's grown-dictionary lookup over the lowercase pack keys.
  ///
  /// Lowercase words and Title-case words (`Apple` -> `apple`) resolve to the
  /// lowercase key; a single capital letter resolves to its letter name. Other
  /// casings (all caps, mixed case) are not entries, which lets the caller's
  /// acronym and CamelCase rules see them.
  String? entry(String word) =>
      word == 'A' ? _letterA : _value(_find(_entryKey(word)));

  /// Whether [entry] finds [word] (no value is decoded).
  bool hasEntry(String word) => word == 'A' || _find(_entryKey(word)) >= 0;

  /// The pack key [entry] reads for [word], or `null` for other casings.
  static String? _entryKey(String word) {
    if (word.isEmpty) {
      return null;
    }
    final lower = word.toLowerCase();
    if (word.length == 1 || word == lower) {
      return lower;
    }
    final first = word.substring(0, 1);
    if (first != first.toLowerCase() &&
        word.substring(1) == lower.substring(1)) {
      return lower;
    }
    return null;
  }

  /// Entry index of [key], or -1.
  int _find(String? key) {
    if (key == null) {
      return -1;
    }
    final bytes = _keyBytes(key);
    final mask = _slots.length - 1;
    var slot = _hash(bytes, 0, bytes.length) & mask;
    while (true) {
      final stored = _slots[slot];
      if (stored == 0) {
        return -1;
      }
      if (_keyEquals(stored - 1, bytes)) {
        return stored - 1;
      }
      slot = (slot + 1) & mask;
    }
  }

  String? _value(int index) => index < 0
      ? null
      : String.fromCharCodes(
          _values,
          _valueOffsets[index],
          _valueOffsets[index + 1],
        );

  void _insert(int index) {
    final start = _keyOffsets[index];
    final end = _keyOffsets[index + 1];
    final mask = _slots.length - 1;
    var slot = _hash(_keys, start, end) & mask;
    while (true) {
      final stored = _slots[slot];
      if (stored == 0) {
        _slots[slot] = index + 1;
        return;
      }
      if (_sameKey(stored - 1, index)) {
        _slots[slot] = index + 1;
        return;
      }
      slot = (slot + 1) & mask;
    }
  }

  bool _sameKey(int left, int right) {
    final leftStart = _keyOffsets[left];
    final rightStart = _keyOffsets[right];
    final length = _keyOffsets[left + 1] - leftStart;
    if (_keyOffsets[right + 1] - rightStart != length) {
      return false;
    }
    for (var offset = 0; offset < length; offset++) {
      if (_keys[leftStart + offset] != _keys[rightStart + offset]) {
        return false;
      }
    }
    return true;
  }

  bool _keyEquals(int index, List<int> bytes) {
    final start = _keyOffsets[index];
    if (_keyOffsets[index + 1] - start != bytes.length) {
      return false;
    }
    for (var offset = 0; offset < bytes.length; offset++) {
      if (_keys[start + offset] != bytes[offset]) {
        return false;
      }
    }
    return true;
  }
}

List<int> _keyBytes(String key) {
  for (var index = 0; index < key.length; index++) {
    if (key.codeUnitAt(index) > 0x7f) {
      return utf8.encode(key);
    }
  }
  return key.codeUnits;
}

// djb2-xor, kept within 30 bits so it is exact on every Dart platform.
const _hashMask = (1 << 30) - 1;

int _hash(List<int> bytes, int start, int end) {
  var hash = 5381;
  for (var index = start; index < end; index++) {
    hash = ((hash * 33) ^ bytes[index]) & _hashMask;
  }
  return hash ^ (hash >> 15);
}

/// Calls [visit] with the line number, line start, key end and line end of
/// every non-blank line (`\r\n` endings tolerated).
void _forEachLine(
  Uint8List bytes,
  void Function(int lineNumber, int start, int keyEnd, int end) visit,
) {
  var lineNumber = 0;
  var start = 0;
  while (start < bytes.length) {
    var end = start;
    while (end < bytes.length && bytes[end] != 0x0a) {
      end++;
    }
    final next = end + 1;
    lineNumber++;
    if (end > start && bytes[end - 1] == 0x0d) {
      end--;
    }
    var keyEnd = start;
    while (keyEnd < end && !_isBlank(bytes[keyEnd])) {
      keyEnd++;
    }
    if (keyEnd > start) {
      visit(lineNumber, start, keyEnd, end);
    } else {
      for (var index = start; index < end; index++) {
        if (!_isBlank(bytes[index])) {
          throw FormatException('Lexicon line $lineNumber has no word.');
        }
      }
    }
    start = next;
  }
}

bool _isBlank(int byte) => byte == 0x20 || byte == 0x09;

/// UTF-16 units of the non-blank characters in `bytes[start, end)`.
int _countUnits(Uint8List bytes, int start, int end) {
  var units = 0;
  for (var index = start; index < end; index++) {
    final byte = bytes[index];
    if (_isBlank(byte) || (byte & 0xc0) == 0x80) {
      continue;
    }
    units += byte >= 0xf0 ? 2 : 1;
  }
  return units;
}

/// Decodes the UTF-8 phonemes in `bytes[start, end)` into [out] from
/// [cursor], skipping blanks. Returns the new cursor.
int _decodeValue(
  Uint8List bytes,
  int start,
  int end,
  Uint16List out,
  int cursor,
  Never Function() malformed,
) {
  var index = start;
  while (index < end) {
    final lead = bytes[index];
    if (_isBlank(lead)) {
      index++;
      continue;
    }
    int codePoint;
    int length;
    if (lead < 0x80) {
      codePoint = lead;
      length = 1;
    } else if (lead >= 0xc2 && lead <= 0xdf) {
      codePoint = lead & 0x1f;
      length = 2;
    } else if (lead >= 0xe0 && lead <= 0xef) {
      codePoint = lead & 0x0f;
      length = 3;
    } else if (lead >= 0xf0 && lead <= 0xf4) {
      codePoint = lead & 0x07;
      length = 4;
    } else {
      malformed();
    }
    if (index + length > end) {
      malformed();
    }
    for (var offset = 1; offset < length; offset++) {
      final continuation = bytes[index + offset];
      if ((continuation & 0xc0) != 0x80) {
        malformed();
      }
      codePoint = (codePoint << 6) | (continuation & 0x3f);
    }
    if (codePoint > 0xffff) {
      codePoint -= 0x10000;
      out[cursor++] = 0xd800 | (codePoint >> 10);
      out[cursor++] = 0xdc00 | (codePoint & 0x3ff);
    } else {
      out[cursor++] = codePoint;
    }
    index += length;
  }
  return cursor;
}
