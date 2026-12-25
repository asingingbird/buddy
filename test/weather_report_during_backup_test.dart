// A Weather report the service has given shows at once while a Back up or
// Restore holds its token: the place's Recent shortcut, a settings write
// that waits for the backup, is saved after it (TOOLS-54 line 3).
import 'dart:convert';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/weather/weather_controller.dart';
import 'package:buddy/features/weather/weather_location.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/features/weather/weather_settings.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _place = GeoCity(name: 'Springfield', lat: 39.8, lon: -89.65);

class _Meteo extends OpenMeteoClient {
  _Meteo() : super(Dio());

  @override
  Future<WeatherReports?> fetchReports(
    GeoCity place, {
    LlmCancelToken? cancel,
  }) async {
    WeatherReport r(WeatherUnit u) => WeatherReport(
      city: place.name,
      unit: u,
      current: const CurrentWeather(temp: 20, humidity: 50),
    );
    return WeatherReports(
      metric: r(WeatherUnit.metric),
      imperial: r(WeatherUnit.imperial),
    );
  }
}

/// Settings whose write of the Recent places fails (a full disk).
class _RecentWriteFails extends SettingsRepo {
  _RecentWriteFails(super.db);

  @override
  Future<void> setString(String key, String value) {
    if (key == 'weather.recentCities') {
      return Future.error(Exception('disk full'));
    }
    return super.setString(key, value);
  }
}

Future<void> _settle() async {
  for (var i = 0; i < 30; i++) {
    await pumpEventQueue();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() async {
    ActivityRegistry.instance.reset();
    await db.close();
  });

  Future<ProviderContainer> weather({SettingsRepo? settings}) async {
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        openMeteoClientProvider.overrideWithValue(_Meteo()),
        if (settings != null) settingsRepoProvider.overrideWithValue(settings),
      ],
    );
    addTearDown(c.dispose);
    // Weather's own settings, read before the backup starts.
    await c.read(weatherUnitProvider.notifier).ready;
    await c.read(waqiTokenProvider.notifier).ready;
    await c.read(airQualitySourceProvider.notifier).ready;
    await c.read(recentCitiesProvider.notifier).ready;
    return c;
  }

  test('the report shows while a Back up holds its token, and the place '
      'joins Recent once it ends', () async {
    final c = await weather();
    final backup = ActivityRegistry.instance.beginExclusive(Activity.backup)!;

    final done = c.read(weatherControllerProvider.notifier).fetchAt(_place);
    await _settle();
    final during = c.read(weatherControllerProvider);
    expect(during.phase, WeatherPhase.done);
    expect(during.report?.city, 'Springfield');
    await done;
    expect(
      await SettingsRepo(db).getString('weather.recentCities'),
      isNull,
      reason: 'settings writes wait for the backup',
    );

    backup.release();
    await _settle();
    final recent =
        jsonDecode((await SettingsRepo(db).getString('weather.recentCities'))!)
            as List;
    expect([for (final p in recent) (p as Map)['name']], ['Springfield']);
    expect(c.read(recentCitiesProvider).single.name, 'Springfield');
  });

  test('a Recent place that cannot be saved leaves the report shown and '
      'says so', () async {
    final c = await weather(settings: _RecentWriteFails(db));

    await c.read(weatherControllerProvider.notifier).fetchAt(_place);
    await _settle();

    final shown = c.read(weatherControllerProvider);
    expect(shown.phase, WeatherPhase.done);
    expect(shown.report?.city, 'Springfield');
    expect(
      c
          .read(notificationServiceProvider)
          .where((n) => n.level == NotificationLevel.error),
      hasLength(1),
    );
  });
}
