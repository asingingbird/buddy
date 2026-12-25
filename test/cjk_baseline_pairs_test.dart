import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_settings.dart' show CallLevel;
import 'package:buddy/features/call/call_voices.dart';
import 'package:buddy/features/call/pronunciation_critic.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/features/providers/probe_progress_button.dart';
import 'package:buddy/features/settings/notifications_screen.dart';
import 'package:buddy/features/weather/weather_panel.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/mock_fx_providers.dart';
import 'support/real_fonts.dart';

/// Text side by side sits on one baseline (owner, 2026-11-14, on CALL-42.1):
/// a Chinese line takes the taller ascent and descent of the Chinese font, so
/// in a row that centres each box on its own, 发音 sat 1.2 px below its
/// 82/100 at OS text ×1 and 2.4 px at ×2. Measured with the fonts a phone
/// draws with (support/real_fonts.dart).
///
/// Call's Pronunciation and Grammar chips (label and score, also where the
/// label is drawn smaller to fit), Convert's Rate history header, the Stop
/// and percent of a running test, a voice's row, Weather's feels-like line
/// and daily rows, and the notification centre's title and time.
const _zh = Locale('zh');
const _en = Locale('en');

/// The global y of the alphabetic baseline of [text]'s first line.
double _baseline(WidgetTester tester, Finder text) {
  final p = tester.renderObject<RenderParagraph>(text);
  final painter = TextPainter(
    text: p.text,
    textAlign: p.textAlign,
    textDirection: p.textDirection,
    textScaler: p.textScaler,
    maxLines: p.maxLines,
    locale: p.locale,
    strutStyle: p.strutStyle,
    textWidthBasis: p.textWidthBasis,
    textHeightBehavior: p.textHeightBehavior,
  )..layout(maxWidth: p.softWrap ? p.constraints.maxWidth : double.infinity);
  final local = painter.computeLineMetrics().first.baseline;
  painter.dispose();
  return MatrixUtils.transformPoint(
    p.getTransformTo(null),
    Offset(0, local),
  ).dy;
}

void _sameBaseline(WidgetTester tester, Finder a, Finder b, String what) {
  expect(
    _baseline(tester, b),
    closeTo(_baseline(tester, a), 0.5),
    reason: '$what: the two texts should sit on one baseline',
  );
}

