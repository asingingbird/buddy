import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/activity_registry.dart';
import '../../core/operation_owner.dart';
import '../../data/repos/repos_provider.dart';
import '../../l10n/app_localizations.dart';
import '../../services/convert/fx_client.dart';
import '../../services/llm/llm_service.dart' show LlmCancelToken;
import 'convert_controller.dart' show convertOperationOwnerProvider;

final fxHistoryClientProvider = Provider<FxClient>((ref) => FxClient());

/// History window the user can switch between.
enum FxRange { week, month, year }

extension FxRangeX on FxRange {
  String label(AppLocalizations l10n) => switch (this) {
    FxRange.week => l10n.convertRangeWeek,
    FxRange.month => l10n.convertRangeMonth,
    FxRange.year => l10n.convertRangeYear,
  };

  /// Start date (local) for this window, relative to today. Both endpoints are
  /// inclusive.
  ///
  /// Month and year use CALENDAR arithmetic, not a fixed day count, so the window
  /// means what it says regardless of month length or leap years: "last month"
  /// from 31 Mar is 28 Feb–31 Mar, and "last year" from a leap day lands on 28 Feb.
  ///
  /// The day is CLAMPED to the target month's length, because DateTime normalizes
  /// overflow forward and that produced badly wrong windows: a naive
  /// `DateTime(y, month-1, 31)` for 31 Mar gave 3 Mar — a 28-day window inside the
  /// SAME month — and 29 Feb minus a year gave 1 Mar.
  ///
  /// The axis draws 7 evenly-spaced date labels across whatever span this yields.
  /// Safe for any span of 6 days or more; only spans of 1–5 days would force two
  /// labels onto one date (verified by enumeration), and the shortest window here
  /// is 6 days.
  DateTime startFrom(DateTime today) => switch (this) {
    // 6, not 7: inclusive endpoints make this exactly 7 calendar days.
    FxRange.week => today.subtract(const Duration(days: 6)),
    FxRange.month => _clampedDay(today.year, today.month - 1, today.day),
    FxRange.year => _clampedDay(today.year - 1, today.month, today.day),
  };

  /// [year]/[month]/[day] with `month` normalized (0 → last December) and `day`
  /// clamped to that month's length, so no date ever rolls into the next month.
  static DateTime _clampedDay(int year, int month, int day) {
    // Normalize the month into 1..12, carrying into the year.
    var y = year;
    var m = month;
    while (m < 1) {
      m += 12;
      y -= 1;
    }
    while (m > 12) {
      m -= 12;
      y += 1;
    }
    // Day 0 of the NEXT month is the last day of this one.
    final lastDay = DateTime(y, m + 1, 0).day;
    return DateTime(y, m, day < lastDay ? day : lastDay);
  }
}

/// One point in the sparkline.
typedef FxPoint = ({DateTime date, double rate});

/// Status of a history request.
enum FxHistoryPhase { idle, loading, done, unsupported, error }

class FxHistoryState {
  const FxHistoryState({
    this.phase = FxHistoryPhase.idle,
    this.points = const [],
    this.availableRanges = const [],
    this.range,
    this.error,
    this.from,
    this.to,
  });
  final FxHistoryPhase phase;
  final List<FxPoint> points;
  final List<FxRange> availableRanges;
  final FxRange? range;
  final Object? error;
  final String? from;
  final String? to;

  FxHistoryState copyWith({FxHistoryPhase? phase, List<FxPoint>? points}) =>
      FxHistoryState(
        phase: phase ?? this.phase,
        points: points ?? this.points,
        availableRanges: availableRanges,
        range: range,
        error: error,
        from: from,
        to: to,
      );
}

/// Fetches + caches FX rate history for a pair, shown for a range. Cache is
/// keyed FROM_TO, each holding the pair's full-year series that every range
/// is sliced from, with the local day it was fetched on; it is persisted, and
/// a new local-timezone day invalidates it (the API only updates daily, so
/// intra-day refetches are wasteful).
class FxHistoryController extends Notifier<FxHistoryState> {
  @override
  FxHistoryState build() {
    final operations = _operations;
    ref.onDispose(() => operations.cancel('history'));
    ref.onDispose(_activity.releaseAll);
    return const FxHistoryState(phase: FxHistoryPhase.loading);
  }

