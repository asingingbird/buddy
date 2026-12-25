import 'package:flutter/widgets.dart';

/// Selected glyphs from the open-source Weather Icons font (SIL OFL 1.1).
/// The font and license are vendored under `assets/fonts/`.
abstract final class WeatherGlyphs {
  static const _family = 'WeatherIcons';

  static const daySunny = IconData(0xf00d, fontFamily: _family);
  static const nightClear = IconData(0xf02e, fontFamily: _family);
  static const dayCloudyHigh = IconData(0xf07d, fontFamily: _family);
  static const nightAltCloudy = IconData(0xf086, fontFamily: _family);
  static const cloudy = IconData(0xf013, fontFamily: _family);
  static const fog = IconData(0xf014, fontFamily: _family);
  static const strongWind = IconData(0xf050, fontFamily: _family);
  static const sprinkle = IconData(0xf01c, fontFamily: _family);
  static const rain = IconData(0xf019, fontFamily: _family);
  static const thunderstorm = IconData(0xf01e, fontFamily: _family);
  static const snow = IconData(0xf01b, fontFamily: _family);
  static const sleet = IconData(0xf0b5, fontFamily: _family);
  static const hail = IconData(0xf015, fontFamily: _family);
  static const na = IconData(0xf07b, fontFamily: _family);
}
