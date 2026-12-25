/// Shape 2: a **record literal whose destructured label is rendered** —
/// `const options = [('en', 'English')]` with
/// `for (final (id, label) in options) Text(label)`.
///
/// Neither half of the tuple is an argument to anything, so no argument-position
/// scan can see either; the label reaches the screen through a pattern, one
/// statement later. That is exactly how the Call language picker shipped
/// `('zh', '中文 (Chinese)')`.
///
/// Judged per element INDEX: the position the pattern binds to a name that
/// renders is copy, and the id half of the same tuple is left alone.
library;

import 'dart_literal_scan.dart' show ScanResult, scanSource;
import 'dart_token_spans.dart' show endOfString;
import 'ui_copy_scanner.dart' show ScannedLiteral, UiCopyRule;
import 'ui_copy_shape_support.dart';

/// `for (final (id, label) in options)` — the pattern's names and the collection.
final _destructuringForIn = RegExp(
  r'for\s*\(\s*(?:final|var|const)?\s*\(([^)]*)\)\s+in\s+([\w$]+)',
);

/// Record-literal elements whose destructured name reaches a rendering position.
Iterable<ScannedLiteral> recordLabelHits(
  String source,
  UiCopyRule rule, [
  ScanResult? scan,
]) {
  final result = scan ?? scanSource(source);
  final out = <ScannedLiteral>[];
  for (final m in _destructuringForIn.allMatches(source)) {
    final names = RegExp(
      r'[\w$]+',
    ).allMatches(m.group(1)!).map((x) => x.group(0)!).toList();
    final rendered = <int>{
      for (var k = 0; k < names.length; k++)
        if (rendersBetween(names[k], rule, result)) k,
    };
    if (rendered.isEmpty) continue;
    final span = _initializerOf(source, m.group(2)!);
    if (span == null) continue;
    for (final (index, offset, text) in _recordLiterals(
      source,
      span.$1,
      span.$2,
    )) {
      if (!rendered.contains(index)) continue;
      // Reported at the position the destructured name reaches — which is what
      // makes the element a leak rather than data.
      out.add(
        ScannedLiteral(
          text: text,
          offset: offset,
          callee: 'Text',
          argName: null,
          positional: 0,
          matchedAgainst: false,
        ),
      );
    }
  }
  return out;
}

/// The span of `<name> = …` up to the statement's `;`.
(int, int)? _initializerOf(String source, String name) {
  final decl = RegExp('[\\w\$>\\]]\\s+$name\\s*=').firstMatch(source);
  if (decl == null) return null;
  final end = source.indexOf(';', decl.end);
  return (decl.end, end == -1 ? source.length : end);
}

/// Every quoted literal inside a record literal between [from] and [to], as
/// `(element index, offset, text)`: double quotes too, as the scanner reads
/// them (XC-72 line 6).
List<(int, int, String)> _recordLiterals(String source, int from, int to) {
  final out = <(int, int, String)>[];
  var i = from;
  while (i < to) {
    if (source[i] != '(') {
      i++;
      continue;
    }
    final span = spanOf(source, i, '(', ')');
    if (span == null) break;
    var index = 0;
    var depth = 0;
    var j = span.$1 + 1;
    while (j < span.$2) {
      final c = source[j];
      if ('([{'.contains(c)) {
        depth++;
      } else if (')]}'.contains(c)) {
        depth--;
      } else if (c == ',' && depth == 0) {
        index++;
      } else if ((c == "'" || c == '"') && depth == 0) {
        final end = endOfString(source, j + 1, c, raw: false);
        out.add((index, j, source.substring(j + 1, end)));
        j = end;
      }
      j++;
    }
    i = span.$2 + 1;
  }
  return out;
}