  // v3 only stores Frankfurter v2 series; old CDN series cannot be credited
  // to Frankfurter or used to infer its coverage.
  static const _cacheKey = 'convert.fx.history.cache.v3';

  /// In-memory cache: 'FROM_TO' -> the FULL-YEAR daily series. Week/month views
  /// are DERIVED from this by slicing, so switching range never hits the API —
  /// the year is a superset of the shorter windows. Reset when the local day
  /// rolls (the API only updates daily).
  final Map<String, List<FxPoint>> _cache = {};
  String? _cacheDay;
  Future<void>? _loadingCache;

  /// History loads, registered so quitting asks; the history cache is in no
  /// backup, so they leave Back up available.
  final _activity = ActivityOwner(Activity.currency);
  late final KeyedOperationOwner<String, LlmCancelToken> _operations = ref.read(
    convertOperationOwnerProvider,
  );

  /// The device's clock, local time as [DateTime.now] reads it: the
  /// request's start date and the local day the cache and the chart's
  /// ranges keep. A test sets a moment whose local and UTC dates differ.
  @visibleForTesting
  static DateTime Function() now = DateTime.now;

  /// The first day the history request asks for, from the moment [at]: a
  /// week before the year that ends on [at]'s UTC date, counted in calendar
  /// days. A week's lead keeps a weekend or holiday fixing from looking like
  /// a gap at the start of the year. The local date would tell the service
  /// the device's UTC offset near midnight, and a week of local days, 23 or
  /// 25 hours long across a DST change, its zone's rules (owner, 2026-11-26,
  /// PA-api-3). A date, as the series' dates are: its fields are what goes.
  @visibleForTesting
  static DateTime historyStart(DateTime at) {
    final utc = at.toUtc();
    final yearBack = FxRange.year.startFrom(
      DateTime(utc.year, utc.month, utc.day),
    );
    return DateTime(yearBack.year, yearBack.month, yearBack.day - 7);
  }

  static String _dayKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// Cache key for a pair's full-year series (range-independent: one fetch feeds
  /// every window).
  static String _key(String from, String to) => '${from}_$to';

  /// Slice a window ending at the source's actual as-of date, not at today.
  /// A delayed feed still has observations; do not select an empty recent window.
  static List<FxPoint> _slice(List<FxPoint> series, FxRange range) {
    final start = _dateOnly(range.startFrom(series.last.date));
    return [
      for (final p in series)
        if (!_dateOnly(p.date).isBefore(start)) p,
    ];
  }

  static DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

  /// Only expose windows actually spanned by the returned source observations.
  /// Windows end at the latest observation (shown as the chart's as-of date).
  /// A newly supported currency must still cover that window's start.
  static List<FxRange> availableRanges(List<FxPoint> series, DateTime today) {
    if (series.length < 2) return [];
    final last = _dateOnly(series.last.date);
    final end = last.isAfter(_dateOnly(today)) ? today : last;
    return [
      for (final range in FxRange.values)
        if (!_dateOnly(
          series.first.date,
        ).isAfter(_dateOnly(range.startFrom(end))))
          range,
    ];
  }

  void _showSeries(List<FxPoint> series, FxRange requested) {
    final ranges = availableRanges(series, now());
    if (ranges.isEmpty) {
      state = FxHistoryState(
        phase: FxHistoryPhase.unsupported,
        from: state.from,
        to: state.to,
      );
      return;
    }
    final range = ranges.contains(requested) ? requested : ranges.last;
    state = FxHistoryState(
      phase: FxHistoryPhase.done,
      points: _slice(series, range),
      availableRanges: ranges,
      range: range,
      from: state.from,
      to: state.to,
    );
  }

  /// Loads history for [from]->[to] over [range]. Always fetches (or reuses) the
  /// FULL-YEAR series once per pair, then derives the requested window locally —
  /// so switching to Last month / Last week after Last year costs no API call.
  /// Safe to call repeatedly.
  Future<void> load(String from, String to, FxRange range) =>
      _activity.run(() => _load(from, to, range));

