import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/real_fonts.dart';

/// The tests' Chinese font is a subset (test/fonts/), and a character it lacks
/// is drawn, alone, as Roboto's 0.44 em box: a Chinese label made of such
/// characters would be measured narrower than a phone draws it. Every Chinese
/// character the app and its tests use is in the subset.
void main() {
  setUpAll(loadRealFonts);

  /// Chinese, kana, Hangul, CJK punctuation and full-width forms.
  bool isCjk(int rune) =>
      (rune >= 0x2E80 && rune <= 0x9FFF) ||
      (rune >= 0xAC00 && rune <= 0xD7AF) ||
      (rune >= 0xF900 && rune <= 0xFAFF) ||
      (rune >= 0xFE30 && rune <= 0xFE4F) ||
      (rune >= 0xFF00 && rune <= 0xFFEF) ||
      (rune >= 0x20000 && rune <= 0x3FFFF);

  test('the test font has every Chinese character in lib, test and assets', () {
    final runes = <int>{};
    for (final top in ['lib', 'test', 'assets']) {
      for (final file in Directory(top).listSync(recursive: true)) {
        if (file is! File ||
            !(file.path.endsWith('.dart') ||
                file.path.endsWith('.arb') ||
                file.path.endsWith('.json'))) {
          continue;
        }
        runes.addAll(file.readAsStringSync().runes.where(isCjk));
      }
    }
    expect(runes, isNotEmpty);

    double width(String text) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: realFontStyle(40)),
        textDirection: TextDirection.ltr,
      )..layout();
      final width = painter.width;
      painter.dispose();
      return width;
    }

    // A private-use character neither font has: Roboto's missing-glyph box.
    final box = width('\u{E000}');
    expect(box, lessThan(30));
    final missing = [
      for (final rune in runes)
        if ((width(String.fromCharCode(rune)) - box).abs() < 0.01)
          'U+${rune.toRadixString(16).toUpperCase()} '
              '${String.fromCharCode(rune)}',
    ];
    expect(
      missing,
      isEmpty,
      reason: 'not in $cjkTestFont: run python3 tool/dev/make_test_cjk_font.py',
    );
  });

  // On Linux the theme's fallback puts the desktop's Latin fonts ahead of the
  // Chinese ones; with none loaded under those names, the letters the test
  // font has (一 二 十 是 文 三 本) were drawn in it, a 1 em square on a
  // 1 em line.
  test('a Linux window draws Chinese as a phone does, and Latin in Roboto', () {
    Size size(String text, TargetPlatform platform) {
      debugDefaultTargetPlatformOverride = platform;
      try {
        final painter = TextPainter(
          text: TextSpan(text: text, style: realFontStyle(40)),
          textDirection: TextDirection.ltr,
        )..layout();
        final size = painter.size;
        painter.dispose();
        return size;
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    }

    for (final text in ['一', '二', '十', '是', '文', '三', '本', '关', '闭']) {
      expect(
        size(text, TargetPlatform.linux),
        size(text, TargetPlatform.android),
        reason: text,
      );
    }
    expect(size('一', TargetPlatform.android).height, greaterThan(50));
    expect(
      size('Buddy', TargetPlatform.linux),
      size('Buddy', TargetPlatform.android),
    );
  });
}
