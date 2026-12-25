import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/activity_registry.dart';
import '../../core/operation_owner.dart';
import '../../domain/llm/llm_error.dart';
import '../../l10n/app_localizations.dart';
import '../../services/llm/llm_service.dart' show LlmCancelToken;
import '../../services/notification/report.dart';
import '../../services/settings/app_localizations_provider.dart';
import '../../services/settings/setting_save.dart';
import '../../services/weather/photon_geocoder.dart';
import '../../services/weather/tool_service_failure.dart';
import '../../services/weather/weather_openmeteo.dart';
import '../../services/weather/weather_waqi.dart';
import 'tool_error_view.dart';
import 'weather_location.dart';
import 'weather_report.dart';
import 'weather_settings.dart';

enum WeatherPhase { idle, working, choosing, done, error }

class WeatherState {
  const WeatherState({
    this.phase = WeatherPhase.idle,
    this.city,
    this.report,
    this.error,
    this.candidates = const [],
    this.resolvingChip,
    this.airQualityLoading,
    this.missingUnit,
  });

  final WeatherPhase phase;
  final String? city;
  final WeatherReport? report;
  final String? error;

  /// Multiple same-named matches to disambiguate (phase == choosing).
  final List<GeoCity> candidates;

  /// The city chip whose name matched these [candidates], when a chip started
  /// the search: the place picked from them is saved to it. Kept here, not in
  /// the screen, because a Weather page pushed over Tools is disposed when
  /// left. Only the `choosing` state carries it; any other update drops it.
  final CityChip? resolvingChip;

  /// The air-quality source the shown report waits for, from a switch of
  /// source until its reading arrives or the fetch fails; the report has no
  /// air quality meanwhile, and its AQI tile spins (owner, 2026-11-20).
  final AirQualitySource? airQualityLoading;

  /// The unit the user chose when its report didn't arrive: [report] is
  /// then in the other unit, and the page says so (owner, 2026-11-26,
  /// Weather °F B). Null when [report] is in the chosen unit.
  final WeatherUnit? missingUnit;

  WeatherState copyWith({
    WeatherPhase? phase,
    String? city,
    WeatherReport? report,
    String? error,
    List<GeoCity>? candidates,
    CityChip? resolvingChip,
    AirQualitySource? airQualityLoading,
    WeatherUnit? missingUnit,
    bool clearError = false,
    bool clearReport = false,
    bool clearAirQualityLoading = false,
    bool clearMissingUnit = false,
  }) {
    return WeatherState(
      phase: phase ?? this.phase,
      city: city ?? this.city,
      report: clearReport ? null : (report ?? this.report),
      error: clearError ? null : (error ?? this.error),
      candidates: candidates ?? this.candidates,
      resolvingChip: resolvingChip,
      airQualityLoading: clearAirQualityLoading
          ? null
          : (airQualityLoading ?? this.airQualityLoading),
      missingUnit: clearReport || clearMissingUnit
          ? null
          : (missingUnit ?? this.missingUnit),
    );
  }
}

/// The clock the report cache reads; tests replace it to step past expiry.
final weatherClockProvider = Provider<DateTime Function()>((_) => DateTime.now);

/// Recent reports, so going back to a place does not ask the services again
/// for data they have not updated yet.
///
/// Open-Meteo refreshes current conditions about every 15 minutes, and
/// station air quality (WAQI) hourly, so a report younger than [ttl] is
/// reused as it is. Only the [capacity] most recently used places are kept,
/// in memory: a restart always starts fresh. Each entry holds both units;
/// the controller keeps only pairs where both arrived.
class WeatherReportCache {
  WeatherReportCache(this._now);

  static const ttl = Duration(minutes: 15);
  static const capacity = 5;

  final DateTime Function() _now;

  /// Insertion order is use order: the first entry is the least recent.
  final _entries = <String, ({WeatherReports reports, DateTime at})>{};

  /// A place's identity (as in the recents) plus whether station air quality
  /// was in use: adding or removing a WAQI token changes the report.
  static String keyOf(GeoCity p, {required bool waqi}) =>
      '${p.name.toLowerCase()}|${p.county ?? ''}|${p.admin1 ?? ''}'
      '|${p.countryCode ?? p.country ?? ''}|${waqi ? 'waqi' : 'om'}';

  /// The cached reports, or null when there are none or they have expired.
  /// Their location clock reads now, not the time they were fetched.
  WeatherReports? get(String key) {
    final hit = _entries.remove(key);
    if (hit == null) return null;
    final age = _now().difference(hit.at);
    if (age >= ttl) return null;
    _entries[key] = hit; // most recently used again
    return hit.reports.map((r) => r.withLocalTimeAdvanced(age));
  }

