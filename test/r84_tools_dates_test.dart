import 'dart:math' as math;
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

/// The working days from [from] to [to], as the history holds them.
List<DateTime> _workingDays(DateTime from, DateTime to) => [
  for (
    var day = from;
    !day.isAfter(to);
    day = DateTime(day.year, day.month, day.day + 1)
  )
    if (day.weekday <= DateTime.friday) day,
];

/// Each window as it ends on 2026-11-17: five days, 22 and 262.
final _windows = {
  FxRange.week: _workingDays(DateTime(2026, 11, 11), DateTime(2026, 11, 17)),
  FxRange.month: _workingDays(DateTime(2026, 10, 19), DateTime(2026, 11, 17)),
  FxRange.year: _workingDays(DateTime(2025, 11, 17), DateTime(2026, 11, 17)),
};

/// Each pair's first and last rate: IDR→USD has the widest rate labels, so
/// the narrowest plot, and rates from 2 to 9 the narrowest, one digit each,
/// so the first date may need more room than they leave.
const _pairs = {
  'CNY→USD': ('CNY', 'USD', 0.1404, 0.1410),
  'IDR→USD': ('IDR', 'USD', 0.0000604, 0.0000598),
  'USD→JPY': ('USD', 'JPY', 151.2, 154.8),
  'EUR→KRW': ('EUR', 'KRW', 1650.0, 1683.0),
  'one-digit rates': ('USD', 'CNY', 2.0, 9.0),
};

String _short(DateTime day) => '${day.month}/${day.day}';

/// The date drawn under [days]' point [index]: month/day, but on a Last
/// year chart spanning two calendar years the first date carries its year
/// (owner, 2026-11-25, TOOLS-48 line 3 A).
String _label(
  List<DateTime> days,
  int index, {
  required FxRange range,
  required String language,
}) {
  final day = days[index];
  if (index != 0 ||
      range != FxRange.year ||
      days.first.year == days.last.year) {
    return _short(day);
  }
  final yy = (day.year % 100).toString().padLeft(2, '0');
  return language == 'zh'
      ? '$yy/${day.month}/${day.day}'
      : '${day.month}/${day.day}/$yy';
}

class _Currency extends MockCurrencyController {
  _Currency(this.from, this.to, this.rate);
  final String from;
  final String to;
  final double rate;
  @override
  FxState build() => FxState(
    phase: FxPhase.done,
    result: FxResult(
      from: from,
      to: to,
      amount: 1,
      converted: rate,
      rate: rate,
      asOf: '2026-11-17',
    ),
  );
}

class _History extends MockFxHistoryController {
  _History(this.from, this.to, this.points, this.range);
  final String from;
  final String to;
  final List<FxPoint> points;
  final FxRange range;
  @override
  FxHistoryState build() => FxHistoryState(
    phase: FxHistoryPhase.done,
    points: points,
    availableRanges: FxRange.values,
    range: range,
    from: from,
    to: to,
  );
}

class _Prefs extends ConvertPrefsNotifier {
  _Prefs(this.from, this.to);
  final String from;
  final String to;
  @override
  ConvertPrefs build() => ConvertPrefs(loaded: true, curFrom: from, curTo: to);
}

class _Catalog extends CurrencyCatalog {
  _Catalog(this.codes);
  final List<String> codes;
  @override
  List<String> build() => codes;
}

final _card = find
    .ancestor(
      of: find.byType(RateSparkline),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Material && widget.shape is RoundedRectangleBorder,
      ),
    )
    .first;

