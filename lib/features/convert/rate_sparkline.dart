import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/content_palette.dart';
import '../../ui/tokens.dart';
import 'fx_history_controller.dart';
import 'regional_amount.dart';

@visibleForTesting
class RateChartGeometry {
  const RateChartGeometry({required this.points, this.tickCount = 7});

  final List<FxPoint> points;
  final int tickCount;

  int get n => points.length;

  List<int> get tickIndices {
    if (n == 0) return [];
    if (n == 1) return [0];

    final out = <int>{};
    for (var i = 0; i < tickCount; i++) {
      final frac = i / (tickCount - 1);
      out.add((frac * (n - 1)).round());
    }
    return out.toList()..sort();
  }

  double fractionForIndex(int index) {
    if (n <= 1) return 0.0;
    return index / (n - 1);
  }

  /// The exact horizontal pixel offset of the given index within the plot drawing area
  double pixelPosition(int index, double plotWidth) {
    return fractionForIndex(index) * plotWidth;
  }

  /// [tickIndices] when their labels, [labelWidth] wide and centred on their
  /// points across [plotWidth], stay at least [minGap] apart; otherwise four:
  /// the first, two between and the last, at the same points (owner,
  /// 2026-11-18, REG-303.25 A); where even those would come closer, the
  /// first and the last; and where even those two would, the last alone
  /// (owner, 2026-11-19).
  List<int> spacedTickIndices(
    double plotWidth,
    double Function(int index) labelWidth, {
    double minGap = 6,
  }) {
    for (final count in {
      tickCount,
      if (tickCount > 4) 4,
      if (tickCount > 2) 2,
    }) {
      final ticks = RateChartGeometry(
        points: points,
        tickCount: count,
      ).tickIndices;
      var apart = true;
      for (var i = 1; i < ticks.length && apart; i++) {
        final gap =
            pixelPosition(ticks[i], plotWidth) -
            labelWidth(ticks[i]) / 2 -
            pixelPosition(ticks[i - 1], plotWidth) -
            labelWidth(ticks[i - 1]) / 2;
        apart = gap >= minGap;
      }
      if (apart) return ticks;
    }
    return [n - 1];
  }
}

/// Room right of the last point for a date centred on it: half the 40 px
/// box each date once had, so the last date keeps the card's 16 px content
/// padding (owner, 2026-11-18, TOOLS-43.1 B + note).
const _endRoom = 20.0;

/// How far below its baseline a date's glyphs may reach, in ems: digits and
/// "/" reach at most 0.185 em in Roboto, Noto Sans, Noto Sans CJK, DejaVu
/// Sans, Liberation Sans and Ubuntu (Ubuntu's "/"; Roboto's is 0.061 em).
const _dateGlyphDescent = 0.19;

/// Rate history's rate lines (owner, 2026-11-27, TOOLS-50.5 A): on round
/// values, a step of 1, 2 or 5 times a power of ten, the finest that puts
/// three to five lines between [min] and [max], so equal gaps carry equal
/// steps (0.90, 0.91 … 0.94; 7.10, 7.15 … 7.30; 150, 155, 160). Where none
/// does, a step of 2.5 times a power of ten does, written with one digit
/// more than its power needs: 297.5, 300.0 … 307.5 for 297.25 to 307.94
/// (owner, 2026-11-28, TOOLS-51.5 A). [first] is the lowest line's rate,
/// [count] how many there are, and [decimals] the digits after the point
/// that write the step. A line within a hundredth of the range past either
/// end counts as inside, as the chart draws it.
@visibleForTesting
({double first, double step, int count, int decimals}) rateGrid(
  double min,
  double max,
) {
  final span = max - min;
  assert(span > 0);
  final tol = span / 100;
  ({double first, double step, int count, int decimals})? fallback;
  // From a step under a tenth of the range, coarser and coarser: 1, 2 and 5
  // first, then 2.5.
  final finest = (math.log(span / 10) / math.ln10).floor();
  for (final (mantissas, extraDigit) in const [
    ([1.0, 2.0, 5.0], 0),
    ([2.5], 1),
  ]) {
    for (var exponent = finest; exponent < finest + 12; exponent++) {
      for (final mantissa in mantissas) {
        final step = mantissa * math.pow(10, exponent).toDouble();
        final low = ((min - tol) / step).ceil();
        final high = ((max + tol) / step).floor();
        final count = high - low + 1;
        if (count > 5) continue;
        final grid = (
          first: low * step,
          step: step,
          count: count,
          decimals: math.max(0, extraDigit - exponent),
        );
        if (count >= 3) return grid;
        fallback ??= grid;
      }
    }
  }
  // Not met in 200,000 random ranges (rate_sparkline_test.dart); kept so
  // a range no step fits still draws its lines.
  return fallback!;
}

