/// The air-quality index TAXONOMY: which scale a number is on, and which band
/// that number falls in.
///
/// Deliberately free of copy. The numeric AQI is the datum a backend reports and
/// a cache stores; the band is derived from it at the render edge and only then
/// turned into words (see `weather_labels.dart`). Keeping the two apart is what
/// lets the Chinese panel say 重度污染 while the log line and the cached payload
/// still carry the canonical English category the backend sent.
library;

/// Which published index an AQI number is on.
///
/// The two scales share neither their range nor their band names — 60 is
/// "Moderate" on the US EPA scale and "Moderate" on the European one by
/// coincidence of wording only, while 90 is "Moderate" (US) vs "Very poor" (EU).
/// So the scale travels with the number rather than being guessed from it.
enum AqiScale {
  /// US EPA AQI, 0–500. WAQI's default index and Open-Meteo's `us_aqi`.
  us,

  /// European AQI, 0–100+ (EEA/CAMS). Open-Meteo's `european_aqi`.
  european,
}

/// A band of the US EPA AQI (0–500), least → most polluted.
enum UsAqiBand {
  good,
  moderate,
  unhealthySensitive,
  unhealthy,
  veryUnhealthy,
  hazardous;

  /// The band [aqi] falls in, using the EPA's published breakpoints.
  static UsAqiBand of(int aqi) {
    if (aqi <= 50) return good;
    if (aqi <= 100) return moderate;
    if (aqi <= 150) return unhealthySensitive;
    if (aqi <= 200) return unhealthy;
    if (aqi <= 300) return veryUnhealthy;
    return hazardous;
  }
}

/// A band of the European AQI (0–100+), least → most polluted.
enum EuAqiBand {
  good,
  fair,
  moderate,
  poor,
  veryPoor,
  extremelyPoor;

  /// The band [aqi] falls in, using the EEA's published breakpoints.
  static EuAqiBand of(int aqi) {
    if (aqi <= 20) return good;
    if (aqi <= 40) return fair;
    if (aqi <= 60) return moderate;
    if (aqi <= 80) return poor;
    if (aqi <= 100) return veryPoor;
    return extremelyPoor;
  }
}

/// Which of its scale's six bands [aqi] falls in, counted from 0 (the
/// cleanest air) to 5: the step a reading's colour follows, so the colour
/// always agrees with the band named beside it. Both scales have six bands,
/// which take the same six colours in order, so a European "Moderate" (the
/// third) is coloured as US "Unhealthy for sensitive groups" is (owner,
/// 2026-11-30, TOOLS-54.5 A).
int aqiBandStep(int aqi, AqiScale scale) => switch (scale) {
  AqiScale.us => UsAqiBand.of(aqi).index,
  AqiScale.european => EuAqiBand.of(aqi).index,
};
