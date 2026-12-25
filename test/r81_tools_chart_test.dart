import 'dart:io';
import 'dart:ui' as ui;

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/convert/currency_catalog.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/features/convert/rate_sparkline.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/mock_fx_providers.dart';
import 'support/real_fonts.dart';

final _points = List<FxPoint>.generate(
  7,
  (i) => (date: DateTime(2026, 11, 10 + i), rate: 1650 + i * 5.5),
);

class _Currency extends MockCurrencyController {
  @override
  FxState build() => const FxState(
    phase: FxPhase.done,
    result: FxResult(
      from: 'EUR',
      to: 'KRW',
      amount: 1,
      converted: 1683,
      rate: 1683,
      asOf: '2026-11-16',
    ),
  );
}

class _History extends MockFxHistoryController {
  @override
  FxHistoryState build() => FxHistoryState(
    phase: FxHistoryPhase.done,
    points: _points,
    availableRanges: const [FxRange.week],
    range: FxRange.week,
    from: 'EUR',
    to: 'KRW',
  );
}

class _Prefs extends ConvertPrefsNotifier {
  @override
  ConvertPrefs build() =>
      const ConvertPrefs(loaded: true, curFrom: 'EUR', curTo: 'KRW');
}

class _Catalog extends CurrencyCatalog {
  @override
  List<String> build() => ['EUR', 'KRW'];
}

void main() {
  setUpAll(() async {
    await loadRealFonts(materialIcons: true);
    final flags = await rootBundle.load('assets/fonts/TwemojiMozilla.ttf');
    await (FontLoader('TwemojiFlags')..addFont(Future.value(flags))).load();
  });
  for (final width in [360.0, 390.0, 412.0, 1280.0]) {
    for (final language in ['en', 'zh']) {
      testWidgets('TOOLS-43.1 centred dates keep card padding $width $language', (
        tester,
      ) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, width > 1000 ? 800 : 844);
        tester.binding.platformDispatcher.localeTestValue = const Locale(
          'de',
          'DE',
        );
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.binding.platformDispatcher.clearLocaleTestValue);
        final theme = AppTheme.light(font: const AppFont(family: 'Roboto'));
        final key = GlobalKey();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              currencyControllerProvider.overrideWith(_Currency.new),
              fxHistoryControllerProvider.overrideWith(_History.new),
              convertPrefsProvider.overrideWith(_Prefs.new),
              currencyCatalogProvider.overrideWith(_Catalog.new),
            ],
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              locale: Locale(language),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: theme,
              home: RepaintBoundary(key: key, child: const ConvertScreen()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(language == 'en' ? 'Rate history' : '汇率历史'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byType(RateSparkline));
        await tester.pumpAndSettle();
        final chart = tester.widget<LineChart>(find.byType(LineChart));
        final chartRect = tester.getRect(find.byType(LineChart));
        final reserve =
            chart.data.titlesData.leftTitles.sideTitles.reservedSize;
        final cardFinder = find
            .ancestor(
              of: find.byType(RateSparkline),
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is Material &&
                    widget.shape is RoundedRectangleBorder,
              ),
            )
            .first;
        final cardRect = tester.getRect(cardFinder);
        final cardRight = cardRect.right;
        final dates = <Rect>[];
        final ink = <Rect>[];
        // Seven dates, or four where seven would come closer than 6 px: the
        // week at 360 px (owner, 2026-11-18, REG-303.25 A).
        final shown = width == 360
            ? const [0, 2, 4, 6]
            : const [0, 1, 2, 3, 4, 5, 6];
        for (var i = 0; i < 7; i++) {
          final finder = find.text('11/${10 + i}');
          if (!shown.contains(i)) {
            expect(finder, findsNothing);
            continue;
          }
          expect(finder, findsOneWidget);
          final rect = tester.getRect(finder);
          dates.add(rect);
          final expectedX =
              chartRect.left + reserve + (chartRect.width - reserve) * i / 6;
          expect(rect.center.dx, closeTo(expectedX, 0.01));
          expect(
            tester
                .widget<Stack>(
                  find.ancestor(of: finder, matching: find.byType(Stack)).first,
                )
                .clipBehavior,
            Clip.none,
          );
          final text = tester.widget<Text>(finder);
          final painter = TextPainter(
            text: TextSpan(text: text.data, style: text.style),
            textDirection: TextDirection.ltr,
          )..layout();
          ink.add(
            Rect.fromCenter(
              center: rect.center,
              width: painter.width,
              height: painter.height,
            ),
          );
          painter.dispose();
        }
        final gap = List.generate(
          ink.length - 1,
          (i) => ink[i + 1].left - ink[i].right,
        ).reduce((a, b) => a < b ? a : b);
        final edge = cardRight - dates.last.right;
        // Retain this measurement in baseline runs before the padding assertion.
        debugPrint(
          'CHART $width $language plot=${chartRect.width - reserve} '
          'boxGap=${dates[1].left - dates[0].right} inkGap=$gap '
          'rightPadding=$edge firstLeft=${dates.first.left}',
        );
        final phase = Platform.environment['R81_SHOTS'];
        if (phase != null) {
          await tester.runAsync(() async {
            final boundary =
                key.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final image = await boundary.toImage(pixelRatio: 1);
            final data = await image.toByteData(format: ui.ImageByteFormat.png);
            await File(
              '$phase/${width.toInt()}_$language.png',
            ).writeAsBytes(data!.buffer.asUint8List());
            image.dispose();
          });
        }
        expect(gap, greaterThanOrEqualTo(0));
        expect(edge, greaterThanOrEqualTo(16));
        expect(dates.first.left, greaterThanOrEqualTo(cardRect.left + 16));
        expect(chart.data.lineBarsData.single.spots.map((s) => s.y), [
          0,
          5.5,
          11,
          16.5,
          22,
          27.5,
          33,
        ]);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