  void put(String key, WeatherReports reports) {
    _entries.remove(key);
    _entries[key] = (reports: reports, at: _now());
    while (_entries.length > capacity) {
      _entries.remove(_entries.keys.first);
    }
  }

  int get length => _entries.length;
}

final weatherReportCacheProvider = Provider<WeatherReportCache>(
  (ref) => WeatherReportCache(ref.watch(weatherClockProvider)),
);

class WeatherController extends Notifier<WeatherState> {
  @override
  WeatherState build() {
    ref.onDispose(_operation.supersede);
    ref.onDispose(_activity.releaseAll);
    return const WeatherState();
  }

  final _operation = OperationOwner<LlmCancelToken>(cancel: (t) => t.cancel());

  /// Searches and reports, registered so no backup starts mid-write.
  final _activity = ActivityOwner(Activity.weather);

  bool _owns(OperationTicket ticket) => ref.mounted && ticket.isCurrent;

  void _fail(OperationTicket ticket, Object error) {
    if (!_owns(ticket)) return;
    final message = describeError(_l10n, error, context: ErrorContext.tool);
    if (message.isNotEmpty) {
      state = state.copyWith(
        phase: WeatherPhase.error,
        error: message,
        clearAirQualityLoading: true,
      );
    }
  }

  /// The place the shown report is for, so Refresh can ask again for exactly
  /// that place.
  GeoCity? _place;

  /// The city chip that started the last search by name, if one did, so
  /// Retry after it failed searches with it and the place picked from
  /// Multiple matches is saved to it (TOOLS-48 line 6).
  CityChip? _searchChip;

  /// The shown place's reports in both units. A °C/°F tap shows the other
  /// one; nothing is converted (owner, 2026-11-26, Weather °F B).
  WeatherReports? _reports;

  /// Fetches the shown place again, past the cache.
  Future<void> refresh() async {
    final place = _place;
    if (place == null) return;
    final ticket = _operation.supersede();
    final cancel = LlmCancelToken();
    _operation.attach(ticket, cancel);
    state = state.copyWith(
      phase: WeatherPhase.working,
      city: place.name,
      clearError: true,
      candidates: const [],
    );
    try {
      await _fetchAt(place, ticket, cancel, force: true);
    } catch (error) {
      _fail(ticket, error);
    } finally {
      _operation.release(ticket);
    }
  }

  /// Fetches the shown place again after the air-quality source changed to
  /// [source], or WAQI's token did. The old reading leaves the report at
  /// once, and the AQI tile spins until the new reading arrives; if the fetch
  /// fails, the tile reads as an air-quality failure does (owner,
  /// 2026-11-20). A later switch or refresh supersedes this one.
  Future<void> switchAirQualitySource(AirQualitySource source) async {
    if (_place == null) return;
    if (state.report case final report?) {
      _reports = _reports?.map((r) => r.withoutAirQuality());
      state = state.copyWith(
        report: report.withoutAirQuality(),
        airQualityLoading: source,
      );
    }
    await refresh();
  }

  /// The catalog for the ACTIVE UI language, read at the moment a lookup fails.
  ///
  /// [WeatherState.error] is rendered verbatim by the panel, and a fetch resolves
  /// after an await where the screen's `BuildContext` may already be gone — so
  /// the provider is the spelling that works here.
  AppLocalizations get _l10n => ref.read(appLocalizationsProvider);

  /// Fetches weather for a typed [city]. Geocoding goes through Photon (OSM)
  /// first and falls back to Open-Meteo, then the forecast itself always comes
  /// from Open-Meteo. If the name is ambiguous (multiple distinct places), emits
  /// a `choosing` phase with the candidates instead of guessing, carrying the
  /// [chip] that started the search, if any.
  Future<void> fetch(String city, {CityChip? chip}) =>
      _activity.run(() => _fetch(city, chip));

