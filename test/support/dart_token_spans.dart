/// Token-span helpers for [scanLiterals]: given a position in Dart source, where
/// does this token end, and what follows it?
///
/// Split out from the walker because they are pure span arithmetic with no
/// knowledge of call frames or arguments — and because getting them wrong
/// desyncs the walker silently, so they are worth reading (and testing) on their
/// own. The gate's lexer self-test drives each of them through the shapes `lib/`
/// actually contains.
library;

/// Whether the token right after a literal makes it an operand of a test rather
/// than a value: `'zh' == lang` and the `'zh' =>` arm of a switch, where the
/// literal is the PATTERN matched, not the result rendered.
bool comparedAfter(String source, int from) {
  var i = from;
  while (i < source.length && _space.hasMatch(source[i])) {
    i++;
  }
  return source.startsWith('==', i) ||
      source.startsWith('!=', i) ||
      source.startsWith('=>', i);
}

final _space = RegExp(r'\s');

/// Index just past the `*/` closing the block comment starting at [at].
///
/// Block comments NEST in Dart, so this counts depth rather than searching for
/// the first `*/` — `/* a /* b */ c */` is one comment, and stopping at the inner
/// close would feed `c */` back to the walker as code.
int endOfBlockComment(String source, int at) {
  var depth = 1;
  var i = at + 2;
  while (i < source.length && depth > 0) {
    if (source.startsWith('/*', i)) {
      depth++;
      i += 2;
    } else if (source.startsWith('*/', i)) {
      depth--;
      i += 2;
    } else {
      i++;
    }
  }
  return i;
}

/// Index of the closing quote of a string whose body starts at [from], where
/// [open] is the opening delimiter (`'`, `"`, or a triple of either).
int endOfString(String source, int from, String open, {required bool raw}) {
  var i = from;
  while (i < source.length) {
    if (source.startsWith(open, i)) return i;
    final c = source[i];
    if (!raw && c == r'\') {
      i += 2;
      continue;
    }
    // `${…}` can contain strings and braces of its own, so it is matched by
    // depth with nested strings skipped — otherwise a `}` inside a nested
    // literal would end the interpolation early and desync everything after.
    if (!raw && c == r'$' && i + 1 < source.length && source[i + 1] == '{') {
      i = _endOfInterpolation(source, i + 2);
      continue;
    }
    i++;
  }
  return source.length;
}

/// Index just past the `}` closing a `${…}` whose body starts at [from].
int _endOfInterpolation(String source, int from) {
  var depth = 1;
  var i = from;
  while (i < source.length && depth > 0) {
    final c = source[i];
    if (c == '{') {
      depth++;
      i++;
    } else if (c == '}') {
      depth--;
      i++;
    } else if (c == "'" || c == '"') {
      final inner = source.startsWith(c * 3, i) ? c * 3 : c;
      i =
          endOfString(source, i + inner.length, inner, raw: false) +
          inner.length;
    } else {
      i++;
    }
  }
  return i;
}

/// Index just past the `>` closing a type-argument list starting at [at], or -1
/// when the `<` is a comparison rather than a generic.
int endOfTypeArgs(String source, int at) {
  var depth = 0;
  var i = at;
  while (i < source.length) {
    final c = source[i];
    if (c == '<') {
      depth++;
    } else if (c == '>') {
      depth--;
      if (depth == 0) return i + 1;
    } else if (!_typeArgChar.hasMatch(c)) {
      return -1;
    }
    i++;
  }
  return -1;
}

final _typeArgChar = RegExp(r'[A-Za-z0-9_$?., \n]');