  Future<void> _load(String from, String to, FxRange range) async {
    final ticket = _operations.begin('history');
    final cancel = LlmCancelToken();
    _operations.attach('history', ticket, cancel);
    // Every state names its pair, so a card made again can tell whether
    // it is for the pair it shows.
    final f = from.trim().toUpperCase();
    final t = to.trim().toUpperCase();
    try {
      if (f.isEmpty || t.isEmpty || f == t) {
        state = FxHistoryState(
          phase: FxHistoryPhase.unsupported,
          from: f,
          to: t,
        );
        return;
      }

      state = FxHistoryState(phase: FxHistoryPhase.loading, from: f, to: t);
      await (_loadingCache ??= _ensureLoaded());
      if (!ref.mounted || ticket.isStale || cancel.isCancelled) return;
      _rollDayIfNeeded();

      final key = _key(f, t);
      final cached = _cache[key];
      if (cached != null) {
        _showSeries(cached, range);
        return;
      }

      // Swap optimization: if the INVERSE pair's year is cached, invert it
      // (rate → 1/rate) instead of refetching — swapping From/To is just the
      // reciprocal series.
      final inverse = _cache[_key(t, f)];
      if (inverse != null) {
        final inverted = [
          for (final p in inverse)
            if (p.rate != 0) (date: p.date, rate: 1.0 / p.rate),
        ];
        _cache[key] = inverted;
        unawaited(_saveCache());
        _showSeries(inverted, range);
        return;
      }

      state = state.copyWith(phase: FxHistoryPhase.loading);
      final points = await ref
          .read(fxHistoryClientProvider)
          .history(f, t, historyStart(now()), cancel: cancel);
      if (!ref.mounted || ticket.isStale || cancel.isCancelled) return;
      if (points == null) {
        // A successful response has no history for this pair.
        state = FxHistoryState(
          phase: FxHistoryPhase.unsupported,
          from: f,
          to: t,
        );
        return;
      }
      _cache[key] = points;
      unawaited(_saveCache());
      _showSeries(points, range);
    } catch (error) {
      if (ref.mounted && ticket.isCurrent && !cancel.isCancelled) {
        state = FxHistoryState(
          phase: FxHistoryPhase.error,
          error: error,
          from: f,
          to: t,
        );
      }
    } finally {
      _operations.release('history', ticket);
    }
  }

  void _rollDayIfNeeded() {
    final today = _dayKey(now());
    if (_cacheDay != today) {
      _cache.clear();
      _cacheDay = today;
      unawaited(_saveCache());
    }
  }

  Future<void> _ensureLoaded() async {
    try {
      final raw = await ref.read(settingsRepoProvider).getString(_cacheKey);
      if (!ref.mounted) return;
      if (raw == null || raw.isEmpty) return;
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final today = _dayKey(now());
      if (json['day'] != today) return; // stale day → start empty
      _cacheDay = today;
      final series = json['series'] as Map<String, dynamic>?;
      if (series == null) return;
      series.forEach((k, v) {
        if (v is List) {
          _cache[k] = [
            for (final e in v)
              if (e is Map && e['d'] is String && e['r'] is num)
                (
                  date: DateTime.parse(e['d'] as String),
                  rate: (e['r'] as num).toDouble(),
                ),
          ];
        }
      });
    } catch (_) {
      // Corrupt cache is non-fatal — start empty.
    }
  }

  Future<void> _saveCache() async {
    try {
      final series = <String, dynamic>{
        for (final entry in _cache.entries)
          entry.key: [
            for (final p in entry.value)
              {'d': p.date.toIso8601String(), 'r': p.rate},
          ],
      };
      await ref
          .read(settingsRepoProvider)
          .setString(
            _cacheKey,
            jsonEncode({'day': _cacheDay ?? _dayKey(now()), 'series': series}),
          );
    } catch (_) {
      // Persistence is best-effort.
    }
  }
}

final fxHistoryControllerProvider =
    NotifierProvider<FxHistoryController, FxHistoryState>(
      FxHistoryController.new,
    );
