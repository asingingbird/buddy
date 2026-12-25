import 'dart:io';
import 'dart:math' as math;

import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/features/convert/rate_sparkline.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  group('RateChartGeometry', () {
    test('selects correct endpoints and ticks for n=7 (1 week)', () {
      final points = List.generate(
        7,
        (i) => (date: DateTime(2024, 1, i + 1), rate: 1.0),
      );
      final geom = RateChartGeometry(points: points, tickCount: 7);

      final ticks = geom.tickIndices;
      expect(ticks.length, 7);
      expect(ticks.first, 0);
      expect(ticks.last, 6);
      expect(ticks, [0, 1, 2, 3, 4, 5, 6]);
      expect(geom.pixelPosition(3, 100), closeTo(50.0, 1e-9));
    });

    test('selects correct endpoints and ticks for n=28', () {
      final points = List.generate(
        28,
        (i) => (date: DateTime(2023, 2, i + 1), rate: 1.0),
      );
      final geom = RateChartGeometry(points: points, tickCount: 7);

      expect(geom.n, 28);
      final ticks = geom.tickIndices;
      expect(ticks.length, 7);
      expect(ticks.first, 0);
      expect(ticks.last, 27); // 28 - 1
      // indices should be exactly: 0, 5, 9, 14, 18, 23, 27
      expect(ticks, [0, 5, 9, 14, 18, 23, 27]);

      // fraction map
      expect(geom.fractionForIndex(0), 0.0);
      expect(geom.fractionForIndex(14), closeTo(14 / 27, 1e-9));
      expect(geom.fractionForIndex(27), 1.0);
    });

    test('selects correct endpoints and ticks for n=29 (leap year)', () {
      final points = List.generate(
        29,
        (i) => (date: DateTime(2024, 2, i + 1), rate: 1.0),
      );
      final geom = RateChartGeometry(points: points, tickCount: 7);

      final ticks = geom.tickIndices;
      expect(ticks.first, 0);
      expect(ticks.last, 28); // 29 - 1
      expect(ticks, [0, 5, 9, 14, 19, 23, 28]);
    });

    test('selects correct endpoints and ticks for n=30', () {
      final points = List.generate(
        30,
        (i) => (date: DateTime(2024, 4, i + 1), rate: 1.0),
      );
      final geom = RateChartGeometry(points: points, tickCount: 7);

      final ticks = geom.tickIndices;
      expect(ticks.first, 0);
      expect(ticks.last, 29); // 30 - 1
      expect(ticks, [0, 5, 10, 15, 19, 24, 29]);
    });

    test('selects correct endpoints and ticks for n=31', () {
      final points = List.generate(
        31,
        (i) => (date: DateTime(2024, 5, i + 1), rate: 1.0),
      );
      final geom = RateChartGeometry(points: points, tickCount: 7);

      final ticks = geom.tickIndices;
      expect(ticks.first, 0);
      expect(ticks.last, 30); // 31 - 1
      expect(ticks, [0, 5, 10, 15, 20, 25, 30]);
    });

    test('selects correct endpoints and ticks for n=365 (1 year)', () {
      final points = List.generate(
        365,
        (i) => (date: DateTime(2023, 1, i + 1), rate: 1.0),
      );
      final geom = RateChartGeometry(points: points, tickCount: 7);

      final ticks = geom.tickIndices;
      expect(ticks.length, 7);
      expect(ticks.first, 0);
      expect(ticks.last, 364);
      // evenly distributed across 364 length: 364 / 6 = 60.666...
      expect(ticks, [0, 61, 121, 182, 243, 303, 364]);
    });

    test('selects correct endpoints and ticks for n=366 (leap year)', () {
      final points = List.generate(
        366,
        (i) => (date: DateTime(2024, 1, i + 1), rate: 1.0),
      );
      final geom = RateChartGeometry(points: points, tickCount: 7);

      final ticks = geom.tickIndices;
      expect(ticks.first, 0);
      expect(ticks.last, 365);
      // 365 / 6 = 60.833...
      expect(ticks, [0, 61, 122, 183, 243, 304, 365]);
    });

    test('handles sparse dates', () {
      // 5 points
      final points = [
        (date: DateTime(2024, 5, 1), rate: 1.0),
        (date: DateTime(2024, 5, 2), rate: 1.1),
        (date: DateTime(2024, 5, 10), rate: 1.2),
        (date: DateTime(2024, 5, 15), rate: 1.3),
        (date: DateTime(2024, 5, 30), rate: 1.4),
      ];
      final geom = RateChartGeometry(points: points, tickCount: 3);
      final ticks = geom.tickIndices;
      expect(ticks, [0, 2, 4]);
      expect(geom.fractionForIndex(2), 0.5); // (3-1) / 2 = 1, wait 2 / 4 = 0.5
    });

    test('handles sparse dates over a year', () {
      // Very sparse dates spanning roughly a year
      final points = [
        (date: DateTime(2023, 1, 1), rate: 1.0),
        (date: DateTime(2023, 4, 1), rate: 1.1),
        (date: DateTime(2023, 8, 1), rate: 1.2),
        (date: DateTime(2023, 12, 1), rate: 1.3),
      ];
      final geom = RateChartGeometry(points: points, tickCount: 7);
      final ticks = geom.tickIndices;
      // Since n=4 and tickCount=7, geometry code will round fractions and deduplicate.
      // 0, 1/6, 2/6, 3/6, 4/6, 5/6, 1 -> applied to (n-1) = 3
      // Fractions of 3:
      // 0 * 3 = 0 -> 0
      // 1/6 * 3 = 0.5 -> 1
      // 2/6 * 3 = 1.0 -> 1
      // 3/6 * 3 = 1.5 -> 2
      // 4/6 * 3 = 2.0 -> 2
      // 5/6 * 3 = 2.5 -> 3
      // 6/6 * 3 = 3.0 -> 3
      // Deduplicated: 0, 1, 2, 3
      expect(ticks, [0, 1, 2, 3]);
    });
  });

  group('RateSparkline Widget', () {
    for (final bounds in [(0.000123, 0.000126), (25900.0, 25930.0)]) {
      testWidgets('keeps distinct full rate labels for $bounds', (
        tester,
      ) async {
        final points = [
          (date: DateTime(2026, 1, 1), rate: bounds.$1),
          (date: DateTime(2026, 1, 2), rate: bounds.$2),
        ];
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: const [Locale('en')],
            home: Scaffold(body: RateSparkline(points: points)),
          ),
        );
        await tester.pumpAndSettle();
        final labels = tester
            .widgetList<Text>(find.byType(Text))
            .map((text) => text.data)
            .whereType<String>()
            .where((text) => !text.contains('/'))
            .toList();
        expect(labels.toSet().length, 4);
        expect(labels, contains(bounds.$1 < 1 ? '0.000123' : '25,900'));
        expect(tester.takeException(), isNull);
      });
    }
    testWidgets('renders exactly tickCount dates on the x-axis', (
      tester,
    ) async {
      final points = List.generate(
        28,
        (i) => (date: DateTime(2023, 2, i + 1), rate: 1.0),
      );

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: const [Locale('en')],
          home: Scaffold(body: RateSparkline(points: points)),
        ),
      );

      // Wait for layout
      await tester.pumpAndSettle();

      // 7 bottom tick text labels + 4 vertical tick labels (min, span/3, 2span/3, max).
      // The bottom labels are short dates like '2/1', '2/6', '2/10', etc.
      expect(find.text('2/1'), findsOneWidget); // index 0
      expect(find.text('2/6'), findsOneWidget); // index 5
      expect(find.text('2/10'), findsOneWidget); // index 9
      expect(find.text('2/15'), findsOneWidget); // index 14
      expect(find.text('2/19'), findsOneWidget); // index 18
      expect(find.text('2/24'), findsOneWidget); // index 23
      expect(find.text('2/28'), findsOneWidget); // index 27
    });
    testWidgets(
      'renders sparse dates correctly and uses real point for tooltip',
      (tester) async {
        // 5 points
        final points = [
          (date: DateTime(2024, 5, 1), rate: 1.0),
          (date: DateTime(2024, 5, 2), rate: 1.1),
          (date: DateTime(2024, 5, 10), rate: 1.2),
          (date: DateTime(2024, 5, 15), rate: 1.3),
          (date: DateTime(2024, 5, 30), rate: 1.4),
        ];

        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: const [Locale('en')],
            home: Scaffold(body: RateSparkline(points: points)),
          ),
        );

        await tester.pumpAndSettle();

        expect(find.text('5/1'), findsOneWidget);
        expect(find.text('5/30'), findsOneWidget);
        expect(find.text('5/10'), findsOneWidget);

        // Extract the LineChartData to verify tooltip behavior directly
        final chart = tester.widget<LineChart>(find.byType(LineChart));
        final tooltipData = chart.data.lineTouchData.touchTooltipData;

        // Simulate hover on index 2 (which is 2024-05-10, rate 1.2)
        final items = tooltipData.getTooltipItems([
          LineBarSpot(
            chart.data.lineBarsData[0],
            0,
            chart.data.lineBarsData[0].spots[2],
          ),
        ]);

        expect(items.length, 1);
        final text = items.first!.text;
        expect(text, contains('2024-05-10'));
        expect(double.parse(text.split('\n').first), 1.2);
      },
    );
  });

  // Last year's two ends are often the same day a year apart: the first
  // date carries its year when the chart spans two calendar years (owner,
  // 2026-11-25, TOOLS-48 line 3 A).
  group('Last year\'s first date', () {
    /// Weekday fixings from [start] to [end], as Frankfurter gives them.
    List<FxPoint> fixings(DateTime start, DateTime end) => [
      for (
        var d = start;
        !d.isAfter(end);
        d = DateTime(d.year, d.month, d.day + 1)
      )
        if (d.weekday <= DateTime.friday) (date: d, rate: 0.9 + d.day / 1000),
    ];

    Future<List<String>> dates(
      WidgetTester tester,
      List<FxPoint> points, {
      FxRange? range,
      String lang = 'en',
    }) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: const [Locale('en'), Locale('zh')],
          locale: Locale(lang),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(32),
              child: RateSparkline(points: points, range: range),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // The dates under the chart, left to right.
      final texts = find.byWidgetPredicate(
        (w) => w is Text && RegExp(r'^\d+/\d+(/\d+)?$').hasMatch(w.data!),
      );
      final found = [
        for (final e in texts.evaluate())
          (
            tester.getCenter(find.byWidget(e.widget)).dx,
            (e.widget as Text).data!,
          ),
      ]..sort((a, b) => a.$1.compareTo(b.$1));
      return [for (final (_, label) in found) label];
    }

    final year = fixings(DateTime(2025, 11, 25), DateTime(2026, 11, 25));

    testWidgets('en: 11/25/25 … 11/25', (tester) async {
      final labels = await dates(tester, year, range: FxRange.year);
      expect(labels.first, '11/25/25');
      expect(labels.last, '11/25');
      expect(labels.skip(1).every((l) => l.split('/').length == 2), isTrue);
      // Drawn whole at its own width, as every date is.
      final first = tester.renderObject<RenderParagraph>(find.text('11/25/25'));
      expect(
        first.size.width,
        greaterThanOrEqualTo(first.getMaxIntrinsicWidth(double.infinity) - 0.5),
      );
    });

    testWidgets('zh: 25/11/25 … 11/25', (tester) async {
      final labels = await dates(tester, year, range: FxRange.year, lang: 'zh');
      expect(labels.first, '25/11/25');
      expect(labels.last, '11/25');
    });

    testWidgets('the wider first date counts in the spacing: four dates at '
        '390 px', (tester) async {
      final labels = await dates(tester, year, range: FxRange.year);
      expect(labels, hasLength(4));
    });

    testWidgets('a Last month or Last week across New Year keeps month/day', (
      tester,
    ) async {
      for (final (range, start) in [
        (FxRange.month, DateTime(2025, 12, 15)),
        (FxRange.week, DateTime(2025, 12, 29)),
      ]) {
        final labels = await dates(
          tester,
          fixings(start, DateTime(2026, 1, range == FxRange.month ? 15 : 4)),
          range: range,
        );
        expect(labels.first, startsWith('12/'));
        expect(labels.every((l) => l.split('/').length == 2), isTrue);
      }
    });

    testWidgets('a Last year within one calendar year keeps month/day', (
      tester,
    ) async {
      final labels = await dates(
        tester,
        fixings(DateTime(2025, 1, 2), DateTime(2025, 12, 31)),
        range: FxRange.year,
      );
      expect(labels.first, '1/2');
      expect(labels.every((l) => l.split('/').length == 2), isTrue);
    });
  });

  // Rate history's lines on round values: a step of 1, 2 or 5 times a power
  // of ten giving three to five lines, labelled with their values, so equal
  // gaps carry equal steps (owner, 2026-11-27, TOOLS-50.5 A).
  group('TOOLS-50.5 A: rate lines on round values', () {
    for (final (min, max, first, step, count, decimals) in const [
      (0.90, 0.94, 0.90, 0.01, 5, 2),
      (7.10, 7.30, 7.10, 0.05, 5, 2),
      (150.0, 160.0, 150.0, 5.0, 3, 0),
      (0.9133, 0.9467, 0.92, 0.01, 3, 2),
    ]) {
      test('$min..$max: from $first by $step', () {
        final grid = rateGrid(min, max);
        expect(grid.first, closeTo(first, step / 1000));
        expect(grid.step, closeTo(step, step / 1000));
        expect(grid.count, count);
        expect(grid.decimals, decimals);
      });
    }

    // Where no 1, 2 or 5 step gives three to five lines, a 2.5 step does,
    // written with one digit more than its power of ten (owner, 2026-11-28,
    // TOOLS-51.5 A).
    for (final (min, max, first, step, count, decimals) in const [
      (297.25, 307.94, 297.5, 2.5, 5, 1),
      (49.29, 50.43, 49.5, 0.25, 4, 2),
      (0.2908, 0.2919, 0.291, 0.00025, 4, 5),
      (1406.05, 1417.44, 1407.5, 2.5, 5, 1),
    ]) {
      test('TOOLS-51.5 A: $min..$max: from $first by $step', () {
        final grid = rateGrid(min, max);
        expect(grid.first, closeTo(first, step / 1000));
        expect(grid.step, closeTo(step, step / 1000));
        expect(grid.count, count);
        expect(grid.decimals, decimals);
      });
    }

    /// How many lines a step of [step] puts inside [min]..[max], counting
    /// one within a hundredth of the range past either end, as rateGrid does.
    int linesOn(double min, double max, double step) {
      final tol = (max - min) / 100;
      return ((max + tol) / step).floor() - ((min - tol) / step).ceil() + 1;
    }

    test('TOOLS-51.5 A: every range gets 3 to 5 lines inside it, on a 1, 2 '
        'or 5 step, or a 2.5 step where none of those gives 3 to 5 '
        '(200,000 random ranges)', () {
      final random = math.Random(7);
      var twoAndAHalf = 0;
      for (var i = 0; i < 200000; i++) {
        // Rates from 0.00001 to 100,000, ranges from 0.01 % to double.
        final min = math.pow(10, random.nextDouble() * 10 - 5) * 1.0;
        final max = min * (1 + math.pow(10, random.nextDouble() * 4 - 4));
        final grid = rateGrid(min, max);
        final tol = (max - min) / 100;
        final exponent = (math.log(grid.step) / math.ln10 + 1e-9).floor();
        final mantissa = grid.step / math.pow(10, exponent);
        final why = '$min..$max: ${grid.step} × ${grid.count}';
        expect(grid.count, inInclusiveRange(3, 5), reason: why);
        expect(grid.count, linesOn(min, max, grid.step), reason: why);
        expect(grid.first, greaterThanOrEqualTo(min - tol - 1e-12));
        expect(
          grid.first + (grid.count - 1) * grid.step,
          lessThanOrEqualTo(max + tol + 1e-12),
        );
        expect(
          grid.decimals,
          math.max(0, -exponent + ((mantissa - 2.5).abs() < 1e-6 ? 1 : 0)),
          reason: why,
        );
        if ((mantissa - 2.5).abs() < 1e-6) {
          twoAndAHalf++;
          // Only where no 1, 2 or 5 step of any power gives 3 to 5.
          for (var e = exponent - 3; e <= exponent + 3; e++) {
            for (final m in const [1, 2, 5]) {
              final lines = linesOn(min, max, m * math.pow(10, e).toDouble());
              expect(lines < 3 || lines > 5, isTrue, reason: '$why; $m e$e');
            }
          }
        } else {
          expect(
            [1, 2, 5].any((m) => (mantissa - m).abs() < 1e-6),
            isTrue,
            reason: why,
          );
        }
      }
      // About one range in seventeen needs the 2.5 step.
      expect(twoAndAHalf, inInclusiveRange(200000 ~/ 30, 200000 ~/ 10));
    });

    for (final lang in ['en', 'zh']) {
      for (final (low, high, labels) in const [
        (0.90, 0.94, ['0.90', '0.91', '0.92', '0.93', '0.94']),
        (7.10, 7.30, ['7.10', '7.15', '7.20', '7.25', '7.30']),
        (150.0, 160.0, ['150', '155', '160']),
        // Ends that are not round: the lines still are.
        (0.9133, 0.9467, ['0.92', '0.93', '0.94']),
        // No 1, 2 or 5 step gives three to five: a 2.5 step, its labels
        // with its one decimal (TOOLS-51.5 A).
        (297.25, 307.94, ['297.5', '300.0', '302.5', '305.0', '307.5']),
        (49.29, 50.43, ['49.50', '49.75', '50.00', '50.25']),
      ]) {
        testWidgets('$lang: a month between $low and $high reads $labels, '
            'evenly spaced', (tester) async {
          tester.view.physicalSize = const Size(1280, 800);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final today = DateTime(2026, 11, 26);
          final points = [
            for (var i = 30; i >= 0; i--)
              (
                date: today.subtract(Duration(days: i)),
                rate: low + (high - low) * (0.5 + 0.5 * math.sin(i / 4)),
              ),
            (date: today.add(const Duration(days: 1)), rate: low),
            (date: today.add(const Duration(days: 2)), rate: high),
          ];
          await tester.pumpWidget(
            MaterialApp(
              localizationsDelegates: const [
                AppLocalizations.delegate,
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              supportedLocales: const [Locale('en'), Locale('zh')],
              locale: Locale(lang),
              home: Scaffold(
                body: Padding(
                  padding: const EdgeInsets.all(32),
                  child: RateSparkline(points: points),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final found = [
            for (final e
                in find
                    .descendant(
                      of: find.byType(LineChart),
                      matching: find.byWidgetPredicate(
                        (w) =>
                            w is Text && RegExp(r'^[\d.,]+$').hasMatch(w.data!),
                      ),
                    )
                    .evaluate())
              (
                tester.getCenter(find.byWidget(e.widget)).dy,
                (e.widget as Text).data!,
              ),
          ]..sort((a, b) => b.$1.compareTo(a.$1));
          // Bottom to top.
          expect([for (final (_, label) in found) label], labels);
          // Equal steps over equal gaps.
          final ys = [for (final (y, _) in found) y];
          for (var i = 2; i < ys.length; i++) {
            expect(ys[i - 1] - ys[i], closeTo(ys[0] - ys[1], 0.5));
          }
        });
      }
    }

    // A flat series (a pegged pair) gets one line, at its rate, in the
    // rate's own digits, at least two (owner, 2026-11-28, TOOLS-51.5 A); it
    // had three of fl_chart's, at rates the pair never had (3.62250,
    // 3.67250, 3.72250).
    for (final lang in ['en', 'zh']) {
      for (final (rate, label) in const [
        (3.6725, '3.6725'),
        (1.0, '1.00'),
        (150.0, '150.00'),
        (0.000063, '0.000063'),
      ]) {
        testWidgets('TOOLS-51.5 A: $lang: a flat $rate gets one line, '
            '$label', (tester) async {
          tester.view.physicalSize = const Size(1280, 800);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final today = DateTime(2026, 11, 26);
          await tester.pumpWidget(
            MaterialApp(
              localizationsDelegates: const [
                AppLocalizations.delegate,
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              supportedLocales: const [Locale('en'), Locale('zh')],
              locale: Locale(lang),
              home: Scaffold(
                body: Padding(
                  padding: const EdgeInsets.all(32),
                  child: RateSparkline(
                    points: [
                      for (var i = 30; i >= 0; i--)
                        (date: today.subtract(Duration(days: i)), rate: rate),
                    ],
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final labels = [
            for (final e
                in find
                    .descendant(
                      of: find.byType(LineChart),
                      matching: find.byWidgetPredicate(
                        (w) =>
                            w is Text && RegExp(r'^[\d.,]+$').hasMatch(w.data!),
                      ),
                    )
                    .evaluate())
              (e.widget as Text).data!,
          ];
          expect(labels, [label]);
          // fl_chart draws the dashed lines from the baseline by the
          // interval across the visible range: one, at the rate.
          final data = tester.widget<LineChart>(find.byType(LineChart)).data;
          final interval = data.gridData.horizontalInterval!;
          final lines = [
            for (
              var k = ((data.minY - data.baselineY) / interval).ceil();
              k <= ((data.maxY - data.baselineY) / interval).floor();
              k++
            )
              if (data.gridData.checkToShowHorizontalLine(
                data.baselineY + k * interval,
              ))
                data.baselineY + k * interval,
          ];
          expect(lines, [0.0]);
          expect(data.baselineY, 0.0);
          // The line, and its label, in the middle of the chart.
          expect(data.minY, closeTo(-data.maxY, 1e-9));
          final plot = tester.getRect(find.byType(LineChart));
          expect(
            tester.getCenter(find.text(label)).dy,
            closeTo(plot.top + plot.height * 0.5, plot.height * 0.1),
          );
        });
      }
    }

    test('TOOLS-51.5 A: DESIGN.md and both Convert guides name the 2.5 step '
        'and the flat line', () {
      String read(String path) =>
          File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
      final design = read('DESIGN.md');
      expect(design, contains('a step of 2.5 times a power of ten does'));
      expect(design, contains('A flat series (a pegged pair'));
      expect(design, contains('TOOLS-51.5 A'));
      final en = read('website/content/en/tools/convert.md');
      expect(en, contains('in steps of 2.5, 297.5, 300.0, 302.5, 305.0'));
      expect(en, contains('gets one line at that rate (3.6725)'));
      final zh = read('website/content/zh/tools/convert.md');
      expect(zh, contains('以 2.5 为步长的 297.5、300.0、302.5、305.0、307.5'));
      expect(zh, contains('只在该汇率处画一条线（如 3.6725）'));
    });
  });
}
