import 'package:flutter_highlight/themes/github.dart';
import 'package:flutter_highlight/themes/monokai-sublime.dart';
import 'package:material_ui/material_ui.dart';

/// Weather scenes are content, not app chrome: their hues distinguish daylight,
/// night and precipitation even when the app changes theme. Every scene owns
/// its opaque text ink, rather than assuming white over a pale sky. Endpoints
/// are component-wise ordered, so their minimum text contrast also bounds the
/// interpolated gradient. The lowest endpoint contrast is 4.81:1 (cloudy);
/// pale scenes use black ink, while night and rain use white. None of these
/// labels may reduce ink opacity.
class WeatherScenePalette {
  const WeatherScenePalette._(this.gradient, this.foreground);

  final List<Color> gradient;
  final Color foreground;

  // Daylight scenes use black ink; even their darker endpoints exceed 4.5:1.
  static const clearDay = WeatherScenePalette._([
    Color(0xFF4A90D9),
    Color(0xFF87CEEB),
  ], Color(0xFF000000));
  static const partlyCloudyDay = WeatherScenePalette._([
    Color(0xFF5B8FC7),
    Color(0xFF9DB9D4),
  ], Color(0xFF000000));
  static const cloudy = WeatherScenePalette._([
    Color(0xFF6E7A8A),
    Color(0xFF9AA5B1),
  ], Color(0xFF000000));
  static const fog = WeatherScenePalette._([
    Color(0xFF7A8288),
    Color(0xFFAAB2B8),
  ], Color(0xFF000000));
  static const wind = WeatherScenePalette._([
    Color(0xFF5C8583),
    Color(0xFF88B0AE),
  ], Color(0xFF000000));
  static const snow = WeatherScenePalette._([
    Color(0xFF8FA9C4),
    Color(0xFFD3E2F0),
  ], Color(0xFF000000));
  static const sleet = WeatherScenePalette._([
    Color(0xFF6E8299),
    Color(0xFFAAC0D4),
  ], Color(0xFF000000));
  static const hail = WeatherScenePalette._([
    Color(0xFF718598),
    Color(0xFF7E93A6),
  ], Color(0xFF000000));
  static const unknown = WeatherScenePalette._([
    Color(0xFF6A8294),
    Color(0xFF7E96A8),
  ], Color(0xFF000000));

  // Night/rain scenes retain white ink and cap the light endpoint's luminance.
  static const clearNight = WeatherScenePalette._([
    Color(0xFF1A1A40),
    Color(0xFF2C3E70),
  ], Color(0xFFFFFFFF));
  static const partlyCloudyNight = WeatherScenePalette._([
    Color(0xFF232544),
    Color(0xFF3C4A6B),
  ], Color(0xFFFFFFFF));
  static const drizzle = WeatherScenePalette._([
    Color(0xFF556B7D),
    Color(0xFF5A7386),
  ], Color(0xFFFFFFFF));
  static const rain = WeatherScenePalette._([
    Color(0xFF3E5566),
    Color(0xFF567487),
  ], Color(0xFFFFFFFF));
  static const thunderstorm = WeatherScenePalette._([
    Color(0xFF2B2340),
    Color(0xFF4A3B63),
  ], Color(0xFFFFFFFF));
}

/// AQI band hues carry the established green/yellow/orange/red/purple/maroon
/// pollution scale, not an app success/error state. These are text inks, so the
/// light variants are deliberately darker than the corresponding chart hues.
/// One ink per band, in order: both AQI scales (US and European) have six
/// bands, and a reading takes its own scale's band's ink, so its colour
/// agrees with the band named beside it (owner, 2026-11-30, TOOLS-54.5 A).
abstract final class AqiReadingPalette {
  static const _lightBands = [
    Color(0xFF196F35),
    Color(0xFF806500),
    Color(0xFF9C4900),
    Color(0xFFB6251C),
    Color(0xFF853AB2),
    Color(0xFF8B0000),
  ];
  static const _darkBands = [
    Color(0xFF61D781),
    Color(0xFFFFD84D),
    Color(0xFFFFAF5C),
    Color(0xFFFF8178),
    Color(0xFFCE91EE),
    Color(0xFFEC8DA0),
  ];

