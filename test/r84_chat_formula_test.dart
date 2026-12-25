import 'dart:math';

import 'package:buddy/ui/widgets/app_markdown.dart'
    show latexSyntaxPattern, markdownSearchText;
import 'package:buddy/ui/widgets/markdown_patch.dart';
import 'package:flutter_test/flutter_test.dart';

/// An inline formula's content in Chat's two patterns as they were.
const _oldContent = r'(?:\\.|[^\$])*?';
const _oldProtectedContent = r'(?:\\.|[^$])*?';

/// Chat's formula pattern as it was, as its Markdown parser builds it.
final _oldLatex = RegExp(
  r'(\$\$[\s\S]+?\$\$)|(\$(?![\s\d])(?:\\.|[^\$])*?(?<!\s)\$(?!\d))',
  multiLine: true,
);

/// What emphasis repairs left alone, as it was.
final _oldProtected = RegExp(
  r'(?<!`)(`+)(?!`)[^]*?(?<!`)\1(?!`)|'
  r'(?<!\\)\$\$[^]*?\$\$|(?<!\\)\$(?![\s\d])(?:\\.|[^$])*?(?<!\s)\$(?!\d)|'
  r'\\\([^]*?\\\)|\\\[[^]*?\\\]|'
  r'<(?:[A-Za-z][A-Za-z0-9+.-]*:[^<>\s]*|[^<>\s]+@[^<>\s]+)>|'
  r'(?:https?://|mailto:|www\.)[^\s<>*，。！？；、]+|\]\(|'
  r'^[ \t]{0,3}\[[^\]\n]+\]:[^\n]*|\\[*_]+',
  multiLine: true,
);

/// The content as it is now: a run of backslashes at a time.
const _newContent =
    r'(?:[^\$\\]|(?:\\\\)*\\\$|\\(?:\\\\)*(?=\$)|\\(?:\\\\)*(?![\\$])'
    r'|(?:\\\\)+(?!\\)|\\(?:\\\\)*\\\$)*?';
const _newProtectedContent =
    r'(?:[^$\\]|(?:\\\\)*\\\$|\\(?:\\\\)*(?=\$)|\\(?:\\\\)*(?![\\$])'
    r'|(?:\\\\)+(?!\\)|\\(?:\\\\)*\\\$)*?';

/// Why [old] and [now] differ at [at] in [text], or null when they match
/// alike there: the same span and groups, or no match.
String? _difference(RegExp old, RegExp now, String text, int at) {
  final a = old.matchAsPrefix(text, at);
  final b = now.matchAsPrefix(text, at);
  if (a == null && b == null) return null;
  if (a == null || b == null || a.end != b.end) {
    return '${_shown(text)} at $at: was ${a?.end}, is ${b?.end}';
  }
  for (var group = 0; group <= a.groupCount; group++) {
    if (a[group] != b[group]) {
      return '${_shown(text)} at $at: group $group was ${a[group]}, '
          'is ${b[group]}';
    }
  }
  return null;
}

String _shown(String text) => text
    .replaceAll('\\', r'\\')
    .replaceAll('\n', r'\n')
    .replaceAll('\r', r'\r')
    .replaceAll('\t', r'\t');

/// The differences of both pairs of patterns in [text]. Elsewhere than at a
/// "$" neither formula branch can start, and the other branches are the
/// same, so only a "$" can tell them apart; [everywhere] tries every
/// position anyway.
Iterable<String> _differences(String text, {bool everywhere = false}) sync* {
  for (var at = 0; at <= text.length; at++) {
    if (!everywhere && (at == text.length || text.codeUnitAt(at) != 0x24)) {
      continue;
    }
    final latex = _difference(_oldLatex, latexSyntaxPattern, text, at);
    if (latex != null) yield 'formula: $latex';
    final protected = _difference(
      _oldProtected,
      protectedSpanPattern,
      text,
      at,
    );
    if (protected != null) yield 'protected: $protected';
  }
}

/// "$env:Path" followed by [copies] Windows folders, each two "\\" runs.
String _envPath(int copies) =>
    r'Set $env:Path to ' + List.filled(copies, r'C:\\Tools\\bin;').join();