/// The digits after the point that write a flat series' [rate] as it is,
/// at least two and at most [most] (the tooltip's): 3.6725, 1.00 (owner,
/// 2026-11-28, TOOLS-51.5 A).
@visibleForTesting
int rateOwnDigits(double rate, {required int most}) {
  for (var digits = 2; digits < most; digits++) {
    final scaled = rate.abs() * math.pow(10, digits);
    if ((scaled - scaled.roundToDouble()).abs() <=
        1e-9 * math.max(1.0, scaled)) {
      return digits;
    }
  }
  return math.max(2, most);
}

/// An FX rate history chart (fl_chart line chart): the rate over time with a
/// gradient fill, rate lines on round rates, and the current point marked.
/// Colored green when the rate rose over the window, red when it fell.
class RateSparkline extends StatelessWidget {
  const RateSparkline({
    super.key,
    required this.points,
    this.range,
    this.height = 220,
  });

  final List<FxPoint> points;

  /// The window [points] cover; on Last year the first date carries its year
  /// when the chart spans two calendar years ([dateLabel]).
  final FxRange? range;
  final double height;

  /// The date under the chart at [index] of [points]: month/day, the way the
  /// chart's other labels are; on a Last year chart spanning two calendar
  /// years the first date carries its two-digit year in the order the
  /// language writes a short date (11/25/25, zh 25/11/25), so its two ends,
  /// often the same day a year apart, don't read the same (owner,
  /// 2026-11-25, TOOLS-48 line 3 A).
  @visibleForTesting
  static String dateLabel(
    AppLocalizations l10n,
    List<FxPoint> points,
    int index, {
    FxRange? range,
  }) {
    final d = points[index].date;
    if (index == 0 &&
        range == FxRange.year &&
        points.first.date.year != points.last.date.year) {
      return l10n.convertRangeYearFirstDate(
        '${d.month}',
        '${d.day}',
        (d.year % 100).toString().padLeft(2, '0'),
      );
    }
    return _fmtShort(d);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final muted = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );

    if (points.length < 2) {
      return Padding(
        padding: const EdgeInsets.only(right: _endRoom),
        child: SizedBox(
          height: height,
          child: Center(child: Text(l10n.convertNotEnoughData, style: muted)),
        ),
      );
    }

    final first = points.first;
    final last = points.last;
    final rates = points.map((p) => p.rate).toList();
    final minR = rates.reduce((a, b) => a < b ? a : b);
    final maxR = rates.reduce((a, b) => a > b ? a : b);
    final up = last.rate >= first.rate;
    final line = up
        ? RateTrendPalette.rising(theme.brightness)
        : theme.colorScheme.error;

    // Use index-based x (0..n-1) for FlSpot. This naturally handles all month sizes
    // and missing dates. Tooltip retrieves the point by index.
    final geom = RateChartGeometry(points: points, tickCount: 7);
    final minX = 0.0;
    final maxX = (geom.n - 1).toDouble();

    final spots = [
      for (var i = 0; i < points.length; i++)
        FlSpot(i.toDouble(), points[i].rate - minR),
    ];

