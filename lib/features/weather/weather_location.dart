import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repos/repos_provider.dart';
import '../../services/notification/durable_removal.dart';
import '../../services/settings/app_localizations_provider.dart';
import '../../services/weather/recent_city_retention.dart';
import '../../services/weather/weather_openmeteo.dart';

/// A city chip belonging to a country group.
@immutable
class CityChip {
  const CityChip({
    required this.city,
    required this.country,
    this.lat,
    this.lon,
    this.countryCode,
    this.pinned = false,
  });
  final String city;
  final String country;
  final double? lat;
  final double? lon;
  final String? countryCode;

  /// Shown first in its country card, among the pinned (owner, 2026-11-20).
  final bool pinned;

  /// This city, [pinned] or not.
  CityChip pinnedAs(bool pinned) => CityChip(
    city: city,
    country: country,
    lat: lat,
    lon: lon,
    countryCode: countryCode,
    pinned: pinned,
  );

  GeoCity? get place => lat == null || lon == null
      ? null
      : GeoCity(
          name: city,
          lat: lat!,
          lon: lon!,
          country: country,
          countryCode: countryCode,
        );

  Map<String, dynamic> toJson() => {
    'city': city,
    'country': country,
    if (lat != null) 'lat': lat,
    if (lon != null) 'lon': lon,
    if (countryCode != null) 'countryCode': countryCode,
    if (pinned) 'pin': true,
  };

  /// Read under `pin`: the `pinned` an October build left behind, from when
  /// a card's cities were last pinned (dropped 2026-10-19), stays ignored, so
  /// pins made then don't come back with this one (owner, 2026-11-20).
  static CityChip? fromJson(Object? j) {
    if (j is! Map) return null;
    final c = (j['city'] as String?)?.trim();
    final co = (j['country'] as String?)?.trim();
    if (c == null || c.isEmpty) return null;
    return CityChip(
      city: c,
      country: (co == null || co.isEmpty) ? 'Other' : co,
      lat: (j['lat'] as num?)?.toDouble(),
      lon: (j['lon'] as num?)?.toDouble(),
      countryCode: j['countryCode'] as String?,
      pinned: j['pin'] == true,
    );
  }

  /// One saved city whatever its coordinates or pin: its name in its
  /// country.
  @override
  bool operator ==(Object other) =>
      other is CityChip && other.city == city && other.country == country;
  @override
  int get hashCode => Object.hash(city, country);
}

/// Default quick-pick cities, grouped by country. The user can add/remove
/// their own (persisted); these seed a fresh install.
const List<CityChip> defaultCities = [
  CityChip(
    city: 'New York',
    country: 'United States',
    countryCode: 'US',
    lat: 40.7128,
    lon: -74.0060,
  ),
  CityChip(
    city: 'Los Angeles',
    country: 'United States',
    countryCode: 'US',
    lat: 34.0522,
    lon: -118.2437,
  ),
  CityChip(
    city: 'San Francisco',
    country: 'United States',
    countryCode: 'US',
    lat: 37.7749,
    lon: -122.4194,
  ),
  CityChip(
    city: 'London',
    country: 'United Kingdom',
    countryCode: 'GB',
    lat: 51.5074,
    lon: -0.1278,
  ),
  CityChip(
    city: 'Paris',
    country: 'France',
    countryCode: 'FR',
    lat: 48.8566,
    lon: 2.3522,
  ),
  CityChip(
    city: 'Berlin',
    country: 'Germany',
    countryCode: 'DE',
    lat: 52.5200,
    lon: 13.4050,
  ),
  CityChip(
    city: 'Tokyo',
    country: 'Japan',
    countryCode: 'JP',
    lat: 35.6762,
    lon: 139.6503,
  ),
  CityChip(
    city: 'Beijing',
    country: 'China',
    countryCode: 'CN',
    lat: 39.9042,
    lon: 116.4074,
  ),
  CityChip(
    city: 'Shanghai',
    country: 'China',
    countryCode: 'CN',
    lat: 31.2304,
    lon: 121.4737,
  ),
  CityChip(
    city: 'Hong Kong',
    country: 'China',
    countryCode: 'HK',
    lat: 22.3193,
    lon: 114.1694,
  ),
  CityChip(
    city: 'Singapore',
    country: 'Singapore',
    countryCode: 'SG',
    lat: 1.3521,
    lon: 103.8198,
  ),
  CityChip(
    city: 'Seoul',
    country: 'South Korea',
    countryCode: 'KR',
    lat: 37.5665,
    lon: 126.9780,
  ),
  CityChip(
    city: 'Sydney',
    country: 'Australia',
    countryCode: 'AU',
    lat: -33.8688,
    lon: 151.2093,
  ),
  CityChip(
    city: 'Toronto',
    country: 'Canada',
    countryCode: 'CA',
    lat: 43.6532,
    lon: -79.3832,
  ),
  CityChip(
    city: 'Dubai',
    country: 'United Arab Emirates',
    countryCode: 'AE',
    lat: 25.2048,
    lon: 55.2708,
  ),
  CityChip(
    city: 'Mumbai',
    country: 'India',
    countryCode: 'IN',
    lat: 19.0760,
    lon: 72.8777,
  ),
];

