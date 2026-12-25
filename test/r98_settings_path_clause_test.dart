import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/settings_paths.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/real_fonts.dart';

/// The owner's XC723-320 C (2026-11-29), B's lines: where moving a Settings
/// path down would leave one English word alone above it (“in” over
/// “Settings → MCP servers.” at 320 px) and that line can't hold the word
/// with the path, the words of its clause go down together to a line of
/// their own (“Add it in”), where that line holds them and leaves no word
/// alone above them; else the word stays alone and the path whole, as
/// before. A general change to the path rule, for every notice and pop-up.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadRealFonts);

  final style = realFontStyle(14);

  /// [text] as fitted and drawn [width] wide: its lines, read as written.
  List<String> drawnLines(String text, double width) {
    final drawn = fitSettingsPaths(
      text,
      width: width,
      style: style,
      span: (t, _) => TextSpan(text: t, style: style),
      textScaler: TextScaler.noScaling,
      textDirection: TextDirection.ltr,
      locale: const Locale('en'),
    ).text;
    return _lines(drawn, width, style);
  }

  bool lone(String line) => RegExp(r'^[A-Za-z]+[,.;:]?$').hasMatch(line);

  final l = lookupAppLocalizations(const Locale('en'));
  final notice = l.mcpServerNeedsKeyNotice('GitHub');
  const path = 'Settings → MCP servers.';

  test('the locked server\'s pop-up text: no word stands alone above its '
      'path at any width, “Add it in” going down together', () {
    expect(
      notice,
      'GitHub needs a key before it can be turned on. '
      'Add it in Settings → MCP servers.',
    );
    final moved = <double>[];
    final alone = <String>[];
    for (var width = 160.0; width <= 600; width += 1) {
      final lines = drawnLines(notice, width);
      final at = lines.indexWhere((line) => line.endsWith(path));
      expect(at, isNonNegative, reason: 'path whole at $width: $lines');
      // Every word drawn whole, in order.
      expect(
        lines.join(' ').split(' '),
        notice.split(' '),
        reason: '$width: $lines',
      );
      for (var i = 1; i < lines.length; i++) {
        if (lone(lines[i])) alone.add('$width: $lines');
      }
      if (at > 0 && lines[at - 1] == 'Add it in') moved.add(width);
    }
    expect(alone, isEmpty);
    expect(moved, isNotEmpty, reason: 'some width moves the clause down');
  });

  /// Over [widths], [text]'s lines: each word drawn whole and in order,
  /// and the path whole; how many widths leave [word] alone above it.
  int aloneAbovePath(String text, String word, Iterable<double> widths) {
    var alone = 0;
    for (final width in widths) {
      final lines = drawnLines(text, width);
      final at = lines.indexWhere((line) => line.endsWith(path));
      expect(at, isNonNegative, reason: 'path whole at $width: $lines');
      expect(
        lines.join(' ').split(' '),
        text.split(' '),
        reason: 'no word broken at $width: $lines',
      );
      if (at > 0 && lines[at - 1] == word) alone++;
    }
    return alone;
  }

  Iterable<double> from(double lo, double hi) sync* {
    for (var width = lo; width <= hi; width += 1) {
      yield width;
    }
  }

  test('a clause a line can\'t hold stays as written: the word alone, the '
      'path whole, no word broken', () {
    const text =
        'Buddy could not use this server until you add a key in '
        'Settings → MCP servers.';
    expect(
      aloneAbovePath(text, 'in', from(156, 420)),
      isPositive,
      reason: 'the word stays alone',
    );
  });

  test('a clause whose move would leave another word alone stays as '
      'written', () {
    const text =
        'Check the key for authentication. Add one in '
        'Settings → MCP servers.';
    expect(
      aloneAbovePath(text, 'in', from(156, 420)),
      isPositive,
      reason: 'the word stays alone',
    );
    for (final width in from(156, 420)) {
      final lines = drawnLines(text, width);
      expect(lines, isNot(contains('authentication.')), reason: '$width');
    }
  });

  test('a word between two paths goes down with the second as before, '
      'where that line holds both', () {
    const text =
        'Turn it on in Settings → Voice & speech or Settings → '
        'General.';
    final tied = TextPainter(
      text: TextSpan(text: 'or Settings → General.', style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    final both = tied.width;
    tied.dispose();
    var alone = 0;
    for (var width = 100.0; width <= 600; width += 1) {
      final lines = drawnLines(text, width);
      expect(
        lines.join(' ').split(' '),
        text.split(' '),
        reason: '$width: $lines',
      );
      if (lines.contains('or')) {
        alone++;
        expect(width, lessThan(both), reason: '$width: $lines');
      }
    }
    expect(alone, isPositive);
  });
}

/// [drawn]'s lines as laid out [width] wide, its joiners dropped and its
/// no-break spaces read as spaces.
List<String> _lines(String drawn, double width, TextStyle style) {
  final painter = TextPainter(
    text: TextSpan(text: drawn, style: style),
    textDirection: TextDirection.ltr,
    locale: const Locale('en'),
  )..layout(maxWidth: width);
  final lines = <String>[];
  for (var start = 0; start < drawn.length;) {
    final line = painter.getLineBoundary(TextPosition(offset: start));
    final end = line.end > start ? line.end : start + 1;
    lines.add(
      drawn
          .substring(start, end)
          .replaceAll(RegExp('[\u200b\u2060]'), '')
          .replaceAll('\u00a0', ' ')
          .trim(),
    );
    start = end;
  }
  painter.dispose();
  return [
    for (final line in lines)
      if (line.isNotEmpty) line,
  ];
}