    final span = (maxR - minR).abs();
    // A flat series' room above and below its rate.
    final flatPad = maxR.abs() * 0.02 + 0.02;
    // The tooltip's digits: one more than a third of the range needs.
    final decimals = span > 0
        ? (-math.log(span / 3) / math.ln10 - 1e-9).ceil().clamp(0, 12)
        : (-math.log(maxR.abs().clamp(1e-12, double.infinity)) / math.ln10 + 5)
              .ceil()
              .clamp(0, 12);
    // The rate lines and their labels (TOOLS-50.5 A). A flat series (a
    // pegged pair) gets one line, at its rate, in the rate's own digits:
    // its step is wider than the chart, so fl_chart draws that line alone
    // (owner, 2026-11-28, TOOLS-51.5 A).
    final grid = span < 1e-9
        ? (
            first: minR,
            step: flatPad * 100,
            count: 1,
            decimals: rateOwnDigits(minR, most: decimals + 1),
          )
        : rateGrid(minR, maxR);
    // A label is written with the step's digits.
    final labelDecimals = grid.decimals;
    String formatRate(double rate, {bool tooltip = false}) {
      final digits = tooltip ? decimals + 1 : labelDecimals;
      final formatter = regionNumberFormat()
        ..minimumFractionDigits = digits
        ..maximumFractionDigits = digits;
      final figure = formatter.format(rate);
      // Decimal-point regions keep the old digits/grouping. Regions whose
      // separator is neither point nor comma still use their chosen separator.
      return formatter.locale == 'en' ? regionalFigure(figure) : figure;
    }