/// The user's quick-pick cities (persisted, grouped by country in the UI).
/// Seeded from [defaultCities] on first use.
class SavedCitiesNotifier extends Notifier<List<CityChip>> {
  static const _key = 'weather.savedCities';
  static const _orderKey = 'weather.countryOrder';

  // Persisted country display order (card order). Empty => insertion order.
  List<String> _countryOrder = const [];
  late final Future<void> ready;
  final _removals = PendingListRemovals<CityChip>();

  @override
  List<CityChip> build() {
    ready = Future.microtask(() async {
      final repo = ref.read(settingsRepoProvider);
      final order = await repo.getString(_orderKey);
      if (order != null && order.isNotEmpty) {
        try {
          _countryOrder = (jsonDecode(order) as List)
              .whereType<String>()
              .toList();
        } catch (_) {}
      }
      final raw = await repo.getString(_key);
      if (raw == null || raw.isEmpty) return;
      try {
        final saved = jsonDecode(raw) as List;
        var repaired = false;
        final list = <CityChip>[];
        for (final chip in saved.map(CityChip.fromJson).whereType<CityChip>()) {
          // Built-in shortcuts have fixed coordinates. Older versions could
          // overwrite them with a same-named search result in another country.
          final canonical = defaultCities.where((c) => c == chip).firstOrNull;
          if (canonical != null) {
            repaired |=
                chip.lat != canonical.lat ||
                chip.lon != canonical.lon ||
                chip.countryCode != canonical.countryCode;
          }
          list.add(canonical?.pinnedAs(chip.pinned) ?? chip);
        }
        if (saved.isEmpty || list.isNotEmpty) state = _pinnedFirst(list);
        if (repaired) await _persist();
      } catch (_) {}
    });
    return const [...defaultCities];
  }

  /// The persisted country order (countries not listed fall back to insertion
  /// order after the listed ones).
  List<String> get countryOrder => _countryOrder;

  Future<void> _persist() => ref
      .read(settingsRepoProvider)
      .setString(
        _key,
        jsonEncode([
          for (final c in _removals.including(state, (c) => c)) c.toJson(),
        ]),
      );

  Future<void> _persistOrder() => ref
      .read(settingsRepoProvider)
      .setString(_orderKey, jsonEncode(_countryOrder));

  Set<String> _countryCodes(String country) => {
    for (final chip in defaultCities)
      if (chip.country == country && chip.countryCode != null)
        chip.countryCode!.toLowerCase(),
    for (final chip in state)
      if (chip.country == country && chip.countryCode != null)
        chip.countryCode!.toLowerCase(),
  };

  Future<void> add(String city, String country) async {
    await ready;
    final chip = CityChip(
      city: city.trim(),
      country: country.trim().isEmpty ? 'Other' : country.trim(),
      countryCode: _countryCodes(country.trim()).firstOrNull?.toUpperCase(),
    );
    if (chip.city.isEmpty || state.contains(chip)) return;
    // Re-adding cancels a pending removal of the same chip, so its toast can
    // neither commit nor undo a later removal of it.
    _removals.forget(chip);
    state = [...state, chip];
    await _persist();
  }