/// Main's card and chart where the last date fits the 40 px it had: the
/// card's size, and the chart's offset and size in it, by language, the
/// app's Text size and the width, at 100% text (88d06d4c, all four pairs
/// and three windows alike).
const _mainFit = {
  'en 14 320': (288.0, 407.0, Rect.fromLTWH(16, 155, 236, 220)),
  'en 14 360': (328.0, 407.0, Rect.fromLTWH(16, 155, 276, 220)),
  'en 14 390': (358.0, 407.0, Rect.fromLTWH(16, 155, 306, 220)),
  'en 14 412': (380.0, 407.0, Rect.fromLTWH(16, 155, 328, 220)),
  'en 14 600': (568.0, 407.0, Rect.fromLTWH(16, 155, 516, 220)),
  'en 14 1280': (1248.0, 407.0, Rect.fromLTWH(16, 155, 1196, 220)),
  'en 16 320': (288.0, 411.714, Rect.fromLTWH(16, 159.714, 236, 220)),
  'en 16 360': (328.0, 411.714, Rect.fromLTWH(16, 159.714, 276, 220)),
  'en 16 412': (380.0, 410.0, Rect.fromLTWH(16, 158, 328, 220)),
  'en 16 1280': (1248.0, 410.0, Rect.fromLTWH(16, 158, 1196, 220)),
  'zh 14 320': (288.0, 408.0, Rect.fromLTWH(16, 156, 236, 220)),
  'zh 14 360': (328.0, 408.0, Rect.fromLTWH(16, 156, 276, 220)),
  'zh 14 390': (358.0, 408.0, Rect.fromLTWH(16, 156, 306, 220)),
  'zh 14 412': (380.0, 408.0, Rect.fromLTWH(16, 156, 328, 220)),
  'zh 14 600': (568.0, 408.0, Rect.fromLTWH(16, 156, 516, 220)),
  'zh 14 1280': (1248.0, 408.0, Rect.fromLTWH(16, 156, 1196, 220)),
  'zh 16 320': (288.0, 411.0, Rect.fromLTWH(16, 159, 236, 220)),
  'zh 16 360': (328.0, 411.0, Rect.fromLTWH(16, 159, 276, 220)),
  'zh 16 412': (380.0, 411.0, Rect.fromLTWH(16, 159, 328, 220)),
  'zh 16 1280': (1248.0, 411.0, Rect.fromLTWH(16, 159, 1196, 220)),
};

/// The pixels a date's glyphs paint, each as its top-left corner from the
/// top-left of the date's own box, and the baseline they were drawn on, by
/// text, size and weight.
final _inkCache = <String, (List<Offset>, double)>{};

Future<(List<Offset>, double)> _ink(
  WidgetTester tester,
  String text,
  TextStyle style,
  double scale,
) async {
  final key = '$text $scale ${style.fontSize} ${style.fontWeight}';
  final cached = _inkCache[key];
  if (cached != null) return cached;
  const margin = 8;
  final painter = TextPainter(
    text: TextSpan(
      text: text,
      style: style.copyWith(color: const Color(0xFF000000)),
    ),
    textDirection: TextDirection.ltr,
    textScaler: TextScaler.linear(scale),
    maxLines: 1,
  )..layout();
  final baseline = painter.computeDistanceToActualBaseline(
    TextBaseline.alphabetic,
  );
  final recorder = ui.PictureRecorder();
  painter.paint(Canvas(recorder), const Offset(margin + 0.0, margin + 0.0));
  final picture = recorder.endRecording();
  final width = painter.width.ceil() + 2 * margin;
  final height = painter.height.ceil() + 2 * margin;
  painter.dispose();
  final pixels = (await tester.runAsync(() async {
    final image = await picture.toImage(width, height);
    final data = await image.toByteData();
    image.dispose();
    return data!;
  }))!;
  picture.dispose();
  return _inkCache[key] = (
    [
      for (var y = 0; y < height; y++)
        for (var x = 0; x < width; x++)
          if (pixels.getUint8((y * width + x) * 4 + 3) > 0)
            Offset(x - margin + 0.0, y - margin + 0.0),
    ],
    baseline,
  );
}