  Future<void> _fetch(String city, CityChip? chip) async {
    final trimmed = city.trim();
    if (trimmed.isEmpty) return;
    _place = null;
    _searchChip = chip;

    final ticket = _operation.supersede();
    final cancel = LlmCancelToken();
    _operation.attach(ticket, cancel);
    state = state.copyWith(
      phase: WeatherPhase.working,
      city: trimmed,
      clearError: true,
      clearReport: true,
      clearAirQualityLoading: true,
      candidates: const [],
    );

    try {
      final matches = await _geocode(trimmed, cancel);
      if (!_owns(ticket) || cancel.isCancelled) return;

      if (matches.isEmpty) {
        state = state.copyWith(
          phase: WeatherPhase.error,
          city: trimmed,
          error: _l10n.weatherErrorNotFound(trimmed),
          clearReport: true,
        );
        return;
      }

      // Distinct = differ by region/country (same city name in different places).
      final distinct = _distinct(matches);
      if (distinct.length > 1) {
        state = state.copyWith(
          phase: WeatherPhase.choosing,
          candidates: distinct,
          resolvingChip: chip,
        );
        return;
      }

      await _fetchAt(matches.first, ticket, cancel);
    } catch (error) {
      _fail(ticket, error);
    } finally {
      _operation.release(ticket);
    }
  }

  /// Fetches weather for a city chosen from search or saved cities.
  Future<void> fetchAt(GeoCity place) async {
    _searchChip = null;
    final ticket = _operation.supersede();
    final cancel = LlmCancelToken();
    _operation.attach(ticket, cancel);
    state = state.copyWith(
      phase: WeatherPhase.working,
      city: place.name,
      clearError: true,
      clearReport: true,
      clearAirQualityLoading: true,
      candidates: const [],
    );
    try {
      await _fetchAt(place, ticket, cancel);
    } catch (error) {
      _fail(ticket, error);
    } finally {
      _operation.release(ticket);
    }
  }

  Future<void> _fetchAt(
    GeoCity place,
    OperationTicket ticket,
    LlmCancelToken cancel, {
    bool force = false,
  }) => _activity.run(() => _report(place, ticket, cancel, force: force));

  Future<void> _report(
    GeoCity place,
    OperationTicket ticket,
    LlmCancelToken cancel, {
    required bool force,
  }) async {
    _place = place;
    // Ensure the persisted unit has loaded before reading it — build() returns
    // the locale default synchronously and restores the saved unit async, so a
    // fetch racing that load would otherwise show the wrong unit on cold start.
    await ref.read(weatherUnitProvider.notifier).ready;
    if (!_owns(ticket) || cancel.isCancelled) return;
    // Await the WAQI token's initial load so a cold-start fetch doesn't
    // silently use Open-Meteo just because persistence hasn't resolved yet.
    await ref.read(waqiTokenProvider.notifier).ready;
    if (!_owns(ticket) || cancel.isCancelled) return;
    await ref.read(airQualitySourceProvider.notifier).ready;
    if (!_owns(ticket) || cancel.isCancelled) return;
    final waqi = ref.read(waqiClientProvider);
    final aqiSource = ref.read(airQualitySourceProvider);
    final useWaqi = aqiSource == AirQualitySource.waqi && waqi.isConfigured;
    final cache = ref.read(weatherReportCacheProvider);
    final key = WeatherReportCache.keyOf(place, waqi: useWaqi);

    // Both units come from the cache or from the service, never by
    // converting one into the other.
    var reports = force ? null : cache.get(key);
    var tokenRejected = false;
    if (reports == null) {
      reports = await ref
          .read(openMeteoClientProvider)
          .fetchReports(place, cancel: cancel);
      if (!_owns(ticket) || cancel.isCancelled) return;
      if (reports != null && !reports.isEmpty && useWaqi) {
        // Use WAQI's nearest station at any distance, without exposing station
        // details. Keep Open-Meteo's estimate if no reading is available.
        AirQuality? aq;
        try {
          aq = await waqi.fetch(place.lat, place.lon, cancel: cancel);
        } on WaqiTokenRejected {
          if (!_owns(ticket) || cancel.isCancelled) return;
          tokenRejected = true;
          // Red-dot state on the AQI card replaces the banner error to avoid
          // two warnings for one problem.
        }
        if (!_owns(ticket) || cancel.isCancelled) return;
        if (aq != null) {
          final reading = aq;
          reports = reports.map(
            (r) => r.withAirQuality(reading, source: WaqiClient.source),
          );
        } else if (tokenRejected) {
          reports = reports.map((r) => r.withWaqiTokenRejected(true));
        }
      }
      // Only a whole pair is kept: a unit that didn't arrive is asked for
      // again the next time the place is shown.
      if (reports != null && reports.complete && !tokenRejected) {
        cache.put(key, reports);
      }
    }
    // A °C/°F tap while the request ran changed the setting; show the unit
    // the setting holds now.
    if (reports?.shownIn(ref.read(weatherUnitProvider)) != null) {
      _place = place;
      // Cache the resolved place (with coords) for one-tap re-access later.
      // Not awaited: its write waits while a Back up or Restore runs, and
      // the report the service gave shows at once (TOOLS-54 line 3).
      unawaited(_recordRecent(place));
      _reports = reports;
      final shown = reports!.shownIn(ref.read(weatherUnitProvider))!;
      state = state.copyWith(
        phase: WeatherPhase.done,
        report: shown.report,
        missingUnit: shown.missing,
        clearMissingUnit: shown.missing == null,
        clearAirQualityLoading: true,
      );
      return;
    }
    state = state.copyWith(
      phase: WeatherPhase.error,
      error: _l10n.weatherErrorLoadFailed(place.label),
      clearAirQualityLoading: true,
    );
  }

