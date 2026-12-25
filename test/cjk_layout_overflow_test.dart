import 'dart:io';

import 'package:buddy/app/nav_bar_capacity.dart';
import 'package:buddy/app/nav_rail_button.dart';
import 'package:buddy/app/nav_registry.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/features/settings/about_settings_screen.dart';
import 'package:buddy/features/settings/backup_settings_screen.dart';
import 'package:buddy/features/settings/general_settings_screen.dart';
import 'package:buddy/features/settings/navigation_settings_screen.dart';
import 'package:buddy/features/settings/notifications_screen.dart';
import 'package:buddy/features/settings/settings_screen.dart';
import 'package:buddy/features/settings/voice_models_screen.dart';
import 'package:buddy/features/settings/voice_settings_screen.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/features/weather/weather_controller.dart';
import 'package:buddy/features/weather/weather_location.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/features/weather/weather_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/mock_fx_providers.dart';

/// path_provider stub, so a screen whose first frame reaches the app-support dir
/// resolves instead of throwing its load away.
///
/// Voice & Speech is the one that needed it: `_load()` awaits the speech
/// resolver, which reads the installed-model directory, and with no platform
/// implementation the whole future failed — the screen kept its spinner and every
/// row this test exists to measure was never built. An empty temp dir means
/// nothing is installed, which is the WIDEST content (the rows render their
/// "not installed" copy rather than a short model name).
class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

class _MockWeatherController extends WeatherController {
  @override
  WeatherState build() {
    return WeatherState(
      phase: WeatherPhase.done,
      city: 'London',
      report: WeatherReport(
        city: 'London',
        resolvedName: 'London, UK',
        localTimeAt: DateTime.utc(2026, 8, 3, 12, 0),
        unit: WeatherUnit.metric,
        current: const CurrentWeather(
          temp: 20,
          feelsLike: 22,
          condition: WeatherCondition.clearDay,
          humidity: 50,
          windSpeed: 10,
          uvIndex: 11,
          pressure: 1013,
          visibility: 10,
          dewPoint: 15,
        ),
        airQuality: const AirQuality(
          aqi: 175,
          category: 'Unhealthy',
          scale: AqiScale.us,
          dominantPollutant: 'PM2.5',
        ),
        sun: SunTimes(
          sunrise: '06:00',
          sunset: '20:00',
          sunriseAt: DateTime.utc(2026, 8, 3, 6, 0),
          sunsetAt: DateTime.utc(2026, 8, 3, 20, 0),
        ),
        sources: const [
          WeatherSource(title: 'Open-Meteo', url: 'https://open-meteo.com'),
        ],
        hourly: [
          HourlyEntry(
            time: '12:00',
            at: DateTime.utc(2026, 8, 3, 12, 0),
            temp: 20,
            condition: WeatherCondition.clearDay,
            precipProb: 0,
          ),
          HourlyEntry(
            time: '13:00',
            at: DateTime.utc(2026, 8, 3, 13, 0),
            temp: 21,
            condition: WeatherCondition.partlyCloudyDay,
            precipProb: 10,
          ),
        ],
        daily: [
          DailyEntry(
            date: '2026-08-03',
            at: DateTime.utc(2026, 8, 3),
            high: 102,
            low: -15,
            condition: WeatherCondition.clearDay,
            precipProb: 0,
          ),
          DailyEntry(
            date: '2026-08-04',
            at: DateTime.utc(2026, 8, 4),
            high: 23,
            low: 16,
            condition: WeatherCondition.cloudy,
            precipProb: 20,
          ),
        ],
      ),
    );
  }

  @override
  Future<void> fetch(String city, {CityChip? chip}) async {}
  @override
  Future<void> fetchAt(GeoCity place) async {}
  @override
  void clear() {}
  @override
  Future<void> toggleUnit() async {}
}