void _view(WidgetTester tester, double width, double scale) {
  tester.view.physicalSize = Size(width, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

const _turns = [
  CallTurn(
    id: 'retry',
    role: Role.user,
    text: 'I want order a coffee, please.',
    pronCritique: PronCritique(
      words: [],
      overall: 'Clear overall.',
      score: 82,
      level: CallLevel.intermediate,
    ),
    grammarFailed: true,
    grammarError: 'call.grammar:interrupted',
  ),
  CallTurn(
    id: 'scored',
    role: Role.user,
    text: 'I goed to the museum.',
    pronCritique: PronCritique(
      words: [],
      overall: 'Clear overall.',
      score: 75,
      level: CallLevel.intermediate,
    ),
    reviewed: true,
    grammarScore: 85,
    correction: 'I went to the museum.',
  ),
];

void main() {
  setUpAll(() async {
    await loadRealFonts(materialIcons: true);
    final weather = FontLoader('WeatherIcons')
      ..addFont(
        Future.value(
          ByteData.sublistView(
            File('assets/fonts/weathericons.ttf').readAsBytesSync(),
          ),
        ),
      );
    await weather.load();
  });

  for (final locale in [_zh, _en]) {
    final l10n = lookupAppLocalizations(locale);
    for (final width in [390.0, 320.0]) {
      for (final scale in [1.0, 2.0]) {
        testWidgets('Call chips, ${locale.languageCode}, ${width.toInt()} px, '
            'OS text ×$scale', (tester) async {
          _view(tester, width, scale);
          final db = AppDatabase(NativeDatabase.memory());
          addTearDown(db.close);
          await tester.pumpWidget(
            ProviderScope(
              overrides: [appDatabaseProvider.overrideWithValue(db)],
              child: l10nHost(
                Scaffold(
                  backgroundColor: AppColors.canvas(Brightness.dark),
                  body: ListView(
                    padding: const EdgeInsets.all(AppSpacing.md),
                    children: [
                      for (final t in _turns)
                        CallBubble(key: ValueKey(t.id), turn: t),
                    ],
                  ),
                ),
                locale: locale,
                theme: AppTheme.dark(),
              ),
            ),
          );
          await tester.pumpAndSettle();
          Finder inTurn(String id, String text) => find.descendant(
            of: find.byKey(ValueKey(id)),
            matching: find.text(text),
          );
          for (final (id, score) in [('retry', 82), ('scored', 75)]) {
            _sameBaseline(
              tester,
              inTurn(id, l10n.callPronunciation),
              inTurn(id, l10n.callPronScoreValue(score)),
              'Pronunciation and its score',
            );
          }
          _sameBaseline(
            tester,
            inTurn('scored', l10n.callGrammar),
            inTurn('scored', '85'),
            'Grammar and its score',
          );
        });
      }
    }

    for (final scale in [1.0, 2.0]) {
      testWidgets('Convert\'s Rate history header, ${locale.languageCode}, '
          'OS text ×$scale', (tester) async {
        _view(tester, 390, scale);
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            currencyControllerProvider.overrideWith(MockCurrencyController.new),
            fxHistoryControllerProvider.overrideWith(
              MockFxHistoryController.new,
            ),
          ],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            const ConvertScreen(),
            locale: locale,
            theme: AppTheme.light(),
          ),
        );
        await tester.pump(const Duration(milliseconds: 500));
        _sameBaseline(
          tester,
          find.text(l10n.convertRateHistory),
          find.text('USD→EUR'),
          'Rate history and its pair',
        );
        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('a running test\'s Stop and percent, a voice\'s row, '
          '${locale.languageCode}, OS text ×$scale', (tester) async {
        _view(tester, 390, scale);
        await tester.pumpWidget(
          l10nHost(
            Column(
              children: [
                ProbeProgressButton(
                  label: 'Test',
                  onPressed: null,
                  percent: 42,
                  onStop: () {},
                ),
                const CallVoice(
                  sid: 2,
                  name: 'Bella',
                  gender: CallVoiceGender.female,
                  region: CallVoiceRegion.us,
                  grade: CallVoiceGrade.a,
                ).row(l10n, const TextStyle()),
              ],
            ),
            locale: locale,
            theme: AppTheme.light(),
            scaffold: true,
          ),
        );
        await tester.pumpAndSettle();
        _sameBaseline(
          tester,
          find.text(l10n.actionStop),
          find.text('42%'),
          'Stop and its percent',
        );
        final name = find.byWidgetPredicate(
          (w) => w is RichText && w.text.toPlainText().startsWith('Bella'),
        );
        _sameBaseline(
          tester,
          find.text(l10n.callVoiceGenderFemale),
          name,
          'a voice\'s gender and name',
        );
      });

      testWidgets('Weather\'s feels-like line and daily rows, '
          '${locale.languageCode}, OS text ×$scale', (tester) async {
        _view(tester, 390, scale);
        final now = DateTime(2026, 11, 11, 15, 7);
        await tester.pumpWidget(
          l10nHost(
            WeatherPanel(
              report: WeatherReport(
                city: 'London',
                localTimeAt: now,
                current: const CurrentWeather(
                  temp: 12,
                  feelsLike: 10,
                  condition: WeatherCondition.rain,
                  humidity: 81,
                  windSpeed: 19,
                  uvIndex: 1,
                  pressure: 1004,
                ),
                hourly: [
                  HourlyEntry(
                    time: '3 PM',
                    at: now,
                    temp: 12,
                    condition: WeatherCondition.rain,
                  ),
                ],
                daily: [
                  DailyEntry(
                    date: 'Today',
                    at: DateTime(2026, 11, 11),
                    high: 14,
                    low: 8,
                    condition: WeatherCondition.rain,
                  ),
                  DailyEntry(
                    date: 'Thu',
                    at: DateTime(2026, 11, 12),
                    high: 15,
                    low: 9,
                    condition: WeatherCondition.clearDay,
                    precipProb: 80,
                  ),
                ],
              ),
              onRefresh: () {},
              onToggleUnit: () {},
            ),
            locale: locale,
            theme: AppTheme.light(),
            scaffold: true,
          ),
        );
        await tester.pumpAndSettle();
        // At OS text ×2 in English the high and low go under it.
        final feels = find.text(l10n.weatherFeelsLikeValue('10°'));
        final high = find.text('14°').first;
        if (tester.getRect(feels).bottom > tester.getRect(high).top) {
          _sameBaseline(tester, feels, high, 'feels like and today\'s high');
        }
        final tomorrow = find.text(l10n.weatherTomorrow);
        // At OS text ×2 in English "Tomorrow" takes two lines, its figures
        // centred on both.
        if (tester.getSize(tomorrow).height <=
            tester.getSize(find.text('9°')).height) {
          for (final figure in [' 80%', '9°', '15°']) {
            _sameBaseline(
              tester,
              tomorrow,
              find.text(figure),
              'a day and its $figure',
            );
          }
        }
      });

      testWidgets('the notification centre\'s title and time, '
          '${locale.languageCode}, OS text ×$scale', (tester) async {
        _view(tester, 390, scale);
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            notificationServiceProvider.overrideWith(
              () => _Seeded([
                AppNotification(
                  id: 1,
                  message: 'Failed to download: HTTP 502',
                  level: NotificationLevel.error,
                  at: DateTime.now().subtract(const Duration(minutes: 4)),
                ),
              ]),
            ),
          ],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            const NotificationsScreen(),
            locale: locale,
            theme: AppTheme.light(),
          ),
        );
        await tester.pump(const Duration(milliseconds: 500));
        _sameBaseline(
          tester,
          find.text(l10n.notificationsLevelError),
          find.text(l10n.relTimeMinutes(4)),
          'a notice\'s title and time',
        );
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }
}

class _Seeded extends NotificationService {
  _Seeded(this.seed);
  final List<AppNotification> seed;

  @override
  List<AppNotification> build() {
    super.build();
    return seed;
  }
}