    var labelWidth = 0.0;
    for (final rate in [
      for (var line = 0; line < grid.count; line++)
        grid.first + line * grid.step,
    ]) {
      final painter = TextPainter(
        text: TextSpan(text: formatRate(rate), style: muted),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      labelWidth = math.max(labelWidth, painter.width);
      painter.dispose();
    }
    final reserve = labelWidth + 12;
    // Y is REBASED so min rate is at y=0 (we subtract minR); labels and
    // tooltips add minR back to recover the real rate. The rate lines stand
    // on the round rates [rateGrid] picks: fl_chart's baseline is the lowest
    // line, rebased, and its interval the step, so its ticks land on them
    // (min/max auto-inclusion off, so no float-duplicate tick beside an edge).
    // The bottom pad lifts the min tick ~16px above the axis bottom so the
    // min-rate label doesn't overlap the start-date X label; the top pad keeps
    // the max tick off the top edge.
    const bottomTitlesReserve = 22.0;
    const minLabelLiftPx = 16.0;
    final plotH = (height - bottomTitlesReserve).clamp(1.0, height);
    final topPad = span < 1e-9 ? flatPad : span * 0.35;
    final baseRange = span + topPad; // range before adding bottomPad
    final frac = (minLabelLiftPx / plotH).clamp(0.0, 0.45);
    final bottomPad = span < 1e-9 ? topPad : (frac * baseRange / (1 - frac));
    // Only render a Y tick that lies within the DATA range [0, span]. fl_chart
    // samples grid ticks across the whole visible range (incl. the top/bottom
    // pad), so without this gate extra ticks appear in the pads. Tolerance =
    // a hundredth of the range, as [rateGrid] counts its lines.
    bool inYRange(double v) {
      if (span < 1e-9) return true;
      final tol = span / 100;
      return v >= -tol && v <= span + tol;
    }

    // Three to five rate lines on round rates (owner, 2026-11-27, TOOLS-50.5
    // A), or a flat series' one (TOOLS-51.5 A): rebased, from the lowest
    // line by the step.
    final yInterval = grid.step;
    final yBaseline = grid.first - minR;

    // Each date's width as drawn (Text adds bold for the system's Bold text),
    // to keep the dates apart and to draw each whole at that width.
    final dateStyle = MediaQuery.boldTextOf(context)
        ? muted?.merge(const TextStyle(fontWeight: FontWeight.bold))
        : muted;
    String label(int index) => dateLabel(l10n, points, index, range: range);
    final dateWidths = <int, double>{};
    var dateBaseline = 0.0;
    for (final index in geom.tickIndices) {
      final painter = TextPainter(
        text: TextSpan(text: label(index), style: dateStyle),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      dateWidths[index] = painter.width;
      dateBaseline = painter.computeDistanceToActualBaseline(
        TextBaseline.alphabetic,
      );
      painter.dispose();
    }
    // The last date centred on its point ends at the card's content padding
    // when it is wider than 40 px: the plot narrows, and every date stays
    // centred (owner, 2026-11-18, TOOLS-43.1 B + note; 2026-11-19).
    final endRoom = math.max(_endRoom, dateWidths[points.length - 1]! / 2);
    // The first date likewise starts at the card's content padding at the
    // latest: the plot narrows from the left, and the rate labels move with
    // it, keeping their 6 px gap (owner, 2026-11-18, TOOLS-43.1 B + note;
    // 2026-11-19).
    final plotStart = math.max(reserve, dateWidths[0]! / 2);
    // The dates may hang into the card's 16 px padding below the chart; the
    // row grows when their glyphs would reach past it, so the card grows and
    // the plot keeps its height.
    final dateSize = MediaQuery.textScalerOf(
      context,
    ).scale(dateStyle?.fontSize ?? 14);
    final dateRow = math.max(
      14.0,
      dateBaseline + _dateGlyphDescent * dateSize - AppSpacing.md,
    );

    return LayoutBuilder(
      builder: (context, c) {
        // fl_chart lays the rate labels out in a row as wide as their
        // reserved size, inside the chart: it overflows when the plot would
        // be narrower than nothing. The two end dates can't both show then,
        // so the first date's room goes first, and if that isn't enough the
        // last date's room beyond main's 20 px.
        var start = plotStart;
        var end = endRoom;
        if (c.maxWidth - end - start < 0) start = reserve;
        if (c.maxWidth - end - start < 0) end = _endRoom;
        var plotWidth = c.maxWidth - end - start;
        // Seven dates, or four when seven would come closer than 6 px
        // (owner, 2026-11-18, REG-303.25 A), or the first and the last when
        // four would too, or the last alone when two would (owner,
        // 2026-11-19).
        final tickIndices = geom.spacedTickIndices(
          plotWidth,
          (index) => dateWidths[index]!,
        );
        // The first date hidden, its room serves nothing: the plot starts
        // after the labels again, and the last date stays where it is.
        if (!tickIndices.contains(0)) {
          start = reserve;
          plotWidth = c.maxWidth - end - start;
        }
        // Where main's chart overflowed too, its layout as it was.
        final row = c.maxWidth - _endRoom - reserve < 0 ? 14.0 : dateRow;
        final chart = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: height,
              child: LineChart(
                LineChartData(
                  minX: minX,
                  maxX: maxX,
                  minY: 0 - bottomPad,
                  maxY: span + topPad,
                  baselineY: yBaseline,
                  gridData: FlGridData(
                    show: true,
                    drawVerticalLine: false,
                    // Dashed horizontal lines at the round rates. Gated to the
                    // data range so no line renders in the top/bottom pad
                    // (fl_chart samples the whole visible range).
                    horizontalInterval: yInterval,
                    checkToShowHorizontalLine: inYRange,
                    getDrawingHorizontalLine: (v) => FlLine(
                      color: theme.colorScheme.outlineVariant.withValues(
                        alpha: 0.4,
                      ),
                      strokeWidth: 1,
                      dashArray: const [4, 3],
                    ),
                  ),
                  titlesData: FlTitlesData(
                    show: true,
                    topTitles: const AxisTitles(
                      sideTitles: SideTitles(showTitles: false),
                    ),
                    rightTitles: const AxisTitles(
                      sideTitles: SideTitles(showTitles: false),
                    ),
                    // Y axis: a label for each rate line, its round rate.
                    // min/max auto-inclusion is off so no float-duplicate tick
                    // appears beside an edge. Each label adds minR back to
                    // show the real rate.
                    leftTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        interval: yInterval,
                        reservedSize: start,
                        minIncluded: false,
                        maxIncluded: false,
                        getTitlesWidget: (value, meta) => inYRange(value)
                            ? SideTitleWidget(
                                meta: meta,
                                space: 6,
                                child: Text(
                                  formatRate(value + minR),
                                  style: muted,
                                  maxLines: 1,
                                  softWrap: false,
                                ),
                              )
                            : const SizedBox.shrink(),
                      ),
                    ),
                    // Drawn manually below the chart (see the Row after LineChart)
                    // so each date is aligned to its own point: seven, or four
                    // when seven would crowd, or two when four would.
                    bottomTitles: const AxisTitles(
                      sideTitles: SideTitles(showTitles: false),
                    ),
                  ),
                  borderData: FlBorderData(show: false),
                  lineTouchData: LineTouchData(
                    // Snap to the nearest point even when the cursor isn't on the
                    // line (large threshold = hover anywhere in the chart works).
                    touchSpotThreshold: 1e12,
                    getTouchedSpotIndicator: (bar, indexes) => [
                      for (final _ in indexes)
                        TouchedSpotIndicatorData(
                          FlLine(
                            color: line.withValues(alpha: 0.5),
                            strokeWidth: 1,
                          ),
                          FlDotData(
                            getDotPainter: (s, p, b, i) => FlDotCirclePainter(
                              radius: 4,
                              color: line,
                              strokeWidth: 0,
                            ),
                          ),
                        ),
                    ],
                    touchTooltipData: LineTouchTooltipData(
                      // Keep the tooltip inside the chart so hovering the last/first
                      // point doesn't push the rate+date block past the edge (it was
                      // being truncated at the right border).
                      fitInsideHorizontally: true,
                      fitInsideVertically: true,
                      getTooltipItems: (touched) => [
                        for (final s in touched)
                          LineTooltipItem(
                            // rate + date on hover.
                            '${formatRate(s.y + minR, tooltip: true)}\n'
                            '${_fmtDate(geom.points[s.x.toInt()].date)}',
                            (theme.textTheme.labelSmall ?? const TextStyle())
                                .copyWith(fontWeight: FontWeight.w600),
                          ),
                      ],
                    ),
                  ),
                  lineBarsData: [
                    LineChartBarData(
                      spots: spots,
                      isCurved: true,
                      preventCurveOverShooting: true,
                      color: line,
                      barWidth: 2,
                      dotData: FlDotData(
                        // Only the last (current) point gets a dot.
                        checkToShowDot: (spot, _) => spot.x == maxX,
                        getDotPainter: (spot, pct, bar, idx) =>
                            FlDotCirclePainter(
                              radius: 3,
                              color: line,
                              strokeWidth: 0,
                            ),
                      ),
                      belowBarData: BarAreaData(
                        show: true,
                        color: line.withValues(alpha: 0.12),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            // The date labels, positioned by FRACTION OF PLOT WIDTH so each sits
            // under its own data point. Left inset matches the Y-axis reservedSize so
            // the fractions are measured across the plot.
            Padding(
              padding: EdgeInsets.only(left: start, top: 2),
              child: SizedBox(
                height: row,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    for (final idx in tickIndices)
                      Positioned(
                        // Centred exactly on the fraction, at its own width:
                        // in a 40 px box a larger text size cut "10/19" to
                        // "10/1" (owner, 2026-11-19).
                        left:
                            geom.pixelPosition(idx, plotWidth) -
                            dateWidths[idx]! / 2,
                        width: dateWidths[idx],
                        child: Text(
                          // Date AT this position
                          label(idx),
                          style: muted,
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.visible,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        );
        return Padding(
          padding: EdgeInsets.only(right: end),
          child: chart,
        );
      },
    );
  }

  static String _fmtDate(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// Short axis label: "M/D"; only Last year's first date may need its year
  /// ([dateLabel]).
  static String _fmtShort(DateTime d) => '${d.month}/${d.day}';
}