  /// The ink of [band], 0 (the cleanest air) to 5, as `aqiBandStep` counts a
  /// reading's band on its own scale.
  static Color bandInk(int band, Brightness brightness) {
    final bands = brightness == Brightness.dark ? _darkBands : _lightBands;
    return bands[band.clamp(0, bands.length - 1)];
  }
}

/// Green denotes a rising exchange rate, not an available setting or a success
/// notice. Falling rates retain the theme's red ink; chart axes use the scheme.
abstract final class RateTrendPalette {
  static const _risingLight = Color(0xFF16803D);
  static const _risingDark = Color(0xFF61D781);

  static Color rising(Brightness brightness) =>
      brightness == Brightness.dark ? _risingDark : _risingLight;
}

/// Instruction/skill diffs use conventional addition/removal tints to encode
/// content changes. The explicit +/- prefixes keep colour from being the only
/// signal; unchanged context and text retain the surrounding theme.
abstract final class DiffHighlightPalette {
  static const _addedLight = Color(0x2616803D);
  static const _addedDark = Color(0x2661D781);
  static const _removedLight = Color(0x26B6251C);
  static const _removedDark = Color(0x26FF8178);

  static Color addedBackground(Brightness brightness) =>
      brightness == Brightness.dark ? _addedDark : _addedLight;

  static Color removedBackground(Brightness brightness) =>
      brightness == Brightness.dark ? _removedDark : _removedLight;
}

/// Code syntax is a named content exception: GitHub (light) and Monokai Sublime
/// (dark) encode token kinds independently of app chrome. Keep their canvas and
/// fallback ink here too, so on-screen code and HTML exports share one source.
/// Only colours survive the upstream themes; keywords never change font metrics.
/// Upstream muted comments and some saturated tokens fall below normal-text AA.
/// Explicit token overrides retain their hue while meeting 4.5:1 on the paired
/// canvas; the root background is that same canvas, not the upstream near-match.
abstract final class CodeHighlightPalette {
  static const _lightInks = {
    'comment': Color(0xFF66665A),
    'quote': Color(0xFF66665A),
    'regexp': Color(0xFF008020),
    'link': Color(0xFF008020),
    'built_in': Color(0xFF00789E),
    'builtin-name': Color(0xFF00789E),
    'meta': Color(0xFF666666),
  };
  static const _darkInks = {
    'comment': Color(0xFFA29E88),
    'deletion': Color(0xFFA29E88),
    'meta': Color(0xFFA29E88),
    'keyword': Color(0xFFFF578C),
    'selector-tag': Color(0xFFFF578C),
    'name': Color(0xFFFF578C),
    'attr': Color(0xFFFF578C),
  };
  static const _lightInk = Color(0xFF333333);
  static const _darkInk = Color(0xFFF8F8F2);
  static const _lightSurface = Color(0xFFF8F9FB);
  static const _darkSurface = Color(0xFF1E1E1E);
  static const _lightBorder = Color(0xFFE0E0E0);
  static const _darkBorder = Color(0xFF38383A);

  static final _light = _colourOnly(githubTheme, dark: false);
  static final _dark = _colourOnly(monokaiSublimeTheme, dark: true);

  static Map<String, TextStyle> _colourOnly(
    Map<String, TextStyle> source, {
    required bool dark,
  }) {
    final overrides = dark ? _darkInks : _lightInks;
    return Map.unmodifiable({
      for (final entry in source.entries)
        entry.key: TextStyle(
          color: overrides[entry.key] ?? entry.value.color,
          backgroundColor: entry.key == 'root'
              ? surface(dark: dark)
              : entry.value.backgroundColor,
        ),
    });
  }

  static Map<String, TextStyle> theme({required bool dark}) =>
      dark ? _dark : _light;

  static Color ink({required bool dark}) =>
      theme(dark: dark)['root']?.color ?? (dark ? _darkInk : _lightInk);

  static Color surface({required bool dark}) =>
      dark ? _darkSurface : _lightSurface;

  static Color border({required bool dark}) =>
      dark ? _darkBorder : _lightBorder;

  // Shared chrome roles: the app and static exports must paint the same pair.
  static Color headerInk({required bool dark}) => ink(dark: dark);
  static Color headerSurface({required bool dark}) => surface(dark: dark);
  static Color inlineInk({required bool dark}) => ink(dark: dark);
  static Color inlineSurface({required bool dark}) => Colors.transparent;
}
