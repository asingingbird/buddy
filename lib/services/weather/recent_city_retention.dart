import '../../core/pinned_recents.dart';
import 'weather_openmeteo.dart';

/// Stable place identity: refined coordinates do not create another recent.
/// County distinguishes same-named places in the same region.
String recentCityIdentity(GeoCity city) =>
    '${city.name.toLowerCase()}|${city.county ?? ''}|${city.admin1 ?? ''}'
    '|${city.countryCode ?? city.country ?? ''}';

/// Degrees within which two same-named places are one place, as Photon's own
/// duplicate rule (`PhotonGeocoder._dupDegrees`).
const _samePlaceDegrees = 0.02;

/// Whether [a] and [b] are one place even when their identities differ: the
/// geocoders spell the county differently (Photon "Santa Clara", Open-Meteo
/// "Santa Clara County"), so the same name, region and country this close
/// together is the same place. A quick-pick city has no region, so a missing
/// one matches any: London picked and London searched are one place.
bool isSameRecentPlace(GeoCity a, GeoCity b) =>
    recentCityIdentity(a) == recentCityIdentity(b) ||
    (a.name.toLowerCase() == b.name.toLowerCase() &&
        (a.admin1 == null || b.admin1 == null || a.admin1 == b.admin1) &&
        (a.countryCode ?? a.country) == (b.countryCode ?? b.country) &&
        (a.lat - b.lat).abs() < _samePlaceDegrees &&
        (a.lon - b.lon).abs() < _samePlaceDegrees);

/// Pins keep their order and never lose a slot to the recent-place cap.
/// At least one unpinned place remains visible even when every slot is pinned.
(List<GeoCity>, List<String>) retainRecentCities(
  List<GeoCity> cities,
  List<String> pinKeys,
) => retainPinnedRecents(cities, pinKeys, recentCityIdentity, cap: 6);
