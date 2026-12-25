import 'dart:async';
import 'dart:io';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/weather/weather_aqi_sheet.dart';
import 'package:buddy/features/weather/weather_controller.dart';
import 'package:buddy/features/weather/weather_panel.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/features/weather/weather_screen.dart';
import 'package:buddy/features/weather/weather_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:buddy/services/weather/weather_waqi.dart';
import 'package:buddy/ui/theme.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'support/memory_key_store.dart';
import 'support/tooltip_finder.dart';
import 'support/weather_reports.dart';

class _FakeOpenMeteoClient extends OpenMeteoClient {
  _FakeOpenMeteoClient({this.withAqi = true}) : super(Dio());
  final bool withAqi;
  int calls = 0;
  Completer<void>? gate;

  @override
  Future<WeatherReports?> fetchReports(
    GeoCity place, {
    LlmCancelToken? cancel,
  }) async {
    calls++;
    if (gate case final gate?) await gate.future;
    return bothUnits(
      (unit) => WeatherReport(
        city: place.name,
        unit: unit,
        current: const CurrentWeather(temp: 20),
        airQuality: withAqi
            ? const AirQuality(
                aqi: 55,
                category: 'Moderate',
                scale: AqiScale.us,
              )
            : null,
        sources: const [
          WeatherSource(title: 'Open-Meteo', url: 'https://open-meteo.com'),
        ],
      ),
    );
  }
}

class _FakeWaqiClient extends WaqiClient {
  _FakeWaqiClient(this._token, {this.shouldReject = false})
    : super(Dio(), _token);
  final String _token;
  final bool shouldReject;
  int calls = 0;

  @override
  bool get isConfigured => _token.trim().isNotEmpty;

  @override
  Future<AirQuality?> fetch(
    double lat,
    double lon, {
    LlmCancelToken? cancel,
  }) async {
    calls++;
    if (shouldReject) throw const WaqiTokenRejected();
    return const AirQuality(aqi: 25, category: 'Good', scale: AqiScale.us);
  }
}

