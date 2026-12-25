// The history request's start date follows the UTC date, never the device's
// own (owner, 2026-11-26: Buddy sends no implicit user information, such as
// the time zone; PA-api-3). The device clock at UTC+14 (ClockAtPlus14) tells
// the two dates apart in any zone the suite runs in. The moments' own local
// dates differ from UTC's only under a zone far from UTC, such as
// TZ=Pacific/Kiritimati (+14) or TZ=America/New_York (-5/-4); the DST cases
// need a zone whose clocks spring forward that week (America/New_York,
// Europe/Berlin, America/Santiago) and are skipped, saying so, elsewhere.
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/services/convert/fx_client.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/kiritimati_clock.dart';

String _day(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// Moments just after and just before UTC midnight: in every zone at least
/// half an hour from UTC, one of them falls on another local date.
const _moments = [
  (utc: '2026-11-26T00:30:00Z', from: '2025-11-19'),
  (utc: '2026-11-26T23:30:00Z', from: '2025-11-19'),
  // Beside a leap day, where a local date a day off lands its year back in
  // another month.
  (utc: '2028-03-01T00:30:00Z', from: '2027-02-22'),
  (utc: '2028-02-29T23:30:00Z', from: '2027-02-21'),
];

/// Moments whose week back crosses a spring-forward: a day 23 hours long
/// in a zone with daylight saving time (the US on 2026-03-08, the EU on
/// 2026-03-29, Chile at midnight on 2026-09-06).
const _dstMoments = [
  (utc: '2027-03-15T12:00:00Z', from: '2026-03-08'),
  (utc: '2027-04-02T12:00:00Z', from: '2026-03-26'),
  (utc: '2027-09-13T12:00:00Z', from: '2026-09-06'),
];

/// Whether this run's zone springs forward (a local day 23 hours long) in
/// the seven days from [from]: only then can a week counted in 24-hour steps
/// land on another date than one counted in calendar days.
bool _springsForwardInWeekFrom(String from) {
  final start = DateTime.parse(from);
  for (var i = 0; i < 7; i++) {
    final day = DateTime(start.year, start.month, start.day + i);
    final next = DateTime(start.year, start.month, start.day + i + 1);
    if (next.difference(day) < const Duration(hours: 24)) return true;
  }
  return false;
}

void main() {
  final zone = DateTime.now().timeZoneName;

  group('historyStart follows the UTC date ($zone)', () {
    test('a device clock on another date than UTC (UTC+14), in any zone', () {
      // Local Wednesday 1 January 2031, 02:30; UTC Tuesday 31 December 2030:
      // a year back from the UTC date is 2029-12-31, and a week before it
      // 2029-12-24 (the local date would give 2029-12-25).
      final start = FxHistoryController.historyStart(ClockAtPlus14());
      expect(_day(start), '2029-12-24');
      expect(start.isUtc, isFalse);
    });

    for (final m in [..._moments, ..._dstMoments]) {
      final dst = _dstMoments.contains(m);
      test(
        'at ${m.utc} it is ${m.from}, whatever the device zone'
        '${dst ? ' (a spring-forward in its week)' : ''}',
        () {
          final at = DateTime.parse(m.utc);
          // As the device's clock reads it, and as an instant in UTC.
          expect(_day(FxHistoryController.historyStart(at.toLocal())), m.from);
          expect(_day(FxHistoryController.historyStart(at)), m.from);
          // A date: midnight, as the series' dates parse.
          final start = FxHistoryController.historyStart(at.toLocal());
          expect(start, DateTime.parse(m.from));
          expect(start.isUtc, isFalse);
        },
        skip: dst && !_springsForwardInWeekFrom(m.from)
            ? '$zone has no spring-forward in the week from ${m.from}, so '
                  'a week of 24-hour steps lands on the same date here; run '
                  'it under TZ=America/New_York, Europe/Berlin or '
                  'America/Santiago'
            : false,
      );
    }
  });

  group('the request sends the UTC date ($zone)', () {
    late List<Uri> sent;
    late ProviderContainer c;
    late AppDatabase db;

    setUp(() {
      sent = [];
      db = AppDatabase(NativeDatabase.memory());
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              sent.add(options.uri);
              handler.resolve(
                Response(
                  requestOptions: options,
                  data: <dynamic>[
                    {'date': '2029-06-08', 'rate': 0.14},
                    {'date': '2029-06-14', 'rate': 0.14},
                    {'date': '2030-06-14', 'rate': 0.15},
                  ],
                ),
              );
            },
          ),
        );
      c = ProviderContainer(
        overrides: [
          settingsRepoProvider.overrideWithValue(SettingsRepo(db)),
          fxHistoryClientProvider.overrideWithValue(FxClient(dio)),
        ],
      );
    });

    tearDown(() async {
      FxHistoryController.now = DateTime.now;
      c.dispose();
      await db.close();
    });

    test('a device clock at UTC+14: from=2029-12-24, in any zone', () async {
      // The device's date is 2031-01-01 and UTC's 2030-12-31 whatever zone
      // the suite runs in, so a request that used the local date would ask
      // from 2029-12-25.
      FxHistoryController.now = ClockAtPlus14.new;
      await c
          .read(fxHistoryControllerProvider.notifier)
          .load('CNY', 'USD', FxRange.year);
      expect(sent.single.queryParameters, {
        'from': '2029-12-24',
        'base': 'CNY',
        'quotes': 'USD',
      });
    });

    // Another day than the real one, so only the device's clock as the
    // controller reads it can give the date.
    for (final m in const [
      (utc: '2030-06-15T00:30:00Z', from: '2029-06-08'),
      (utc: '2030-06-15T23:30:00Z', from: '2029-06-08'),
    ]) {
      test('at ${m.utc}: from=${m.from}, nothing else dated', () async {
        final at = DateTime.parse(m.utc);
        FxHistoryController.now = at.toLocal;
        await c
            .read(fxHistoryControllerProvider.notifier)
            .load('CNY', 'USD', FxRange.year);
        final rates = sent.single;
        expect(rates.path, '/v2/rates');
        expect(rates.queryParameters, {
          'from': m.from,
          'base': 'CNY',
          'quotes': 'USD',
        });
        // The chart shows the series' own dates, its year ending on the
        // latest, as before.
        final state = c.read(fxHistoryControllerProvider);
        expect(state.phase, FxHistoryPhase.done);
        expect(state.range, FxRange.year);
        expect(
          [for (final p in state.points) p.date],
          [DateTime(2029, 6, 14), DateTime(2030, 6, 14)],
        );
      });
    }
  });
}