  Future<void> remove(CityChip chip) async {
    await ready;
    if (_removals.contains(chip) || !state.contains(chip)) return;
    final removal = _removals.detach(chip, state, (c) => c);
    state = state.where((c) => c != chip).toList();
    unawaited(
      offerRemovalUndo(
        ref,
        removal: removal,
        successMessage: ref.read(appLocalizationsProvider).removalItemRemoved,
        failureMessage: ref.read(appLocalizationsProvider).removalCityFailed,
        // In the card's order: a city pinned while the toast showed stays
        // before the unpinned one put back (TOOLS-48 line 1).
        restore: () =>
            state = _pinnedFirst(_removals.restore(removal, state, (c) => c)),
        commit: () =>
            _removals.commit(removal, _persist, isActive: () => ref.mounted),
      ),
    );
  }

  Future<void> remember(CityChip origin, GeoCity place) async {
    await ready;
    final chip = state.where((chip) => chip == origin).firstOrNull;
    if (chip == null || chip.place != null) return;
    final codes = chip.countryCode != null
        ? {chip.countryCode!.toLowerCase()}
        : _countryCodes(chip.country);
    // Known country groups keep their geographic guard. An arbitrary custom
    // label is not a geocoder country name (e.g. Italy / 意大利 vs Italia): the
    // user's explicit candidate choice establishes its code for later picks.
    if (codes.isNotEmpty &&
        !codes.contains(place.countryCode?.toLowerCase()) &&
        chip.country != 'Other') {
      return;
    }
    state = [
      for (final existing in state)
        if (existing == chip)
          CityChip(
            city: chip.city,
            country: chip.country,
            countryCode: place.countryCode,
            lat: place.lat,
            lon: place.lon,
            pinned: chip.pinned,
          )
        else
          existing,
    ];
    await _persist();
  }

  /// Pins or unpins [chip] in its country card: a new pin goes after the
  /// country's pinned cities, and an unpinned city becomes the first of the
  /// others, saying Unpinned with Undo as every unpin does (REG-156).
  Future<void> togglePin(CityChip chip) async {
    await ready;
    final current = state.where((c) => c == chip).firstOrNull;
    if (current == null) return;
    final country = current.country;
    final before = state.where((c) => c.country == country).toList();
    final others = before.where((c) => c != current).toList();
    _replaceCountry(country, [
      ...others.where((c) => c.pinned),
      current.pinnedAs(!current.pinned),
      ...others.where((c) => !c.pinned),
    ]);
    await _persist();
    if (!current.pinned) return;
    final l10n = ref.read(appLocalizationsProvider);
    unawaited(
      offerRemovalUndo(
        ref,
        successMessage: l10n.removalItemUnpinned,
        failureMessage: l10n.removalCityUnpinFailed,
        // Back as it was: pinned, in its place among the pinned, with any
        // city added since after the rest. A city pinned or unpinned since
        // keeps its new state, so the pinned are put first again, as every
        // other change of the card does (REG-309 line 6).
        restore: () {
          final now = state.where((c) => c.country == country).toList();
          if (!now.contains(chip)) return;
          _replaceCountry(
            country,
            _pinnedFirst([
              for (final c in before)
                if (now.contains(c))
                  c == chip ? c : now.firstWhere((n) => n == c),
              for (final c in now)
                if (!before.contains(c)) c,
            ]),
          );
          unawaited(_persist());
        },
        // The unpin was saved at once.
        commit: () async {},
      ),
    );
  }

