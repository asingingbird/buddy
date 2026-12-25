/// Finite icon conditions mapped from the weather API's WMO codes.
library;

enum WeatherCondition {
  clearDay,
  clearNight,
  partlyCloudyDay,
  partlyCloudyNight,
  cloudy,
  fog,
  wind,
  drizzle,
  rain,
  thunderstorm,
  snow,
  sleet,
  hail,
  unknown;

  bool get isNight => this == clearNight || this == partlyCloudyNight;
}

enum WeatherUnit { metric, imperial }