void main() {
  group('a "\$" with no formula after it, before many "\\\\"', () {
    test('only the formula content changed in either pattern', () {
      final latex = latexSyntaxPattern;
      expect(latex.pattern.split(_newContent), hasLength(2));
      expect(
        latex.pattern.replaceFirst(_newContent, _oldContent),
        _oldLatex.pattern,
      );
      expect(latex.isMultiLine, isTrue);
      expect(latex.isUnicode, isFalse);
      expect(latex.isCaseSensitive, isTrue);
      expect(latex.isDotAll, isFalse);
      final protected = protectedSpanPattern;
      expect(protected.pattern.split(_newProtectedContent), hasLength(2));
      expect(
        protected.pattern.replaceFirst(
          _newProtectedContent,
          _oldProtectedContent,
        ),
        _oldProtected.pattern,
      );
      expect(protected.isMultiLine, isTrue);
      expect(protected.isUnicode, isFalse);
      expect(protected.isCaseSensitive, isTrue);
      expect(protected.isDotAll, isFalse);
    });

    test('both patterns match as before: every string up to 8 characters '
        'of "\$", "\\", a, space, 1, a line break and "{"', () {
      const alphabet = [r'$', r'\', 'a', ' ', '1', '\n', '{'];
      final differences = <String>[];
      // Every string up to 5 characters, at every place.
      var strings = 0;
      void everywhere(String text) {
        strings++;
        differences.addAll(_differences(text, everywhere: true));
        if (text.length == 5) return;
        for (final char in alphabet) {
          everywhere(text + char);
        }
      }

      everywhere('');
      expect(strings, (pow(7, 6) - 1) ~/ 6);
      // Every string up to 8 characters, at each "$". A match there depends
      // on what follows the "$" and on the one character before it (neither
      // pattern looks further back), so each "$" after nothing or after each
      // character, followed by every string that fits, covers them all.
      var places = 0;
      for (final before in ['', ...alphabet]) {
        void follow(String text) {
          places++;
          for (final line in [
            _difference(_oldLatex, latexSyntaxPattern, text, before.length),
            _difference(
              _oldProtected,
              protectedSpanPattern,
              text,
              before.length,
            ),
          ]) {
            if (line != null) differences.add(line);
          }
          if (text.length == 8 || differences.length > 20) return;
          for (final char in alphabet) {
            follow(text + char);
          }
        }

        follow('$before\$');
      }
      expect(places, (pow(7, 8) - 1) ~/ 6 + 7 * ((pow(7, 7) - 1) ~/ 6));
      expect(differences, isEmpty);
    });

    test('both patterns match as before on random text', () {
      const alphabet = [
        r'$', r'$', r'$', r'\', r'\', r'\', r'\', 'a', 'x', ' ', ' ', '1', //
        '9', '\n', '\r', '\t', '{', '}', '^', '_', '*', '`', '(', ')', '[', //
        ']', '<', '>', '中', '\u2028', '\u00A0', '😀',
      ];
      final random = Random(84);
      final differences = <String>[];
      for (var i = 0; i < 40000 && differences.length < 20; i++) {
        final text = [
          for (var n = random.nextInt(28); n > 0; n--)
            alphabet[random.nextInt(alphabet.length)],
        ].join();
        differences.addAll(_differences(text, everywhere: true));
        // As emphasis repairs read them: one span after another.
        final was = [
          for (final m in _oldProtected.allMatches(text)) '${m.start}-${m.end}',
        ];
        final now = [
          for (final m in protectedSpanPattern.allMatches(text))
            '${m.start}-${m.end}',
        ];
        if ('$was' != '$now') differences.add('${_shown(text)}: $was, $now');
      }
      expect(differences, isEmpty);
    });

    test('Chat passes it at once: "\$env:Path" and ten folders, and 300,000 '
        'characters of such runs', () {
      // Before, eight folders took 10.9-21.8 s in the formula pattern and
      // ten 52 s; the copies grow so that a slow pattern fails before it
      // stalls. The bounds are far under those and far over the linear
      // passes (about 0.2 s for 300,000 characters idle), so a loaded
      // machine doesn't fail them (PLAT-30 line 3: 509 ms against 500 in a
      // full suite).
      for (final copies in [6, 8, 10, 300000 ~/ 14]) {
        final text = _envPath(copies);
        final at = text.indexOf(r'$');
        final clock = Stopwatch()..start();
        expect(latexSyntaxPattern.matchAsPrefix(text, at), isNull);
        expect(protectedSpanPattern.firstMatch(text), isNull);
        expect(patchMarkdown(text), text);
        expect(clock.elapsed, lessThan(_bound(text)), reason: '$copies copies');
        if (copies > 10) continue;
        clock.reset();
        // Drawn as text, its escapes resolved.
        expect(
          markdownSearchText(text).runs.join(),
          text.replaceAll(r'\\', r'\'),
        );
        expect(
          clock.elapsed,
          lessThan(_bound(text)),
          reason: '$copies copies, drawn',
        );
      }
      // Runs of one to four, each "$" after them escaped or kept from
      // closing by the digit after it.
      for (final copies in [2, 3, 4, 300000 ~/ 24]) {
        final text =
            r'Pay $x ' +
            List.filled(copies, r'\\\$1 \$2 \\\\$3 \\ \\\ ').join();
        final clock = Stopwatch()..start();
        expect(latexSyntaxPattern.matchAsPrefix(text, 4), isNull);
        expect(protectedSpanPattern.firstMatch(text), isNull);
        expect(clock.elapsed, lessThan(_bound(text)), reason: '$copies copies');
      }
    });
  });
}

/// How long a pass over [text] may take: 2 s for a short text, whose slow
/// pattern took seconds to minutes, and 5 s for one of 300,000 characters,
/// which a linear pass reads in about 0.2 s and a pattern slower than
/// linear in minutes. Generous, so load alone never fails it.
Duration _bound(String text) => Duration(seconds: text.length > 100000 ? 5 : 2);
