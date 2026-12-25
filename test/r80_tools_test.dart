import 'dart:convert';
import 'dart:io';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/core/fuzzy.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/convert/rate_sparkline.dart';
import 'package:buddy/features/convert/regional_amount.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/weather/weather_controller.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/features/weather/weather_screen.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _Weather extends WeatherController {
  @override
  WeatherState build() {
    super.build();
    return const WeatherState(
      phase: WeatherPhase.done,
      city: 'London',
      report: WeatherReport(city: 'London', current: CurrentWeather(temp: 20)),
    );
  }

  void report() => state = const WeatherState(
    phase: WeatherPhase.done,
    city: 'Paris',
    report: WeatherReport(city: 'Paris', current: CurrentWeather(temp: 21)),
  );

  void working() => state = const WeatherState(phase: WeatherPhase.working);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('TOOLS-43.2 unaccented currency queries match the named currencies', () {
    const cases = {
      'colon': 'Costa Rican colón',
      'costa rican colon': 'Costa Rican colón',
      'cordoba': 'Nicaraguan córdoba',
      'krona': 'Icelandic króna',
      'icelandic krona': 'Icelandic króna',
      'faroese krona': 'Faroese króna',
      'sao tome': 'São Tomé & Príncipe dobra',
      'curacao': 'Curaçao',
      'salvadoran colon': 'Salvadoran colón',
      "cote d'ivoire": 'Côte d’Ivoire',
      'strasse': 'Straße',
      'lodz': 'Łódź',
    };
    for (final entry in cases.entries) {
      expect(fuzzyScore(entry.key, entry.value), isNotNull, reason: entry.key);
    }
    expect(fuzzyScore('São Tomé', 'sao tome'), 1000);
    expect(fuzzyScore('人民币', '人民币'), 1000);
    expect(fuzzyScore('日元', '人民币'), isNull);
  });

  for (final locale in [
    const Locale('en', 'US'),
    const Locale('de', 'DE'),
    const Locale('fa', 'IR'),
    const Locale('ar', 'EG'),
  ]) {
    testWidgets(
      'TOOLS-43.3 REG-291.11 Copy numeric formats roundtrip $locale',
      (tester) async {
        tester.binding.platformDispatcher.localeTestValue = locale;
        addTearDown(tester.binding.platformDispatcher.clearLocaleTestValue);
        for (final value in [
          '0.0015005',
          '9.4607e+15',
          '1.6022e-19',
          '-1.6022e-19',
        ]) {
          final copy = '${regionalFigure(value)} m';
          final formatted = RegionalAmountFormatter(signed: true)
              .formatEditUpdate(
                TextEditingValue.empty,
                TextEditingValue(
                  text: copy,
                  selection: TextSelection.collapsed(offset: copy.length),
                ),
              );
          expect(
            parseRegionalAmount(formatted.text),
            double.parse(value),
            reason: copy,
          );
        }
        final partial = RegionalAmountFormatter().formatEditUpdate(
          TextEditingValue.empty,
          const TextEditingValue(text: '1e-'),
        );
        expect(partial.text, '1e-');
        expect(parseRegionalAmount(partial.text), isNull);
        expect(
          RegionalAmountFormatter()
              .formatEditUpdate(
                TextEditingValue.empty,
                const TextEditingValue(text: '12 metres'),
              )
              .text,
          '12',
        );
      },
    );
  }

  for (final locale in [
    const Locale('bn', 'BD'),
    const Locale('de', 'CH'),
    const Locale('en', 'IN'),
  ]) {
    testWidgets(
      'REG-291.12 rate labels preserve Latin digits and grouping $locale',
      (tester) async {
        tester.binding.platformDispatcher.localeTestValue = locale;
        addTearDown(tester.binding.platformDispatcher.clearLocaleTestValue);
        final format = regionNumberFormat()..maximumFractionDigits = 0;
        expect(format.format(1650), '1,650');
        expect(format.format(165000), '165,000');
        await tester.pumpWidget(
          l10nHost(
            SizedBox(
              width: 358,
              child: RateSparkline(
                points: [
                  (date: DateTime(2026, 11, 10), rate: 1650),
                  (date: DateTime(2026, 11, 16), rate: 1683),
                ],
              ),
            ),
          ),
        );
        expect(find.text('1,650'), findsWidgets);
      },
    );
  }

  for (final size in [const Size(390, 844), const Size(1280, 800)]) {
    testWidgets('REG-288 field and keyboard survive report transitions $size', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          weatherControllerProvider.overrideWith(_Weather.new),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      await tester.pumpWidget(
        l10nProviderHost(container, const WeatherScreen()),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
      final field = find.byType(TextField);
      await tester.enterText(field, 'London');
      final ctl =
          container.read(weatherControllerProvider.notifier) as _Weather;
      ctl.report();
      await tester.pump();
      await tester.showKeyboard(field);
      final original = tester.state<EditableTextState>(
        find.byType(EditableText),
      );
      await tester.enterText(field, '');
      await tester.pump();
      expect(
        tester.state<EditableTextState>(find.byType(EditableText)),
        same(original),
      );
      expect(original.widget.focusNode.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);
      ctl.report();
      await tester.pump();
      await tester.enterText(field, 'Paris');
      await tester.pump();
      await tester.tap(findTooltip('Clear'));
      await tester.pump();
      expect(original.widget.focusNode.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);
      ctl.working();
      await tester.pump();
      await tester.enterText(field, 'Ber');
      ctl.report();
      await tester.pump();
      expect(
        tester.state<EditableTextState>(find.byType(EditableText)),
        same(original),
      );
      expect(original.widget.focusNode.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final hour in [10, 23]) {
    test('TOOLS-43.4 cache drops elapsed hours and dates at hour $hour', () {
      var now = DateTime.utc(2026, 11, 17, hour, 55);
      final cache = WeatherReportCache(() => now);
      final day = DateTime.utc(2026, 11, 17);
      final report = WeatherReport(
        city: 'London',
        localTimeAt: now,
        hourly: [
          for (var h = hour; h < hour + 24; h++)
            HourlyEntry(
              time: '$h',
              at: day.add(Duration(hours: h)),
            ),
        ],
        daily: [
          for (var d = 0; d < 7; d++)
            DailyEntry(
              date: '$d',
              at: day.add(Duration(days: d)),
            ),
        ],
      );
      cache.put('London', WeatherReports(metric: report));
      now = now.add(const Duration(minutes: 14));
      final hit = cache.get('London')!.metric!;
      expect(hit.hourly.first.at, day.add(Duration(hours: hour + 1)));
      expect(
        hit.daily.first.at,
        hour == 23 ? day.add(const Duration(days: 1)) : day,
      );
      expect(report.hourly.length, 24);
      expect(report.daily.length, 7);
      expect(cache.get('London')!.metric!.hourly.length, 23);
    });
  }

  testWidgets(
    'IMP-44 a typing burst writes first and last, flushes on pause and dispose',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(db.close);
      String? raw;
      final ctl = container.read(scribeControllerProvider.notifier);
      final repo = container.read(settingsRepoProvider);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      final id = container.read(scribeControllerProvider).entries.first.id;
      ctl.setInput(id, 'first');
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      String saved() => (jsonDecode(raw!) as List).first['input'] as String;
      raw = await repo.getString('scribe.history');
      expect(saved(), 'first');
      for (var i = 0; i < 20; i++) {
        ctl.setInput(id, 'edit $i');
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      raw = await repo.getString('scribe.history');
      expect(
        saved(),
        'first',
        reason: 'No whole-history writes during the burst',
      );
      expect(
        ActivityRegistry.instance.beginExclusive(Activity.backup),
        isNull,
        reason: 'A pending input save must be included before a backup starts',
      );
      await tester.pump(const Duration(milliseconds: 501));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      final backup = ActivityRegistry.instance.beginExclusive(Activity.backup);
      expect(backup, isNotNull);
      backup?.release();
      raw = await repo.getString('scribe.history');
      expect(saved(), 'edit 19');
      ctl.setInput(id, 'next');
      ctl.setInput(id, 'paused');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      raw = await repo.getString('scribe.history');
      expect(saved(), 'paused');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      ctl.setInput(id, 'again');
      ctl.setInput(id, 'disposed');
      container.dispose();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      raw = await repo.getString('scribe.history');
      expect(saved(), 'disposed');
    },
  );

  test(
    'DOC-V12 guide distinguishes no-grouped results from grouped history',
    () {
      final text = File(
        'website/content/en/tools/convert.md',
      ).readAsStringSync();
      expect(text, contains('history labels use it too and group thousands'));
    },
  );
}