  /// Removes an entire country card (all its cities).
  Future<void> removeCountry(String country) async {
    await ready;
    final removed = state.where((c) => c.country == country).toList();
    if (removed.isEmpty) return;
    // A city re-added and removed again belongs to that later removal's toast;
    // this one settles each city's own removal only.
    final removals = [
      for (final chip in removed) _removals.detach(chip, state, (c) => c),
    ];
    state = state.where((c) => c.country != country).toList();
    unawaited(
      offerRemovalUndo(
        ref,
        successMessage: ref.read(appLocalizationsProvider).removalItemRemoved,
        failureMessage: ref.read(appLocalizationsProvider).removalCountryFailed,
        restore: () {
          for (final removal in removals) {
            state = _removals.restore(removal, state, (c) => c);
          }
        },
        commit: () async {
          for (final removal in removals) {
            await _removals.commit(
              removal,
              _persist,
              isActive: () => ref.mounted,
            );
          }
        },
      ),
    );
  }

  /// Reorders the country cards to [orderedCountries].
  Future<void> setCountryOrder(List<String> orderedCountries) async {
    _countryOrder = List.of(orderedCountries);
    await _persistOrder();
    // Re-emit state so listeners rebuild with the new card order.
    state = [...state];
  }

  /// Reorders the cities within [country] to match [orderedCities] (a list of
  /// city names). Cities of other countries keep their relative positions.
  Future<void> reorderCitiesInCountry(
    String country,
    List<String> orderedCities,
  ) async {
    final inCountry = state.where((c) => c.country == country).toList();
    // Rebuild this country's chips in the requested order (skip unknown names).
    final byName = {for (final c in inCountry) c.city: c};
    final reordered = <CityChip>[
      for (final name in orderedCities) ?byName[name],
    ];
    // Keep any that weren't listed (safety) appended in original order.
    for (final c in inCountry) {
      if (!orderedCities.contains(c.city)) reordered.add(c);
    }
    _replaceCountry(country, [
      ...reordered.where((c) => c.pinned),
      ...reordered.where((c) => !c.pinned),
    ]);
    await _persist();
  }

  /// [cities] with each country's pinned cities first, in their order, and
  /// every country where it was: a restored or merged list may hold a pin
  /// anywhere.
  static List<CityChip> _pinnedFirst(List<CityChip> cities) {
    final byCountry = <String, List<CityChip>>{};
    for (final c in cities) {
      (byCountry[c.country] ??= []).add(c);
    }
    final next = {
      for (final MapEntry(key: country, value: list) in byCountry.entries)
        country: [
          ...list.where((c) => c.pinned),
          ...list.where((c) => !c.pinned),
        ].iterator,
    };
    return [for (final c in cities) (next[c.country]!..moveNext()).current];
  }

  /// Splices [cities] back into state at the position of [country]'s first
  /// chip, preserving other countries' ordering.
  void _replaceCountry(String country, List<CityChip> cities) {
    final next = <CityChip>[];
    var inserted = false;
    for (final c in state) {
      if (c.country == country) {
        if (!inserted) {
          next.addAll(cities);
          inserted = true;
        }
        // skip original in-country chips (already added via cities)
      } else {
        next.add(c);
      }
    }
    state = next;
  }
}

final savedCitiesProvider =
    NotifierProvider<SavedCitiesNotifier, List<CityChip>>(
      SavedCitiesNotifier.new,
    );

/// Recently-viewed cities (most recent first, capped). Persisted WITH their
/// resolved coordinates, so tapping a recent goes straight to the forecast
/// (no re-search / no disambiguation picker).
///
/// A recent can be pinned: pinned places come first, in the order they were
/// pinned, and are never pushed out by the cap. The other places fill the
/// remaining slots, newest first; at least one is always kept, so the place
/// just viewed still shows when every slot is pinned.
class RecentCitiesNotifier extends Notifier<List<GeoCity>> {
  static const _key = 'weather.recentCities';
  static const _pinnedKey = 'weather.recentCities.pinned';

  /// Identity keys of the pinned places, in pin order.
  List<String> _pinned = const [];
  final _removals = PendingListRemovals<GeoCity>(newestFirst: true);
  final _pinRemovals = PendingListRemovals<String>();

  bool isPinned(GeoCity city) => _pinned.contains(recentCityIdentity(city));

