import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:flutter_test/flutter_test.dart';

String _d(DateTime t) => t.toIso8601String().substring(0, 10);

void main() {
  test('REG-121.11 holiday-lagged observations retain chart ranges', () {
    final series = [
      (date: DateTime(2025, 12, 1), rate: 1.0),
      (date: DateTime(2026, 12, 24), rate: 2.0),
    ];
    expect(
      FxHistoryController.availableRanges(series, DateTime(2026, 12, 28)),
      FxRange.values,
    );
  });

  group('FxRange.startFrom windows', () {
    test('week is exactly 7 inclusive calendar days', () {
      final today = DateTime(2026, 7, 27);
      final start = FxRange.week.startFrom(today);
      expect(_d(start), '2026-07-21');
      expect(today.difference(start).inDays, 6, reason: '7 days inclusive');
    });

    test('month never rolls into the wrong month when the day overflows', () {
      // Feb has no 31st: a naive month-1 normalizes FORWARD to 3 Mar, which
      // would put the window start inside the SAME month.
      expect(_d(FxRange.month.startFrom(DateTime(2026, 3, 31))), '2026-02-28');
      expect(_d(FxRange.month.startFrom(DateTime(2026, 3, 30))), '2026-02-28');
      expect(_d(FxRange.month.startFrom(DateTime(2026, 3, 29))), '2026-02-28');
      // Leap Feb has 29.
      expect(_d(FxRange.month.startFrom(DateTime(2024, 3, 31))), '2024-02-29');
      // 30-day month.
      expect(_d(FxRange.month.startFrom(DateTime(2026, 5, 31))), '2026-04-30');
    });

    test('month crosses the year boundary', () {
      expect(_d(FxRange.month.startFrom(DateTime(2026, 1, 15))), '2025-12-15');
      expect(_d(FxRange.month.startFrom(DateTime(2026, 1, 31))), '2025-12-31');
    });

    test('year handles the leap day without rolling into March', () {
      // 29 Feb has no counterpart in a non-leap year; clamp to 28 Feb rather
      // than normalizing forward to 1 Mar.
      expect(_d(FxRange.year.startFrom(DateTime(2024, 2, 29))), '2023-02-28');
      expect(_d(FxRange.year.startFrom(DateTime(2026, 7, 27))), '2025-07-27');
    });

    test('every window spans >= 6 days, so 7 axis labels stay distinct', () {
      // Below 6 days, two of the 7 evenly-spaced labels would land on the same
      // date. Sweep a full leap year of "today" values for all ranges.
      for (var i = 0; i < 366; i++) {
        final today = DateTime(2024, 1, 1).add(Duration(days: i));
        for (final r in FxRange.values) {
          final span = today.difference(r.startFrom(today)).inDays;
          expect(
            span,
            greaterThanOrEqualTo(6),
            reason: '${r.name} on ${_d(today)} spanned only $span days',
          );
          // The 7 labels must resolve to 7 distinct day offsets.
          final offsets = {for (var k = 0; k < 7; k++) (span * k / 6).round()};
          expect(
            offsets.length,
            7,
            reason:
                '${r.name} on ${_d(today)} (span ${span}d) '
                'produced duplicate labels',
          );
        }
      }
    });
  });
}
