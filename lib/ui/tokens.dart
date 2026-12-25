import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';

import '../services/settings/ui_font_size_provider.dart';

abstract final class AppSpacing {
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 16;
  static const double lg = 24;
  static const double xl = 32;

  /// Global gap between a message/prompt bubble and its action buttons
  /// (Copy / Retry / Insert), used across chat and draw.
  static const double actionGap = 2;

  /// Chat, Draw, Call and Workshop share a roomy panel, while leaving a
  /// visible 64-pixel strip outside it for tap-to-dismiss on narrow screens.
  static double historyDrawerWidth(double viewportWidth) =>
      (viewportWidth - 64).clamp(0.0, 420.0);
}

abstract final class AppRadius {
  static const double xs = 8;
  static const double sm = 10; // Controls/fields 10-12
  static const double md = 16; // Cards 16-18
  static const double lg = 24; // Large modules/sheets 20-28
  static const double xl = 28; // Composer soft capsule
  static const double xxl = 32;
  static const double pill = 999;
}

/// The painted hover/press circle of an icon button: just enough to hold its
/// 24 px icon with 4 px around it. The tap target stays 48 px. A Stop that
/// replaces an icon button paints at this size too (`kGlyphStopDiameter`).
const double kIconButtonHighlight = 32;

class AppColors {
  static const _canvasLight = Color(0xFFFFFFFF);
  static const _canvasDark = Color(0xFF000000);
  static const _surfaceLight = Color(0xFFF5F5F7);
  static const _surfaceDark = Color(0xFF1C1C1E);
  static const _surfaceSecondaryDark = Color(0xFF2C2C2E);
  static const _inkLight = Color(0xFF1D1D1F);
  static const _secondaryLight = Color(0xFF6E6E73);
  static const _secondaryDark = Color(0xFF98989D);
  static const _hairlineLight = Color(0xFFD2D2D7);
  static const _hairlineDark = Color(0xFF38383A);
  static const _accentDark = Color(0xFF0A84FF);
  static const _errorLight = Color(0xFFC62828);
  static const _errorDark = Color(0xFFFF6961);
  static const _accentTextLight = Color(0xFF005A9E);
  static const _accentTextDark = Color(0xFF8ECBFF);
  static const _optionTextLight = Color(0xFF59595E);
  static const _optionTextDark = Color(0xFFB0B0B5);

  static Color canvas(Brightness b) =>
      b == Brightness.light ? _canvasLight : _canvasDark;
  static Color surface(Brightness b) =>
      b == Brightness.light ? _surfaceLight : _surfaceDark;
  static Color surfaceSecondary(Brightness b) =>
      b == Brightness.light ? _canvasLight : _surfaceSecondaryDark;
  static Color ink(Brightness b) =>
      b == Brightness.light ? _inkLight : _surfaceLight;
  static Color secondaryText(Brightness b) =>
      b == Brightness.light ? _secondaryLight : _secondaryDark;
  static Color hairline(Brightness b) =>
      b == Brightness.light ? _hairlineLight : _hairlineDark;
  static Color accent(Brightness b) =>
      b == Brightness.light ? seed : _accentDark;

  /// Accessible ink for accent actions and selected menu labels; not a fill.
  static Color accentText(Brightness b) =>
      b == Brightness.light ? _accentTextLight : _accentTextDark;

  /// Secondary labels on raised grey surfaces: Draw's unselected options,
  /// Web access's empty None/Off badges and the agent editor's size note.
  static Color optionText(Brightness b) =>
      b == Brightness.light ? _optionTextLight : _optionTextDark;

  // The shared accent and error fills pair with these opaque foregrounds.
  static Color filledForeground(Brightness b) =>
      b == Brightness.light ? _canvasLight : _canvasDark;

  // Error text must be readable on pages and raised panels, not just icons.
  static Color error(Brightness b) =>
      b == Brightness.light ? _errorLight : _errorDark;

  static const Color systemGreen = Color(0xFF34C759);
  static const Color systemOrange = Color(0xFFFF9F0A);
  static const Color systemRed = Color(0xFFFF3B30);

  static const Color seed = Color(0xFF0071E3);
}

extension BrightnessAppColors on BuildContext {
  Brightness get _b => Theme.of(this).brightness;

