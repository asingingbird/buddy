import 'dart:io' show Platform;

import 'package:buddy/ui/text/flag_text.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const base = TextStyle(fontSize: 14);
  // The bundled flag font is applied on Linux only; elsewhere the system emoji
  // font renders flags, so buildFlagAwareSpans is a no-op passthrough.
  final linux = Platform.isLinux;

  List<TextSpan> spansOf(String s) =>
      buildFlagAwareSpans(s, base).cast<TextSpan>();

  test('original characters are always preserved (copy/selection)', () {
    for (final s in [
      'I live in the 🇺🇸 now',
      '🇺🇸🇬🇧 pair',
      'plain',
      'A 🇺 B',
    ]) {
      expect(spansOf(s).map((e) => e.text).join(), s);
    }
  });

  test('no-flag text is a single base-styled span on every platform', () {
    final spans = spansOf('plain text');
    expect(spans.length, 1);
    expect(spans.single.style?.fontFamily, isNull);
  });

  test('a mid-sentence flag uses the flag font on Linux, plain elsewhere', () {
    final spans = spansOf('I live in the 🇺🇸 now');
    final flagSpans = spans
        .where((s) => s.style?.fontFamily == flagFontFamily)
        .toList();
    if (linux) {
      expect(flagSpans.length, 1);
      expect(flagSpans.single.text, '🇺🇸');
    } else {
      expect(
        flagSpans,
        isEmpty,
        reason: 'macOS/Windows render flags natively — no bundled font',
      );
      expect(spans.length, 1);
    }
  });

  test('adjacent flags form one contiguous flag run (Linux)', () {
    if (!linux) return; // behavior is platform-gated; asserted above
    final spans = spansOf('🇺🇸🇬🇧 pair');
    final flag = spans.firstWhere((s) => s.style?.fontFamily == flagFontFamily);
    expect(flag.text, '🇺🇸🇬🇧');
  });
}