/// Opens [range]'s chart for [pair] on Convert, with the app's Text size
/// [themeSize].
Future<List<DateTime>> _open(
  WidgetTester tester, {
  required String language,
  required (String, String, double, double) pair,
  required FxRange range,
  double themeSize = 14,
  List<DateTime>? window,
}) async {
  final (from, to, first, last) = pair;
  final days = window ?? _windows[range]!;
  final points = [
    for (var i = 0; i < days.length; i++)
      (date: days[i], rate: first + (last - first) * i / (days.length - 1)),
  ];
  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        currencyControllerProvider.overrideWith(
          () => _Currency(from, to, last),
        ),
        fxHistoryControllerProvider.overrideWith(
          () => _History(from, to, points, range),
        ),
        convertPrefsProvider.overrideWith(() => _Prefs(from, to)),
        currencyCatalogProvider.overrideWith(() => _Catalog([from, to])),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: Locale(language),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.light(
          themeSize: themeSize,
          font: const AppFont(family: 'Roboto'),
        ),
        home: const ConvertScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final header = find.text(language == 'en' ? 'Rate history' : '汇率历史');
  // At a large Text size the card lies past what the list has built.
  await tester.scrollUntilVisible(
    header,
    200,
    scrollable: find
        .byWidgetPredicate(
          (widget) =>
              widget is Scrollable &&
              widget.axisDirection == AxisDirection.down,
        )
        .first,
  );
  await tester.ensureVisible(header);
  await tester.pumpAndSettle();
  await tester.tap(header);
  await tester.pumpAndSettle();
  // The card's end in view: at a large Text size it outgrows the screen.
  await Scrollable.ensureVisible(tester.element(_card), alignment: 1);
  await tester.pumpAndSettle();
  return days;
}