  Color get appCanvas => AppColors.canvas(_b);
  Color get appSurface => AppColors.surface(_b);
  Color get appSurfaceSecondary => AppColors.surfaceSecondary(_b);
  Color get appInk => AppColors.ink(_b);
  Color get appSecondaryText => AppColors.secondaryText(_b);
  Color get appHairline => AppColors.hairline(_b);
  Color get appAccent => AppColors.accent(_b);
  Color get appAccentText => AppColors.accentText(_b);
  Color get appOptionText => AppColors.optionText(_b);
}

/// The WCAG contrast ratio of two opaque colours, from 1 to 21.
double contrastRatio(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  return ((la > lb ? la : lb) + 0.05) / ((la > lb ? lb : la) + 0.05);
}

/// A Delete's red on [background]: the theme's error colour where it reads
/// 4.5:1 there; else that red moved toward the theme's ink in 5% steps
/// until it does, a slightly darker red on the open history row's light
/// highlight (owner, 2026-11-19, MENU-2 A note and its answers).
Color deleteRedOn(ThemeData theme, Color background) {
  final red = theme.colorScheme.error;
  if (contrastRatio(red, background) >= 4.5) return red;
  for (var step = 1; step <= 20; step++) {
    final moved = Color.lerp(red, theme.colorScheme.onSurface, step / 20)!;
    if (contrastRatio(moved, background) >= 4.5) return moved;
  }
  return theme.colorScheme.onSurface;
}

/// Named text roles, sized from the user's UI font setting.
///
/// These once carried their own fixed sizes --- 22, 17, 14, 12 --- which made
/// them a second type scale running alongside the theme's. Text built from
/// them ignored the font size setting entirely, so a screen using
/// [AppTypography] stayed put while the screen beside it grew, which is the
/// inconsistency the setting was supposed to remove.
///
/// Each role now derives its size from `bodyMedium`, which the theme sets to
/// the user's chosen size exactly. The multipliers preserve the proportions
/// these roles were drawn at, so a heading still reads as a heading and an
/// annotation still sits below the text it annotates --- the whole scale just
/// moves together now.
abstract final class AppTypography {
  /// The system Chinese fonts, tried after the user's fonts (`AppFont`) for
  /// the letters those lack: one of them is on each platform.
  static const cjkFallback = <String>[
    'PingFang SC',
    'Heiti SC',
    'Microsoft YaHei',
    'Noto Sans CJK SC',
    'Noto Sans SC',
    'WenQuanYi Micro Hei',
  ];

  /// A Linux desktop's Latin fonts, tried ahead of [cjkFallback] there
  /// ([systemFallback]): Noto Sans, then Flutter's own Linux list. Roboto,
  /// the family Flutter names first on Linux, is rarely installed, so
  /// without these the Chinese font drew Buddy's English, and in its
  /// Simplified Chinese face ’ “ ” are full-width: "Buddy’ s" (owner,
  /// 2026-11-23, A). Chinese then draws “ ” narrow, as Buddy does on every
  /// other platform, whose Latin font comes first.
  static const linuxLatinFallback = <String>[
    'Noto Sans',
    'Ubuntu',
    'Cantarell',
    'DejaVu Sans',
    'Liberation Sans',
    'Arial',
  ];

  /// The fonts tried after the theme's family for the letters it lacks:
  /// [cjkFallback], behind [linuxLatinFallback] on Linux.
  static List<String> get systemFallback => [
    if (defaultTargetPlatform == TargetPlatform.linux) ...linuxLatinFallback,
    ...cjkFallback,
  ];

  /// Japanese font fallback list prioritizing native Japanese typefaces
  /// over Simplified Chinese glyph forms for characters like 直, 骨, 角.
  static const japaneseFallback = <String>[
    'Hiragino Sans',
    'Hiragino Kaku Gothic ProN',
    'Yu Gothic',
    'Meiryo',
    'Noto Sans CJK JP',
    'Noto Sans JP',
    ...cjkFallback,
  ];