  /// Completes once the persisted recents have been read back, so mutations can
  /// await the load instead of interleaving with it. Mirrors
  /// [WeatherUnitNotifier.ready].
  ///
  /// The previous bare `Future.microtask` happened to resolve before any
  /// realistic `record` call, so no data loss was observed — but the ordering was
  /// incidental, not guaranteed: `build` returns an empty list synchronously, and
  /// a `record` that landed first would be overwritten wholesale by the load.
  /// Making it awaitable removes the reliance on that timing.
  late final Future<void> ready;

  @override
  List<GeoCity> build() {
    final repo = ref.read(settingsRepoProvider);
    ready = () async {
      final pinnedRaw = await repo.getString(_pinnedKey);
      if (pinnedRaw != null && pinnedRaw.isNotEmpty) {
        try {
          _pinned = (jsonDecode(pinnedRaw) as List)
              .whereType<String>()
              .toList();
        } on FormatException {
          _pinned = const [];
        }
      }
      final raw = await repo.getString(_key);
      if (raw == null || raw.isEmpty) return;
      try {
        final list = (jsonDecode(raw) as List)
            .map(GeoCity.fromJson)
            .whereType<GeoCity>()
            .toList();
        if (ref.mounted) state = _arrange(list);
      } catch (_) {}
    }();
    return const [];
  }

  /// Pinned places first in pin order, then the rest in their given (recency)
  /// order, trimmed to the cap. Pins naming a place no longer listed are
  /// dropped.
  List<GeoCity> _arrange(List<GeoCity> list) {
    final (retained, pins) = retainRecentCities(list, _pinned);
    _pinned = pins;
    return retained;
  }

  /// Pins or unpins [city]. A new pin goes to the end of the pinned places;
  /// an unpinned place becomes the newest of the others.
  Future<void> togglePin(GeoCity city) async {
    await ready;
    final key = recentCityIdentity(city);
    if (!state.any((e) => recentCityIdentity(e) == key)) return;
    final wasPinned = _pinned.contains(key);
    final removal = wasPinned
        ? _pinRemovals.detach(key, _pinned, (k) => k)
        : null;
    _pinned = wasPinned
        ? [
            for (final k in _pinned)
              if (k != key) k,
          ]
        : [..._pinned, key];
    final current = state.firstWhere((e) => recentCityIdentity(e) == key);
    final others = state.where((e) => recentCityIdentity(e) != key).toList();
    state = _arrange(wasPinned ? [current, ...others] : state);
    if (removal != null) {
      unawaited(
        offerRemovalUndo(
          ref,
          removal: removal,
          successMessage: ref
              .read(appLocalizationsProvider)
              .removalItemUnpinned,
          failureMessage: ref
              .read(appLocalizationsProvider)
              .removalCityUnpinFailed,
          restore: () {
            _pinned = _pinRemovals.restore(removal, _pinned, (k) => k);
            state = _arrange(state);
          },
          commit: () => _pinRemovals.commit(
            removal,
            _persist,
            isActive: () => ref.mounted,
          ),
        ),
      );
    } else {
      _pinRemovals.forget(key);
      await _persist();
    }
  }

  Future<void> record(GeoCity city) async {
    // Await the persisted load so this write can't be overwritten by it.
    await ready;
    final key = recentCityIdentity(city);
    // A lookup re-adds a removed place without restoring its old pin. A place
    // that was only unpinned keeps its pin removal, so the Unpin toast's Undo
    // still restores the pin.
    if (_removals.contains(key)) {
      _removals.forget(key);
      _pinRemovals.forget(key);
    }
    // Drop any prior entry for the same place (this updates lat/lon), then
    // put the freshly-resolved one on top. The prior entry may come from the
    // other geocoder, which spells the county differently; its pin moves to
    // the new identity.
    // A pinned place keeps its slot among the pins (_arrange puts it back).
    final same = state.where((e) => isSameRecentPlace(e, city)).toList();
    final sameKeys = {for (final e in same) recentCityIdentity(e)};
    if (_pinned.any(sameKeys.contains)) {
      final pins = <String>[];
      for (final k in _pinned) {
        final moved = sameKeys.contains(k) ? key : k;
        if (!pins.contains(moved)) pins.add(moved);
      }
      _pinned = pins;
    }
    final next = [city, ...state.where((e) => !same.contains(e))];
    state = _arrange(next);
    await _persist();
  }

