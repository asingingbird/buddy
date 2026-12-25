import 'dart:ui' show PlatformDispatcher;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repos/repos_provider.dart';
import '../../services/weather/waqi_token_store.dart';
import 'weather_report.dart';

/// Persisted unit system for the weather report. Defaults to the device
/// locale's convention (US → imperial, else metric).
class WeatherUnitNotifier extends Notifier<WeatherUnit> {
  static const _key = 'weather.unit';

  /// Completes once the persisted unit has been read back from storage, so
  /// consumers (e.g. the fetch path) can await it and never use the transient
  /// locale-default that [build] returns synchronously before the async load
  /// resolves. Mirrors [WaqiTokenNotifier.ready].
  late final Future<void> ready;

  static WeatherUnit _localeDefault() {
    final country = PlatformDispatcher.instance.locale.countryCode
        ?.toUpperCase();
    // The three holdouts that use Fahrenheit day-to-day.
    const imperialCountries = {'US', 'LR', 'MM'};
    return imperialCountries.contains(country)
        ? WeatherUnit.imperial
        : WeatherUnit.metric;
  }

  @override
  WeatherUnit build() {
    final repo = ref.read(settingsRepoProvider);
    ready = () async {
      final v = await repo.getString(_key);
      if (!ref.mounted) return;
      if (v == 'imperial') state = WeatherUnit.imperial;
      if (v == 'metric') state = WeatherUnit.metric;
    }();
    return _localeDefault();
  }

  /// Saves [value] and uses it once saved: a unit the settings store
  /// refuses throws, and the one saved before stays in use, as the WAQI
  /// token and the air-quality source do (WEATHER-TOKEN.3 A; TOOLS-54
  /// line 8).
  Future<void> set(WeatherUnit value) async {
    await ref.read(settingsRepoProvider).setString(_key, value.name);
    if (ref.mounted) state = value;
  }

  Future<void> toggle() => set(
    state == WeatherUnit.metric ? WeatherUnit.imperial : WeatherUnit.metric,
  );
}

final weatherUnitProvider = NotifierProvider<WeatherUnitNotifier, WeatherUnit>(
  WeatherUnitNotifier.new,
);

/// Persisted WAQI (aqicn.org) API token. When set, air quality comes from the
/// nearest monitoring station at any distance. Empty = Open-Meteo's estimate.
/// Kept in the secure key store ([WaqiTokenStore]; owner, 2026-11-30,
/// DOC-AB17 B).
class WaqiTokenNotifier extends Notifier<String> {
  /// Completes once the persisted token has been read, so consumers can await
  /// it before deciding the air-quality source (avoids using Open-Meteo on a
  /// cold start just because the token hasn't loaded yet). It waits for the
  /// launch's move of a token an earlier build left in the settings table.
  late final Future<void> ready;

  @override
  String build() {
    final store = ref.read(waqiTokenStoreProvider);
    ready = () async {
      final v = await store.load();
      if (ref.mounted && v.isNotEmpty) state = v;
    }();
    return '';
  }

  /// Saves [value], trimmed, and uses it once the key store has taken it: a
  /// token the store refuses throws, and the one saved before stays in use,
  /// as the next launch would load it (owner, 2026-12-01, WEATHER-TOKEN.3
  /// A).
  Future<void> set(String value) async {
    final v = value.trim();
    await ref.read(waqiTokenStoreProvider).save(v);
    if (ref.mounted) state = v;
  }
}

final waqiTokenProvider = NotifierProvider<WaqiTokenNotifier, String>(
  WaqiTokenNotifier.new,
);

/// The air-quality source choice: Open-Meteo's estimate or WAQI readings.
enum AirQualitySource {
  openMeteo,
  waqi;

  /// The services' own names, shown as they are in every language.
  static const openMeteoName = 'Open-Meteo';
  static const waqiName = 'WAQI';
}

/// Persisted air-quality source choice.
///
/// Default: [AirQualitySource.waqi] if a WAQI token is already saved, else
/// [AirQualitySource.openMeteo].
class AirQualitySourceNotifier extends Notifier<AirQualitySource> {
  static const _key = 'weather.aqiSource';

  late final Future<void> ready;

  @override
  AirQualitySource build() {
    final repo = ref.read(settingsRepoProvider);
    final tokenNotifier = ref.read(waqiTokenProvider.notifier);
    ready = () async {
      await tokenNotifier.ready;
      final v = await repo.getString(_key);
      if (!ref.mounted) return;
      if (v == 'waqi') {
        state = AirQualitySource.waqi;
      } else if (v == 'openMeteo') {
        state = AirQualitySource.openMeteo;
      } else {
        final token = tokenNotifier.state;
        state = token.trim().isNotEmpty
            ? AirQualitySource.waqi
            : AirQualitySource.openMeteo;
      }
    }();
    final token = tokenNotifier.state;
    return token.trim().isNotEmpty
        ? AirQualitySource.waqi
        : AirQualitySource.openMeteo;
  }

  /// Saves [value] and uses it once saved: a source that can't be saved
  /// throws, and the one saved before stays in use, as the token does
  /// (WEATHER-TOKEN.3 A).
  Future<void> set(AirQualitySource value) async {
    await ref.read(settingsRepoProvider).setString(_key, value.name);
    if (ref.mounted) state = value;
  }
}

final airQualitySourceProvider =
    NotifierProvider<AirQualitySourceNotifier, AirQualitySource>(
      AirQualitySourceNotifier.new,
    );