/// Checks the dates under the open chart of [days], and returns what it
/// drew: the dates, the room left of the first glyph to the card's content
/// padding, the room right of the last date and the clearance below the
/// lowest glyph to the card's edge, and the date row's height.
Future<String> _checkDates(
  WidgetTester tester,
  List<DateTime> days, {
  required double scale,
  required String name,
  required String fitKey,
  required FxRange range,
  required String language,
  double themeSize = 14,
  bool bold = false,
}) async {
  final n = days.length;
  String label(int index) =>
      _label(days, index, range: range, language: language);
  final chart = tester.widget<LineChart>(find.byType(LineChart));
  final chartRect = tester.getRect(find.byType(LineChart));
  final reserve = chart.data.titlesData.leftTitles.sideTitles.reservedSize;
  final plot = chartRect.width - reserve;
  final card = tester.getRect(_card);
  final material = tester.widget<Material>(_card);
  final clip = (material.shape! as RoundedRectangleBorder).borderRadius
      .resolve(TextDirection.ltr)
      .toRRect(card);
  final view = tester.getRect(
    find.ancestor(of: _card, matching: find.byType(Scrollable)).first,
  );
  final drawn = [
    for (final element
        in find
            .descendant(
              of: find.byType(RateSparkline),
              matching: find.byWidgetPredicate(
                (widget) => widget is Text && (widget.data ?? '').contains('/'),
              ),
            )
            .evaluate())
      (
        element.widget as Text,
        element.renderObject! as RenderParagraph,
        tester.getRect(find.byWidget(element.widget)),
      ),
  ]..sort((a, b) => a.$3.center.dx.compareTo(b.$3.center.dx));
  final style = bold
      ? drawn.first.$1.style!.merge(
          const TextStyle(fontWeight: FontWeight.bold),
        )
      : drawn.first.$1.style!;

  double x(int index) => plot * index / (n - 1);
  final widths = <int, double>{};
  double width(int index) => widths[index] ??= () {
    final painter = TextPainter(
      text: TextSpan(text: label(index), style: style),
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.linear(scale),
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }();

  // Room right of the last point: half the 40 px box each date had, or half
  // the last date when it is wider, so that date ends at the card's 16 px
  // content padding (owner, 2026-11-18, TOOLS-43.1 B + note).
  final last = width(n - 1);
  final room = last > 40 ? last / 2 : 20.0;
  expect(chartRect.left, closeTo(card.left + 16, 0.01), reason: name);
  expect(chartRect.right, closeTo(card.right - 16 - room, 0.01), reason: name);

  final rates = [
    for (final element
        in find
            .descendant(of: find.byType(LineChart), matching: find.byType(Text))
            .evaluate())
      (element.widget as Text, tester.getRect(find.byWidget(element.widget))),
  ];
  var widest = 0.0;
  for (final (rate, _) in rates) {
    final painter = TextPainter(
      text: TextSpan(text: rate.data, style: rate.style),
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.linear(scale),
    )..layout();
    widest = widest > painter.width ? widest : painter.width;
    painter.dispose();
  }

  // The plot starts after the labels and their 12 px, or half the first
  // date in where that is more (owner, 2026-11-18, TOOLS-43.1 B + note;
  // 2026-11-19). Seven dates, else four, else the first and the last, else
  // the last: the first of them whose dates, each at its own width and
  // centred on its point across that plot, stay 6 px apart (REG-303.25 A,
  // carried on).
  final wideStart = math.max(widest + 12, width(0) / 2);
  double wide(int index) => (chartRect.width - wideStart) * index / (n - 1);
  List<int> ticks(int count) => {
    for (var i = 0; i < count; i++) (i / (count - 1) * (n - 1)).round(),
  }.toList()..sort();
  bool apart(List<int> ticks) {
    for (var i = 1; i < ticks.length; i++) {
      final gap =
          wide(ticks[i]) -
          width(ticks[i]) / 2 -
          wide(ticks[i - 1]) -
          width(ticks[i - 1]) / 2;
      if (gap < 6) return false;
    }
    return true;
  }

  final shown = [
    for (final count in [7, 4, 2])
      if (apart(ticks(count))) ticks(count),
    [n - 1],
  ].first;
  expect(
    [for (final (text, _, _) in drawn) text.data],
    [for (final index in shown) label(index)],
    reason: name,
  );
  // With the first date hidden, the plot starts after the labels again.
  expect(
    reserve,
    closeTo(shown.length == 1 ? widest + 12 : wideStart, 0.01),
    reason: name,
  );

  var lowest = double.negativeInfinity;
  var leftmost = double.infinity;
  for (final (i, (text, paragraph, box)) in drawn.indexed) {
    final date = '$name ${text.data}';
    // Whole on one line, at its own width, centred on its own point.
    expect(paragraph.didExceedMaxLines, isFalse, reason: date);
    expect(box.width, closeTo(width(shown[i]), 0.01), reason: date);
    expect(
      box.width,
      closeTo(paragraph.getMaxIntrinsicWidth(double.infinity), 0.01),
      reason: date,
    );
    expect(
      box.center.dx,
      closeTo(chartRect.left + reserve + x(shown[i]), 0.01),
      reason: date,
    );
    // No glyph pixel outside the card's rounded edge, which clips it, or
    // the scrolled view; the first date clear of the rate labels.
    final (ink, inkBaseline) = await _ink(tester, text.data!, style, scale);
    final drop =
        paragraph.computeDistanceToActualBaseline(TextBaseline.alphabetic) -
        inkBaseline;
    for (final pixel in ink) {
      final square = (box.topLeft + pixel + Offset(0, drop)) & const Size(1, 1);
      lowest = lowest > square.bottom ? lowest : square.bottom;
      if (i == 0) leftmost = math.min(leftmost, square.left);
      for (final corner in [
        square.topLeft,
        square.topRight,
        square.bottomLeft,
        square.bottomRight,
      ]) {
        expect(clip.inflate(0.01).contains(corner), isTrue, reason: date);
        expect(view.inflate(0.01).contains(corner), isTrue, reason: date);
      }
      if (i == 0) {
        for (final (rate, rateBox) in rates) {
          expect(
            rateBox.overlaps(square),
            isFalse,
            reason: '$date and ${rate.data}',
          );
        }
      }
    }
  }
  // The first date's glyphs from the content padding on, the last date
  // ending at it (owner, 2026-11-18, TOOLS-43.1 B + note; 2026-11-19).
  expect(drawn.first.$3.left, greaterThanOrEqualTo(card.left + 16 - 0.01));
  expect(leftmost, greaterThanOrEqualTo(card.left + 16 - 0.5), reason: name);
  expect(
    drawn.last.$3.right,
    closeTo(chartRect.right + last / 2, 0.01),
    reason: name,
  );
  expect(drawn.last.$3.right, lessThanOrEqualTo(card.right - 16 + 0.5));
  if (last > 40) {
    expect(drawn.last.$3.right, closeTo(card.right - 16, 0.5), reason: name);
  }
  for (var i = 1; i < drawn.length; i++) {
    expect(
      drawn[i].$3.left - drawn[i - 1].$3.right,
      greaterThanOrEqualTo(6),
      reason: '$name ${drawn[i - 1].$1.data} and ${drawn[i].$1.data}',
    );
  }

  // Every point, the rate labels setting the plot's left edge (three to
  // five on round rates since TOOLS-50.5 A), the plot's height and the
  // tooltip stay.
  final bar = chart.data.lineBarsData.single;
  expect(bar.spots.map((spot) => spot.x), [
    for (var i = 0; i < n; i++) i.toDouble(),
  ], reason: name);
  expect(rates.length, inInclusiveRange(3, 5), reason: name);
  // The labels keep their 6 px gap to the plot.
  for (final (rate, rateBox) in rates) {
    expect(
      rateBox.right,
      closeTo(chartRect.left + reserve - 6, 0.01),
      reason: '$name ${rate.data}',
    );
  }
  expect(chartRect.height, 220, reason: name);
  final items = chart.data.lineTouchData.touchTooltipData.getTooltipItems([
    LineBarSpot(bar, 0, bar.spots[1]),
  ]);
  final day = days[1];
  expect(
    items.single!.text,
    endsWith(
      '\n${day.year}-${day.month.toString().padLeft(2, '0')}-'
      '${day.day.toString().padLeft(2, '0')}',
    ),
    reason: name,
  );

  // The date row: 14 px as on main at the app's default Text size, and
  // wherever the last date fits its 40 px, where the card and the chart
  // are main's too; taller only where a glyph would pass the card's edge.
  final row =
      tester.getRect(find.byType(RateSparkline)).height - chartRect.height - 2;
  if (themeSize == 14) expect(row, closeTo(14, 0.01), reason: name);
  final fit = _mainFit[fitKey];
  if (last <= 40) {
    expect(fit, isNotNull, reason: name);
    final (cardWidth, cardHeight, chartIn) = fit!;
    expect(row, closeTo(14, 0.01), reason: name);
    expect(card.width, closeTo(cardWidth, 0.01), reason: name);
    expect(card.height, closeTo(cardHeight, 0.01), reason: name);
    final at = chartRect.shift(-card.topLeft);
    for (final (now, then) in [
      (at.left, chartIn.left),
      (at.top, chartIn.top),
      (at.width, chartIn.width),
      (at.height, chartIn.height),
    ]) {
      expect(now, closeTo(then, 0.01), reason: name);
    }
  }
  expect(tester.takeException(), isNull, reason: name);
  return '${drawn.length} dates, '
      '${(leftmost - card.left - 16).toStringAsFixed(1)} px left, '
      '${(card.right - drawn.last.$3.right).toStringAsFixed(1)} px right, '
      '${(card.bottom - lowest).toStringAsFixed(1)} px below, '
      'row ${row.toStringAsFixed(1)}';
}

void main() {
  setUpAll(() async {
    await loadRealFonts(materialIcons: true);
    final flags = await rootBundle.load('assets/fonts/TwemojiMozilla.ttf');
    await (FontLoader('TwemojiFlags')..addFont(Future.value(flags))).load();
  });

  Future<void> charts(
    WidgetTester tester, {
    required String language,
    required double scale,
    required double width,
    double themeSize = 14,
    bool bold = false,
    Iterable<String> pairs = const [
      'CNY→USD',
      'IDR→USD',
      'USD→JPY',
      'EUR→KRW',
      'one-digit rates',
    ],
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, width > 1000 ? 800 : 844);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    if (bold) {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(boldText: true);
    }
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final drew = <String>[];
    for (final pairName in pairs) {
      for (final range in FxRange.values) {
        final days = await _open(
          tester,
          language: language,
          pair: _pairs[pairName]!,
          range: range,
          themeSize: themeSize,
        );
        final name =
            '$language size ${themeSize.toInt()} ×$scale ${width.toInt()}'
            '${bold ? ' bold' : ''} $pairName ${range.name}';
        drew.add(
          '$pairName ${range.name}: '
          '${await _checkDates(tester, days, scale: scale, name: name, fitKey: '$language ${themeSize.toInt()} ${width.toInt()}', range: range, language: language, themeSize: themeSize, bold: bold)}',
        );
      }
    }
    debugPrint(
      'DATES $language size ${themeSize.toInt()} ×$scale ${width.toInt()}'
      '${bold ? ' bold' : ''}: $drew',
    );
  }

  group('Convert history: each date whole, centred on its point', () {
    for (final language in ['en', 'zh']) {
      for (final scale in [1.0, 1.3, 2.0]) {
        for (final width in [320.0, 360.0, 390.0, 412.0, 600.0, 1280.0]) {
          testWidgets(
            '$language ×$scale ${width.toInt()} px',
            (tester) =>
                charts(tester, language: language, scale: scale, width: width),
          );
        }
      }
    }

    // The system's Bold text widens each date.
    for (final width in [320.0, 360.0]) {
      testWidgets(
        'bold ×2.0 ${width.toInt()} px',
        (tester) => charts(
          tester,
          language: 'en',
          scale: 2,
          width: width,
          bold: true,
          pairs: const ['IDR→USD'],
        ),
      );
    }
  });

  group('Convert history at a larger app Text size', () {
    for (final themeSize in [16.0, 18.0, 20.0]) {
      for (final language in ['en', 'zh']) {
        for (final scale in [1.0, 1.5, 2.0]) {
          for (final width in [320.0, 360.0, 412.0, 1280.0]) {
            testWidgets(
              'size ${themeSize.toInt()} $language ×$scale ${width.toInt()} px',
              (tester) => charts(
                tester,
                language: language,
                scale: scale,
                width: width,
                themeSize: themeSize,
              ),
            );
          }
        }
      }
      testWidgets(
        'size ${themeSize.toInt()} bold ×2.0 320 px',
        (tester) => charts(
          tester,
          language: 'en',
          scale: 2,
          width: 320,
          themeSize: themeSize,
          bold: true,
        ),
      );
    }
  });

  // Rate labels of ten digits leave a 320 px chart at the largest app and
  // system text no room for the end dates' room: fl_chart's row of labels
  // overflowed. The first date's room goes, then the last date's beyond
  // 20 px, as on main, which fits by 1.8 px.
  group('Convert history with ten-digit rate labels', () {
    for (final (language, bold) in [
      ('en', false),
      ('zh', false),
      ('en', true),
    ]) {
      for (final end in [DateTime(2026, 12, 22), DateTime(2026, 9, 8)]) {
        testWidgets('$language${bold ? ' bold' : ''} size 20 ×2.0 320 px, '
            'last date ${_short(end)}', (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = const Size(320, 844);
          tester.platformDispatcher.textScaleFactorTestValue = 2;
          if (bold) {
            tester.platformDispatcher.accessibilityFeaturesTestValue =
                const FakeAccessibilityFeatures(boldText: true);
          }
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          addTearDown(
            tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
          );
          final errors = <FlutterErrorDetails>[];
          final reported = FlutterError.onError;
          FlutterError.onError = errors.add;
          final List<DateTime> days;
          try {
            days = await _open(
              tester,
              language: language,
              pair: ('BTC', 'IDR', 1700000000.0, 1750000000.0),
              range: FxRange.week,
              themeSize: 20,
              window: _workingDays(
                DateTime(end.year, end.month, end.day - 6),
                end,
              ),
            );
          } finally {
            FlutterError.onError = reported;
          }
          expect([
            for (final error in errors) error.exceptionAsString(),
          ], isEmpty);
          final chart = tester.widget<LineChart>(find.byType(LineChart));
          final chartRect = tester.getRect(find.byType(LineChart));
          final card = tester.getRect(_card);
          final reserve =
              chart.data.titlesData.leftTitles.sideTitles.reservedSize;
          // Main's room and start: the plot no narrower than nothing.
          expect(chartRect.right, closeTo(card.right - 16 - 20, 0.01));
          expect(chartRect.width - reserve, greaterThanOrEqualTo(0));
          // The last date alone, centred on its point.
          final dates = find.descendant(
            of: find.byType(RateSparkline),
            matching: find.byWidgetPredicate(
              (widget) => widget is Text && (widget.data ?? '').contains('/'),
            ),
          );
          expect(
            [for (final e in dates.evaluate()) (e.widget as Text).data],
            [_short(days.last)],
          );
          expect(
            tester.getRect(dates).center.dx,
            closeTo(chartRect.right, 0.01),
          );
          expect(tester.takeException(), isNull);
        });
      }
    }
  });

  // When only the last date shows, the first date's room serves nothing:
  // the plot starts after the rate labels. A chart this narrow, with
  // one-digit rates at the largest text, hides the first date; at 90 px
  // the first date's room is what leaves the plot no width, so it goes
  // and the last date keeps its own.
  for (final width in [180.0, 90.0]) {
    testWidgets('a hidden first date leaves the plot to start after the '
        'labels, ${width.toInt()} px', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final days = _windows[FxRange.week]!;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.light(
            themeSize: 20,
            font: const AppFont(family: 'Roboto'),
          ),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: width,
                child: RateSparkline(
                  points: [
                    for (var i = 0; i < days.length; i++)
                      (date: days[i], rate: 2 + 7 * i / (days.length - 1)),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final dates = find.descendant(
        of: find.byType(RateSparkline),
        matching: find.byWidgetPredicate(
          (widget) => widget is Text && (widget.data ?? '').contains('/'),
        ),
      );
      expect(
        [for (final e in dates.evaluate()) (e.widget as Text).data],
        [_short(days.last)],
      );
      final chart = tester.widget<LineChart>(find.byType(LineChart));
      var widest = 0.0;
      for (final element
          in find
              .descendant(
                of: find.byType(LineChart),
                matching: find.byType(Text),
              )
              .evaluate()) {
        final rate = element.widget as Text;
        final painter = TextPainter(
          text: TextSpan(text: rate.data, style: rate.style),
          textDirection: TextDirection.ltr,
          textScaler: const TextScaler.linear(2),
        )..layout();
        widest = math.max(widest, painter.width);
        painter.dispose();
      }
      final first = TextPainter(
        text: TextSpan(
          text: _short(days.first),
          style: tester.widget<Text>(dates).style,
        ),
        textDirection: TextDirection.ltr,
        textScaler: const TextScaler.linear(2),
      )..layout();
      // The first date would want more room than the labels leave.
      expect(first.width / 2, greaterThan(widest + 12));
      first.dispose();
      expect(
        chart.data.titlesData.leftTitles.sideTitles.reservedSize,
        closeTo(widest + 12, 0.01),
      );
      final last = TextPainter(
        text: TextSpan(
          text: _short(days.last),
          style: tester.widget<Text>(dates).style,
        ),
        textDirection: TextDirection.ltr,
        textScaler: const TextScaler.linear(2),
      )..layout();
      // The last date keeps its room, centred on its point.
      final chartRect = tester.getRect(find.byType(LineChart));
      expect(
        chartRect.right,
        closeTo(
          tester.getRect(find.byType(RateSparkline)).right - last.width / 2,
          0.01,
        ),
      );
      last.dispose();
      expect(chartRect.width, greaterThanOrEqualTo(widest + 12));
      expect(tester.getRect(dates).center.dx, closeTo(chartRect.right, 0.01));
      expect(tester.takeException(), isNull);
    });
  }

  // Thirteen-digit rate labels overflow fl_chart's row of labels on main
  // too, by 9.3 px at the app's Text size 16, 200%, 320 px. There the
  // chart keeps main's layout as it was, its 14 px date row included,
  // and the same overflow (88d06d4c: card, and the chart in it).
  for (final (language, cardHeight, chartTop) in [
    ('en', 550.0, 298.0),
    ('zh', 533.0, 281.0),
  ]) {
    testWidgets('$language thirteen-digit rate labels keep main\'s layout '
        'where it overflows', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 844);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final errors = <FlutterErrorDetails>[];
      final reported = FlutterError.onError;
      FlutterError.onError = errors.add;
      try {
        await _open(
          tester,
          language: language,
          pair: ('BTC', 'IRR', 4.3e12, 4.4e12),
          range: FxRange.week,
          themeSize: 16,
        );
      } finally {
        FlutterError.onError = reported;
      }
      expect(
        [for (final error in errors) error.exceptionAsString()],
        ['A RenderFlex overflowed by 9.3 pixels on the right.'],
      );
      final card = tester.getRect(_card);
      final chartRect = tester.getRect(find.byType(LineChart));
      expect(
        tester.getRect(find.byType(RateSparkline)).height -
            chartRect.height -
            2,
        closeTo(14, 0.01),
      );
      expect(card.width, closeTo(288, 0.01));
      expect(card.height, closeTo(cardHeight, 0.01));
      final at = chartRect.shift(-card.topLeft);
      for (final (now, then) in [
        (at.left, 16.0),
        (at.top, chartTop),
        (at.width, 236.0),
        (at.height, 220.0),
      ]) {
        expect(now, closeTo(then, 0.01));
      }
    });
  }
}