  /// Puts the places in [order] (identity keys, the pinned first), as the
  /// shared pill editor reports a drag or a move.
  Future<void> reorder(List<String> order) async {
    await ready;
    final byKey = {for (final c in state) recentCityIdentity(c): c};
    final next = [
      for (final key in order) ?byKey[key],
      for (final c in state)
        if (!order.contains(recentCityIdentity(c))) c,
    ];
    _pinned = [
      for (final c in next)
        if (_pinned.contains(recentCityIdentity(c))) recentCityIdentity(c),
    ];
    state = _arrange(next);
    await _persist();
  }

  Future<void> remove(GeoCity city) async {
    await ready;
    final key = recentCityIdentity(city);
    if (_removals.contains(key) ||
        !state.any((c) => recentCityIdentity(c) == key)) {
      return;
    }
    final removal = _removals.detach(key, state, recentCityIdentity);
    final pinRemoval = _pinned.contains(key)
        ? _pinRemovals.detach(key, _pinned, (k) => k)
        : null;
    _pinned = [
      for (final k in _pinned)
        if (k != key) k,
    ];
    state = state.where((e) => recentCityIdentity(e) != key).toList();
    unawaited(
      offerRemovalUndo(
        ref,
        removal: removal,
        successMessage: ref.read(appLocalizationsProvider).removalItemRemoved,
        failureMessage: ref.read(appLocalizationsProvider).removalCityFailed,
        restore: () {
          if (pinRemoval != null) {
            _pinned = _pinRemovals.restore(pinRemoval, _pinned, (k) => k);
          }
          // Arranged again, as Lookup's list is: the pinned first and the
          // cap kept, whatever was pinned or looked up while the toast
          // showed (TOOLS-48 line 1).
          state = _arrange(
            _removals.restore(removal, state, recentCityIdentity),
          );
        },
        commit: () => _removals.commit(removal, () async {
          if (pinRemoval != null && pinRemoval.isPending) {
            await _pinRemovals.commit(
              pinRemoval,
              _persist,
              isActive: () => ref.mounted,
            );
          } else {
            await _persist();
          }
        }, isActive: () => ref.mounted),
      ),
    );
  }

  Future<void> _persist() async {
    final repo = ref.read(settingsRepoProvider);
    await repo.setString(
      _key,
      jsonEncode([
        for (final c in _removals.including(state, recentCityIdentity))
          c.toJson(),
      ]),
    );
    await repo.setString(
      _pinnedKey,
      jsonEncode(_pinRemovals.including(_pinned, (k) => k)),
    );
  }
}

final recentCitiesProvider =
    NotifierProvider<RecentCitiesNotifier, List<GeoCity>>(
      RecentCitiesNotifier.new,
    );

/// Groups the saved cities by country. If [order] is given, countries in it
/// come first (in that order); any remaining countries follow in insertion
/// order.
Map<String, List<CityChip>> groupCitiesByCountry(
  List<CityChip> cities, {
  List<String> order = const [],
}) {
  final map = <String, List<CityChip>>{};
  for (final c in cities) {
    (map[c.country] ??= []).add(c);
  }
  if (order.isEmpty) return map;
  final ordered = <String, List<CityChip>>{};
  for (final country in order) {
    if (map.containsKey(country)) ordered[country] = map[country]!;
  }
  for (final entry in map.entries) {
    ordered.putIfAbsent(entry.key, () => entry.value);
  }
  return ordered;
}

/// Remembers the last city the user viewed. Locations are only ever entered by
/// the user; the device's own location is never read.
class WeatherLocationService {
  WeatherLocationService(this._ref);
  final Ref _ref;

  static const _lastCityKey = 'weather.lastCity';

  Future<String?> lastCity() =>
      _ref.read(settingsRepoProvider).getString(_lastCityKey);

  Future<void> saveCity(String city) =>
      _ref.read(settingsRepoProvider).setString(_lastCityKey, city.trim());
}

final weatherLocationServiceProvider = Provider<WeatherLocationService>(
  (ref) => WeatherLocationService(ref),
);
