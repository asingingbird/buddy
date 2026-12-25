import 'package:flutter/widgets.dart';

import 'flag_text_platform.dart';

/// Font family for country-flag emoji. Must be the PRIMARY family on a flag run
/// (not a `fontFamilyFallback`): the bundled Twemoji builds each flag via a GSUB
/// ligature over its own regional-indicator glyphs, which only fires when the
/// run is shaped in this font. As a fallback it never triggers, because the
/// system font already has (letter-shaped) regional-indicator glyphs — so flags
/// would degrade to "US" (notably on Linux, whose Noto Color Emoji omits flags).
const String flagFontFamily = 'TwemojiFlags';

/// Linux and Windows ship emoji fonts without flag glyphs (Linux's default
/// emoji font has none; Windows' Segoe UI Emoji renders flags as their 2-letter
/// region code, not a flag), so both need the bundled Twemoji flag font. macOS
/// and iOS (Apple Color Emoji) render flags natively and look better than
/// Twemoji, so the bundled font is applied on Linux + Windows only.
final bool _needsBundledFlagFont = needsBundledFlagFont;

bool _isRegionalIndicator(int rune) => rune >= 0x1F1E6 && rune <= 0x1F1FF;

/// Splits [text] into spans where every maximal run of regional-indicator
/// codepoints (flag emoji) is shaped in [flagFontFamily] and all other text
/// keeps [base] unchanged. The original characters are preserved in each span
/// (never substituted), so selection/copy still yields the real emoji.
///
/// On platforms whose system emoji font already renders flags (macOS/iOS),
/// this is a no-op returning a single [base]-styled span, so native flags show.
List<InlineSpan> buildFlagAwareSpans(String text, TextStyle base) {
  if (!_needsBundledFlagFont) return [TextSpan(text: text, style: base)];
  final runes = text.runes.toList();
  final spans = <InlineSpan>[];
  final buf = StringBuffer();
  var bufIsFlag = false;

  void flush() {
    if (buf.isEmpty) return;
    spans.add(
      TextSpan(
        text: buf.toString(),
        style: bufIsFlag ? base.copyWith(fontFamily: flagFontFamily) : base,
      ),
    );
    buf.clear();
  }

  for (final r in runes) {
    final isFlag = _isRegionalIndicator(r);
    if (buf.isNotEmpty && isFlag != bufIsFlag) flush();
    bufIsFlag = isFlag;
    buf.writeCharCode(r);
  }
  flush();
  return spans;
}