  /// [base] for Japanese text: in Japanese, with the Japanese fonts as its
  /// family list. The family must be named, not only the fallback: a style
  /// merged over the theme's (a DefaultTextStyle, SelectableText) keeps the
  /// theme's family in front, so a chosen font with Chinese letters
  /// (Settings → General → Font) would draw Japanese in Chinese letter
  /// forms. Every Japanese run takes it: Markdown's, Japanese translations,
  /// and a Japanese dictionary entry's headword, senses, examples and
  /// phrases (not its labels).
  static TextStyle japanese([TextStyle base = const TextStyle()]) =>
      base.copyWith(
        locale: const Locale('ja', 'JP'),
        fontFamily: japaneseFallback.first,
        fontFamilyFallback: japaneseFallback,
      );

  /// Detects whether [text] contains Japanese kana characters.
  static bool isJapaneseText(String text) {
    for (final r in text.runes) {
      if ((r >= 0x3041 && r <= 0x3096) || (r >= 0x30a1 && r <= 0x30fa)) {
        return true;
      }
    }
    return false;
  }

  /// The user's UI font size, as the theme resolved it.
  ///
  /// Falls back to the theme's own default rather than a literal, so there is
  /// no second place for the number to drift.
  static double _base(BuildContext context) =>
      Theme.of(context).textTheme.bodyMedium?.fontSize ??
      UiTextSizeNotifier.defaultSize;

  /// The theme's font and its fallback list (`AppFont`): a role that named
  /// its own family or fallback would drop the font chosen in Settings.
  static String? _family(BuildContext context) =>
      Theme.of(context).textTheme.bodyMedium?.fontFamily;
  static List<String> _fallback(BuildContext context) =>
      Theme.of(context).textTheme.bodyMedium?.fontFamilyFallback ??
      systemFallback;

  /// The UI font size multiplied by [factor].
  ///
  /// For text that has no matching role but must still follow the setting ---
  /// a screen's own annotation, a badge, a caption. Prefer a named role above,
  /// or a `textTheme` style, where one fits; this exists so that "slightly
  /// smaller than the body text" can be written without reaching for a
  /// literal, which is how the sizes drifted apart in the first place.
  static double scaled(BuildContext context, double factor) =>
      _base(context) * factor;

  /// Fixed size for a graphic rendered as text, such as a flag emoji icon.
  /// Actual readable text, including display numerals, uses [scaled].
  static double fixedDisplay(double size) => size;

  static TextStyle sectionTitle(BuildContext context) => TextStyle(
    fontSize: _base(context) * 1.4,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.3,
    color: context.appInk,
    fontFamily: _family(context),
    fontFamilyFallback: _fallback(context),
  );

  static TextStyle cardTitle(BuildContext context) => TextStyle(
    fontSize: _base(context) * 1.1,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.2,
    color: context.appInk,
    fontFamily: _family(context),
    fontFamilyFallback: _fallback(context),
  );

  static TextStyle body(BuildContext context) => TextStyle(
    fontSize: _base(context) * 1.1,
    fontWeight: FontWeight.w400,
    height: 1.4,
    color: context.appInk,
    fontFamily: _family(context),
    fontFamilyFallback: _fallback(context),
  );

  static TextStyle controlLabel(BuildContext context) => TextStyle(
    fontSize: _base(context),
    fontWeight: FontWeight.w400,
    color: context.appInk,
    fontFamily: _family(context),
    fontFamilyFallback: _fallback(context),
  );

  static TextStyle micro(BuildContext context) => TextStyle(
    fontSize: _base(context) * 0.9,
    fontWeight: FontWeight.w400,
    color: context.appSecondaryText,
    fontFamily: _family(context),
    fontFamilyFallback: _fallback(context),
  );

  /// Phonetic (IPA) text. The default UI font renders IPA glyphs (ˈ ə ɪ ʃ ː …)
  /// from inconsistent fallbacks, so some chars look oversized/misaligned. This
  /// fallback chain prefers fonts with complete, metrically-uniform IPA
  /// coverage (shipped on most Linux/macOS/Windows systems); it degrades to the
  /// platform default if none are present.
  static TextStyle ipa(BuildContext context) => TextStyle(
    fontSize: _base(context) * 1.15,
    fontWeight: FontWeight.w400,
    color: context.appSecondaryText,
    fontFamilyFallback: const [
      'Charis SIL',
      'Doulos SIL',
      'Gentium Plus',
      'DejaVu Sans',
      'Segoe UI',
      'Arial Unicode MS',
    ],
  );
}