void main() {
  testWidgets('the token sheet scrolls to Save in a short window', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.binding.setSurfaceSize(const Size(360, 420));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(MemoryKeyStore.of(db)),
        ],
        child: MaterialApp(
          theme: AppTheme.light(themeSize: 12),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.6)),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => AqiSettingsSheet.show(context),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'no overflow');

    final save = find.text(l10n.actionSave);
    await tester.scrollUntilVisible(
      save,
      50,
      scrollable: find
          .ancestor(of: save, matching: find.byType(Scrollable))
          .first,
    );
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text(l10n.weatherTokenLabel), findsNothing, reason: 'saved');
  });

  testWidgets('(a) cities page no longer has the AQI leaf button', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(MemoryKeyStore.of(db)),
        ],
        child: const MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: WeatherScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    expect(find.byIcon(Icons.eco_outlined), findsNothing);
    expect(findTooltip(l10n.weatherAirQualitySource), findsNothing);
  });

  testWidgets(
    '(b) Air quality item shows "Estimate" chip with a theme notice dot when no token, opens sheet on tap',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      const report = WeatherReport(
        city: 'San Francisco',
        unit: WeatherUnit.metric,
        airQuality: AirQuality(aqi: 42, scale: AqiScale.us),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            secureKeyStoreProvider.overrideWithValue(MemoryKeyStore.of(db)),
          ],
          child: MaterialApp(
            theme: AppTheme.light(themeSize: 12),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: WeatherPanel(
                report: report,
                onRefresh: () {},
                onToggleUnit: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Shows "Estimate" chip
      expect(find.text('Estimate'), findsOneWidget);
      // A missing token uses the theme's notice/tertiary dot.
      final scheme = Theme.of(
        tester.element(find.byType(WeatherPanel)),
      ).colorScheme;
      final dot = tester.widget<Container>(
        find.byWidgetPredicate(
          (w) =>
              w is Container &&
              w.decoration is BoxDecoration &&
              (w.decoration as BoxDecoration).color == scheme.tertiary,
        ),
      );
      expect(dot, isNotNull);

      // Tooltip is the warning tooltip
      final tooltip = tester.widget<Tooltip>(
        find.byWidgetPredicate(
          (w) =>
              w is Tooltip &&
              w.message ==
                  'Computed estimate. Add a free WAQI token for air quality readings.',
        ),
      );
      expect(tooltip, isNotNull);

      // Tapping opens the AQI settings sheet
      await tester.tap(find.text('Estimate'));
      await tester.pumpAndSettle();
      expect(find.byType(AqiSettingsSheet), findsOneWidget);
    },
  );

  testWidgets(
    '(c) choosing WAQI + saving a token switches chip to "Stations" and refetches using WAQI',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final om = _FakeOpenMeteoClient();

      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(MemoryKeyStore.of(db)),
          openMeteoClientProvider.overrideWithValue(om),
          waqiClientProvider.overrideWith((ref) {
            final token = ref.watch(waqiTokenProvider);
            return _FakeWaqiClient(token);
          }),
        ],
      );
      addTearDown(container.dispose);

      const place = GeoCity(name: 'Paris', lat: 48.85, lon: 2.35);
      final ctl = container.read(weatherControllerProvider.notifier);
      await ctl.fetchAt(place);

      // Initial fetch had no token, source was Open-Meteo
      expect(
        container.read(weatherControllerProvider).report?.isStationAirQuality,
        isFalse,
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(themeSize: 12),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) {
                  final state = ref.watch(weatherControllerProvider);
                  return WeatherPanel(
                    report: state.report!,
                    onRefresh: () =>
                        ref.read(weatherControllerProvider.notifier).refresh(),
                    onToggleUnit: () => ref
                        .read(weatherControllerProvider.notifier)
                        .toggleUnit(),
                    onOpenAqiSettings: () => AqiSettingsSheet.show(context),
                    hasWaqiToken: ref
                        .watch(waqiTokenProvider)
                        .trim()
                        .isNotEmpty,
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Estimate'), findsOneWidget);

      // Tap to open sheet
      await tester.tap(find.text('Estimate'));
      await tester.pumpAndSettle();

      // Select WAQI
      await tester.tap(find.text('WAQI'));
      await tester.pumpAndSettle();

      // Enter token
      await tester.enterText(find.byType(TextField), 'valid-token');
      await tester.pumpAndSettle();

      // Save
      final save = find.text('Save');
      await tester.scrollUntilVisible(
        save,
        50,
        scrollable: find
            .ancestor(of: save, matching: find.byType(Scrollable))
            .first,
      );
      await tester.tap(save);
      await tester.pumpAndSettle();

      // Now chip switches to "Stations"
      expect(find.text('Stations'), findsOneWidget);
      expect(
        container.read(weatherControllerProvider).report?.isStationAirQuality,
        isTrue,
      );
    },
  );

  testWidgets(
    '(d) a rejected token shows the theme error-dot state and keeps the estimate',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final om = _FakeOpenMeteoClient();

      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(MemoryKeyStore.of(db)),
          openMeteoClientProvider.overrideWithValue(om),
          waqiClientProvider.overrideWith(
            (ref) => _FakeWaqiClient('bad-token', shouldReject: true),
          ),
        ],
      );
      addTearDown(container.dispose);

      const place = GeoCity(name: 'Tokyo', lat: 35.68, lon: 139.76);
      final ctl = container.read(weatherControllerProvider.notifier);
      await container.read(waqiTokenProvider.notifier).set('bad-token');
      await container
          .read(airQualitySourceProvider.notifier)
          .set(AirQualitySource.waqi);
      await ctl.fetchAt(place);

      final report = container.read(weatherControllerProvider).report!;
      expect(report.waqiTokenRejected, isTrue);
      expect(report.isStationAirQuality, isFalse);
      expect(report.airQuality?.aqi, 55); // Keeps Open-Meteo's estimate

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(themeSize: 12),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: WeatherPanel(
                report: report,
                onRefresh: () {},
                onToggleUnit: () {},
                hasWaqiToken: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Shows "Estimate" chip with the theme's error dot.
      expect(find.text('Estimate'), findsOneWidget);
      final scheme = Theme.of(
        tester.element(find.byType(WeatherPanel)),
      ).colorScheme;
      final errorDot = find.byWidgetPredicate(
        (w) =>
            w is Container &&
            w.decoration is BoxDecoration &&
            (w.decoration as BoxDecoration).color == scheme.error,
      );
      expect(errorDot, findsOneWidget);

      // Tooltip explains the rejection and estimate fallback.
      final tooltip = tester.widget<Tooltip>(
        find.byWidgetPredicate(
          (w) =>
              w is Tooltip &&
              w.message == 'WAQI token rejected — showing the estimate.',
        ),
      );
      expect(tooltip, isNotNull);
    },
  );

  test(
    'the air quality source choice persists and defaults correctly',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      ProviderContainer makeC() => ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(MemoryKeyStore.of(db)),
        ],
      );

      // Fresh install without token -> default is openMeteo
      final c1 = makeC();
      await c1.read(airQualitySourceProvider.notifier).ready;
      expect(c1.read(airQualitySourceProvider), AirQualitySource.openMeteo);

      // Explicitly set to waqi
      await c1
          .read(airQualitySourceProvider.notifier)
          .set(AirQualitySource.waqi);
      c1.dispose();

      // Restart app with same db -> restores waqi
      final c2 = makeC();
      await c2.read(airQualitySourceProvider.notifier).ready;
      expect(c2.read(airQualitySourceProvider), AirQualitySource.waqi);

      // Set to openMeteo
      await c2
          .read(airQualitySourceProvider.notifier)
          .set(AirQualitySource.openMeteo);
      c2.dispose();

      // Restart app -> restores openMeteo
      final c3 = makeC();
      await c3.read(airQualitySourceProvider.notifier).ready;
      expect(c3.read(airQualitySourceProvider), AirQualitySource.openMeteo);
      c3.dispose();

      // Set a token without setting source
      final c4 = makeC();
      await c4.read(waqiTokenProvider.notifier).set('existing-token');
      await c4.read(settingsRepoProvider).remove('weather.aqiSource');
      c4.dispose();

      final c5 = makeC();
      await c5.read(airQualitySourceProvider.notifier).ready;
      expect(c5.read(airQualitySourceProvider), AirQualitySource.waqi);
      c5.dispose();
    },
  );
  testWidgets(
    'unavailable AQI still opens source sheet and explains rejected token',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final om = _FakeOpenMeteoClient(withAqi: false);
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(MemoryKeyStore.of(db)),
          openMeteoClientProvider.overrideWithValue(om),
          waqiClientProvider.overrideWithValue(
            _FakeWaqiClient('bad', shouldReject: true),
          ),
        ],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      await c.read(waqiTokenProvider.notifier).set('bad');
      await c
          .read(airQualitySourceProvider.notifier)
          .set(AirQualitySource.waqi);
      final ctl = c.read(weatherControllerProvider.notifier);
      await ctl.fetchAt(const GeoCity(name: 'Paris', lat: 48.85, lon: 2.35));
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Builder(
                builder: (context) => WeatherPanel(
                  report: c.read(weatherControllerProvider).report!,
                  onRefresh: () {},
                  onToggleUnit: () {},
                  onOpenAqiSettings: () => AqiSettingsSheet.show(context),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(find.text(l10n.weatherAirQuality), findsOneWidget);
      await tester.tap(find.text(l10n.weatherAirQuality));
      await tester.pumpAndSettle();
      expect(find.text(l10n.weatherAqiTooltipTokenRejected), findsOneWidget);
      expect(findTooltip(l10n.weatherShowToken), findsOneWidget);
      await tester.tap(findTooltip(l10n.weatherShowToken));
      await tester.pump();
      expect(findTooltip(l10n.weatherHideToken), findsOneWidget);
    },
  );

  testWidgets('AQI Save closes before the refresh network finishes', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final om = _FakeOpenMeteoClient();
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(MemoryKeyStore.of(db)),
        openMeteoClientProvider.overrideWithValue(om),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    await c
        .read(weatherControllerProvider.notifier)
        .fetchAt(const GeoCity(name: 'Paris', lat: 48.85, lon: 2.35));
    om.gate = Completer<void>();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => AqiSettingsSheet.show(context),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    await tester.ensureVisible(find.text(l10n.actionSave));
    await tester.tap(find.text(l10n.actionSave));
    await tester.pumpAndSettle();
    expect(find.byType(AqiSettingsSheet), findsNothing);
    expect(om.gate!.isCompleted, isFalse);
    expect(om.calls, 2);
    om.gate!.complete();
    await tester.pumpAndSettle();
  });

  // Save when the key store refuses the token, or the source can't be
  // saved: "Could not save the setting." / “未能保存该设置。”, kept in
  // Notifications, the sheet open with the token typed so Save can be tried
  // again, and what Weather uses is what was saved before (owner,
  // 2026-12-01, WEATHER-TOKEN.3 A).
  for (final locale in const [Locale('en'), Locale('zh')]) {
    for (final refused in const ['token', 'source']) {
      testWidgets('(${locale.languageCode}) Save whose $refused is refused '
          'says so and keeps the sheet open', (tester) async {
        final l10n = lookupAppLocalizations(locale);
        final db = AppDatabase(NativeDatabase.memory());
        final keys = _RefusingKeys();
        final settings = _FailingSettings(db);
        final om = _FakeOpenMeteoClient();
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            settingsRepoProvider.overrideWithValue(settings),
            secureKeyStoreProvider.overrideWithValue(keys),
            // The app's language, which words the notice.
            appLocalizationsProvider.overrideWithValue(l10n),
            openMeteoClientProvider.overrideWithValue(om),
            waqiClientProvider.overrideWith(
              (ref) => _FakeWaqiClient(ref.watch(waqiTokenProvider)),
            ),
          ],
        );
        await c.read(waqiTokenProvider.notifier).set('waqi-old');
        await c
            .read(airQualitySourceProvider.notifier)
            .set(AirQualitySource.openMeteo);
        await c
            .read(weatherControllerProvider.notifier)
            .fetchAt(const GeoCity(name: 'Paris', lat: 48.85, lon: 2.35));
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: c,
            child: MaterialApp(
              locale: locale,
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    onPressed: () => AqiSettingsSheet.show(context),
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(AirQualitySource.waqiName));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'waqi-new');
        await tester.pumpAndSettle();
        keys.refusing = refused == 'token';
        settings.failing = refused == 'source';

        final save = find.text(l10n.actionSave);
        await tester.ensureVisible(save);
        await tester.tap(save);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'no error escapes');
        expect(
          [for (final n in c.read(notificationServiceProvider)) n.message],
          [l10n.settingSaveFailed],
        );
        expect(find.byType(AqiSettingsSheet), findsOneWidget);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          'waqi-new',
        );
        // What was saved before is what Weather uses: a refused token never
        // reaches WAQI. A token the key store took is in use; the source
        // that failed is not.
        expect(
          c.read(waqiTokenProvider),
          refused == 'token' ? 'waqi-old' : 'waqi-new',
        );
        expect(c.read(waqiClientProvider), isA<_FakeWaqiClient>());
        expect(
          (c.read(waqiClientProvider) as _FakeWaqiClient)._token,
          c.read(waqiTokenProvider),
        );
        expect(c.read(airQualitySourceProvider), AirQualitySource.openMeteo);
        expect(await settings.getString('weather.aqiSource'), 'openMeteo');
        expect(keys.values.values, [
          refused == 'token' ? 'waqi-old' : 'waqi-new',
        ]);
        expect(om.calls, 1, reason: 'nothing refetched');

        // Save works again once the store takes it.
        keys.refusing = false;
        settings.failing = false;
        await tester.tap(save);
        await tester.pumpAndSettle();
        expect(find.byType(AqiSettingsSheet), findsNothing);
        expect(c.read(waqiTokenProvider), 'waqi-new');
        expect(c.read(airQualitySourceProvider), AirQualitySource.waqi);
        expect(c.read(notificationServiceProvider), hasLength(1));

        await tester.pumpWidget(const SizedBox());
        c.dispose();
        await tester.runAsync(db.close);
      });
    }
  }
}

/// A key store that refuses to save while [refusing], as one that can't
/// write its file does.
class _RefusingKeys extends MemoryKeyStore {
  var refusing = false;

  @override
  Future<void> write(String keyRef, String secret) async {
    if (refusing) throw const FileSystemException('Cannot write', 'keys');
    return super.write(keyRef, secret);
  }

  @override
  Future<void> delete(String keyRef) async {
    if (refusing) throw const FileSystemException('Cannot write', 'keys');
    return super.delete(keyRef);
  }
}

/// Settings whose writes throw while [failing], as a full disk's.
class _FailingSettings extends SettingsRepo {
  _FailingSettings(super.db);

  var failing = false;

  @override
  Future<void> setString(String key, String value) async {
    if (failing) throw const FileSystemException('disk full');
    return super.setString(key, value);
  }
}