  /// Puts [place] first in Recent. A write that fails leaves the report
  /// shown and says so, as a saved city's does.
  Future<void> _recordRecent(GeoCity place) async {
    try {
      await ref.read(recentCitiesProvider.notifier).record(place);
    } catch (error, stack) {
      if (!ref.mounted) return;
      final notice = describeErrorNotice(
        _l10n,
        error,
        context: ErrorContext.tool,
      );
      Report.error(
        ref,
        'weather',
        notice.message,
        summary: notice.summary,
        error: error,
        stack: stack,
      );
    }
  }

  Future<void> retry() async {
    final place = _place;
    if (place != null) {
      await refresh();
    } else if (state.city case final city?) {
      await fetch(city, chip: _searchChip);
    }
  }

  /// Geocodes via Photon (OSM), falling back to Open-Meteo when Photon returns
  /// nothing or fails.
  ///
  /// Photon ranks by prominence and covers districts that Open-Meteo omits
  /// entirely (e.g. Shanghai's 浦东), but it offers no availability guarantee, so
  /// Open-Meteo — key-less and operationally reliable — stays as the safety net.
  Future<List<GeoCity>> _geocode(String city, LlmCancelToken cancel) async {
    ToolServiceFailure? failure;
    List<GeoCity> photon;
    try {
      photon = await ref
          .read(photonGeocoderProvider)
          .searchCities(city, cancel: cancel);
    } on ToolServiceFailure catch (e) {
      failure = e;
      photon = const [];
    }
    if (cancel.isCancelled) throw const LlmError(LlmErrorKind.cancelled, '');
    if (photon.isNotEmpty) return photon;
    final fallback = await ref
        .read(openMeteoClientProvider)
        .searchCities(city, cancel: cancel);
    if (fallback.isEmpty && failure != null) throw failure;
    return fallback;
  }

  /// Collapses candidates that are effectively the same place (same name +
  /// county + region + country), keeping ranking order.
  static List<GeoCity> _distinct(List<GeoCity> all) {
    final seen = <String>{};
    final out = <GeoCity>[];
    for (final c in all) {
      // County is part of the identity: two same-named places in one state
      // (e.g. Mountain View in Santa Clara vs. Contra Costa county) are
      // genuinely different candidates and must both stay in the picker.
      final key =
          '${c.name}|${c.county ?? ''}|${c.admin1 ?? ''}'
          '|${c.countryCode ?? ''}';
      if (seen.add(key)) out.add(c);
    }
    return out;
  }

  void clear() {
    _operation.supersede();
    _place = null;
    _searchChip = null;
    _reports = null;
    state = const WeatherState();
  }

  /// Toggles °C↔°F and persists the choice. The report fetched in the new
  /// unit shows, with no fetch; when that unit's request failed, the report
  /// stays in the other unit and [WeatherState.missingUnit] names it. A
  /// unit the settings store refuses is not used: "Could not save the
  /// setting.", kept in Notifications, says so, as Weather's Air quality
  /// Save does (WEATHER-TOKEN.3 A; TOOLS-54 line 8).
  Future<void> toggleUnit() async {
    await saveShownSetting(
      ref.container,
      () => ref.mounted,
      ref.read(weatherUnitProvider.notifier).toggle,
    );
    if (!ref.mounted) return;
    final target = ref.read(weatherUnitProvider);
    if (state.report == null) return;
    if (_reports?.shownIn(target) case final shown?) {
      state = state.copyWith(
        report: shown.report,
        missingUnit: shown.missing,
        clearMissingUnit: shown.missing == null,
      );
    }
  }
}

final weatherControllerProvider =
    NotifierProvider<WeatherController, WeatherState>(WeatherController.new);