void main() {
  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  setUp(() {
    final dir = Directory.systemTemp.createTempSync('cjk_overflow');
    addTearDown(() => dir.delete(recursive: true));
    PathProviderPlatform.instance = _FakePathProvider(dir.path);
  });

  Widget buildHarness(
    ProviderContainer container,
    Widget child, {
    required double width,
    required double height,
    required double textScale,
    String locale = 'zh',
  }) {
    return l10nProviderHost(
      container,
      MediaQuery(
        data: MediaQueryData(
          size: Size(width, height),
          textScaler: TextScaler.linear(textScale),
        ),
        child: child,
      ),
      locale: Locale(locale),
      scaffold: false,
    );
  }

  /// Pumps [screen] at ONE size and asserts nothing overflowed.
  ///
  /// One size per call, and one `testWidgets` per call below, because a
  /// `RenderFlex` reports its overflow ONCE per render object and
  /// `takeException` returns only the first exception of the frame: re-pumping a
  /// second size into the same tree hides every overflow the first size already
  /// reported, and hides all but the first even within one size. A fresh tree per
  /// size is what makes each case an independent measurement.
  ///
  /// The surface is deliberately TALL. These screens are lazy `ListView`s, so on
  /// an 800px phone at a 1.5 text scale most rows are never built — the test then
  /// measures an empty viewport and passes without having looked at anything. A
  /// tall viewport builds every row, which is the point: the overflow under test
  /// is horizontal.
  Future<void> expectNoOverflow(
    WidgetTester tester,
    Widget screen,
    String name, {
    required double width,
    required double textScale,
    required String locale,
    List<dynamic>? extraOverrides,
  }) async {
    const height = 2400.0;
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        currencyControllerProvider.overrideWith(MockCurrencyController.new),
        fxHistoryControllerProvider.overrideWith(MockFxHistoryController.new),
        ...?extraOverrides?.cast(),
      ],
    );
    addTearDown(container.dispose);

    await tester.binding.setSurfaceSize(Size(width, height));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      buildHarness(
        container,
        screen,
        width: width,
        height: height,
        textScale: textScale,
        locale: locale,
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));

    // Something rendered. A screen whose async load failed shows a spinner and
    // nothing else, and would "pass" every overflow check by having no rows.
    expect(
      find.byType(Text),
      findsWidgets,
      reason:
          '$name rendered no text at ${width.toInt()}px ${textScale}x — its '
          'load never resolved, so an overflow check on it proves nothing',
    );
    expect(
      tester.takeException(),
      isNull,
      reason: '$name overflowed at ${width.toInt()}px ${textScale}x scale',
    );
  }

  /// The two phone widths, each as its own test.
  void screenCases(
    String name,
    Widget Function() screen, {
    List<dynamic>? extraOverrides,
  }) {
    for (final locale in ['zh', 'en']) {
      testWidgets('$name at 320px 1.3x ($locale)', (t) async {
        await expectNoOverflow(
          t,
          screen(),
          name,
          width: 320,
          textScale: 1.3,
          locale: locale,
          extraOverrides: extraOverrides,
        );
      });
      testWidgets('$name at 375px 1.5x ($locale)', (t) async {
        await expectNoOverflow(
          t,
          screen(),
          name,
          width: 375,
          textScale: 1.5,
          locale: locale,
          extraOverrides: extraOverrides,
        );
      });
    }
  }

  void weatherClippingCases() {
    for (final (width, textScale) in const [(320.0, 1.3), (375.0, 1.5)]) {
      testWidgets(
        'Weather daily headings do not clip at ${width}px ${textScale}x (en)',
        (tester) async {
          final db = AppDatabase(NativeDatabase.memory());
          addTearDown(db.close);

          final container = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              weatherControllerProvider.overrideWith(
                _MockWeatherController.new,
              ),
            ],
          );
          addTearDown(container.dispose);

          await tester.binding.setSurfaceSize(Size(width, 2400));
          addTearDown(() => tester.binding.setSurfaceSize(null));

          await tester.pumpWidget(
            buildHarness(
              container,
              const WeatherScreen(),
              width: width,
              height: 2400,
              textScale: textScale,
              locale: 'en',
            ),
          );
          await tester.pumpAndSettle();

          // Read off the heading's own paragraph, as laid out: no line limit
          // cut it short (an ellipsis or maxLines), and every line of it is
          // drawn inside the paragraph's box. A heading that may not wrap is
          // laid out wider than its box and clipped at the box's edge, which
          // a painter laid out again with the widget's maxLines (null here)
          // could not see.
          void expectNoClip(String text) {
            final finder = find.text(text);
            expect(finder, findsOneWidget);
            final p = tester.renderObject<RenderParagraph>(
              find.descendant(of: finder, matching: find.byType(RichText)),
            );
            final where = "'$text' in a cell ${p.size.width} wide";
            expect(p.didExceedMaxLines, isFalse, reason: '$where is cut short');
            final lines = p.getBoxesForSelection(
              TextSelection(baseOffset: 0, extentOffset: text.length),
            );
            expect(lines, isNotEmpty, reason: '$where draws nothing');
            for (final line in lines) {
              expect(
                line.right,
                lessThanOrEqualTo(p.size.width + 0.01),
                reason: '$where is drawn past its edge, so clipped',
              );
              expect(
                line.bottom,
                lessThanOrEqualTo(p.size.height + 0.01),
                reason: '$where is drawn below its box, so clipped',
              );
            }
          }

          expectNoClip('Today');
          expectNoClip('Tomorrow');
        },
      );
    }
  }

  for (final locale in ['en', 'zh']) {
    for (final width in [390.0, 1280.0]) {
      for (final textScale in [1.0, 1.6, 2.0]) {
        testWidgets(
          'longest real $locale launcher label stays inside at $width/$textScale',
          (tester) async {
            await tester.binding.setSurfaceSize(Size(width, 800));
            addTearDown(() => tester.binding.setSurfaceSize(null));
            final semantics = tester.ensureSemantics();
            try {
              late String longest;
              late NavBarMetrics metrics;
              await tester.pumpWidget(
                l10nHost(
                  MediaQuery(
                    data: MediaQueryData(
                      size: Size(width, 800),
                      textScaler: TextScaler.linear(textScale),
                    ),
                    child: Builder(
                      builder: (context) {
                        final style = Theme.of(context).textTheme.labelSmall!;
                        final l10n = AppLocalizations.of(context);
                        final labels = [
                          for (final d in navRegistry) navLabelOf(l10n, d),
                        ];
                        longest = labels.first;
                        var widest = 0.0;
                        for (final label in labels) {
                          final painter = TextPainter(
                            text: TextSpan(
                              text: label,
                              style: NavBarMetrics.labelStyle(style),
                            ),
                            textDirection: Directionality.of(context),
                            textScaler: MediaQuery.textScalerOf(context),
                          )..layout();
                          if (painter.width > widest) {
                            widest = painter.width;
                            longest = label;
                          }
                          painter.dispose();
                        }
                        metrics = NavBarMetrics.measure(
                          labels: labels,
                          style: style,
                          textScaler: MediaQuery.textScalerOf(context),
                          textDirection: Directionality.of(context),
                        );
                        // Deliberately omit size: standalone buttons must measure
                        // their own labels, not rely on the shell rescuing them.
                        return Center(
                          child: NavRailButton(
                            item: NavItem(
                              id: 'test',
                              icon: Icons.home,
                              activeIcon: Icons.home_filled,
                              label: longest,
                              selected: true,
                              onTap: () {},
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  locale: Locale(locale),
                  scaffold: true,
                ),
              );
              await tester.pump();
              expect(tester.takeException(), isNull);
              final label = find.text(longest);
              final text = tester.widget<Text>(label);
              expect(text.style!.fontSize, kLauncherLabelFontSize);
              expect(text.maxLines, 1);
              expect(text.softWrap, isFalse);
              final buttonRect = tester.getRect(find.byType(InkWell));
              final labelRect = tester.getRect(label);
              final painter = TextPainter(
                text: TextSpan(text: longest, style: text.style),
                textDirection: Directionality.of(tester.element(label)),
                textScaler: MediaQuery.textScalerOf(tester.element(label)),
                maxLines: 1,
              )..layout();
              expect(painter.width, lessThanOrEqualTo(labelRect.width));
              painter.dispose();
              expect(buttonRect.contains(labelRect.topLeft), isTrue);
              expect(buttonRect.contains(labelRect.bottomRight), isTrue);
              // A standalone button is as wide as its label and as tall as its
              // icon and label need, not a square (APP-17.3).
              expect(buttonRect.width, metrics.buttonWidth);
              expect(buttonRect.height, metrics.buttonHeight);
              final accessibleButton = find.descendant(
                of: find.byType(NavRailButton),
                matching: find.byWidgetPredicate(
                  (widget) =>
                      widget is Semantics && widget.properties.label == longest,
                ),
              );
              expect(accessibleButton, findsOneWidget);
              expect(
                tester.getSemantics(accessibleButton),
                matchesSemantics(
                  label: longest,
                  isButton: true,
                  hasSelectedState: true,
                  isSelected: true,
                  hasTapAction: true,
                ),
              );
            } finally {
              semantics.dispose();
            }
          },
        );
      }
    }
  }

  test('short labels grow the button for vertical accessibility scale', () {
    const style = TextStyle(fontSize: 12, height: 1);
    final metrics = NavBarMetrics.measure(
      labels: const ['AI'],
      style: style,
      textScaler: const TextScaler.linear(3),
    );

    expect(metrics.buttonHeight, greaterThanOrEqualTo(24 + 2 + 36));
  });

  test('label measurement accepts the ambient text direction', () {
    final rtl = NavBarMetrics.measure(
      labels: const ['ترجمة'],
      style: const TextStyle(fontSize: 18),
      textScaler: TextScaler.noScaling,
      textDirection: TextDirection.rtl,
    );
    expect(rtl.buttonWidth, greaterThanOrEqualTo(56));
  });

  group('CJK Layout Overflow Test per Screen', () {
    screenCases('SettingsScreen', SettingsScreen.new);
    screenCases('GeneralSettingsScreen', GeneralSettingsScreen.new);
    screenCases('VoiceSettingsScreen', VoiceSettingsScreen.new);
    screenCases(
      'VoiceModelsSection',
      () => const Scaffold(body: VoiceModelsSection()),
      extraOverrides: [
        speechCatalogProvider.overrideWith(
          (ref) => Future.value(<CatalogEntry>[]),
        ),
      ],
    );
    screenCases('NavigationSettingsScreen', NavigationSettingsScreen.new);
    screenCases('AboutSettingsScreen', AboutSettingsScreen.new);
    screenCases('BackupSettingsScreen', BackupSettingsScreen.new);
    screenCases('NotificationsScreen', NotificationsScreen.new);
    screenCases('TranslateScreen', TranslateScreen.new);
    screenCases('ConvertScreen', ConvertScreen.new);
    screenCases('CallScreen', CallScreen.new);
    screenCases('OcrScreen', OcrScreen.new);
    screenCases('DrawScreen', DrawScreen.new);
    screenCases('ScribeScreen', ScribeScreen.new);
    screenCases('DictionaryScreen', DictionaryScreen.new);
    screenCases('ProvidersScreen', ProvidersScreen.new);
    screenCases(
      'WeatherScreen',
      WeatherScreen.new,
      extraOverrides: [
        weatherControllerProvider.overrideWith(_MockWeatherController.new),
      ],
    );

    weatherClippingCases();
  });
}
