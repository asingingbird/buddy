import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/activity_registry.dart';
import '../../core/operation_owner.dart';
import '../../data/repos/repos_provider.dart';
import '../../services/convert/fx_client.dart';
import '../../services/llm/llm_service.dart' show LlmCancelToken;
import '../../services/notification/durable_removal.dart';
import '../../services/settings/app_localizations_provider.dart';
import '../../ui/widgets/error_presenter.dart';
import 'currency_info.dart' show convertListsCurrency;

/// The converter permits spot rates and a history series to overlap. They
/// share one lifecycle owner without superseding each other's keys.
final convertOperationOwnerProvider =
    Provider<KeyedOperationOwner<String, LlmCancelToken>>((ref) {
      final owner = KeyedOperationOwner<String, LlmCancelToken>(
        cancel: (t) => t.cancel(),
      );
      ref.onDispose(owner.cancelAll);
      return owner;
    });

enum FxPhase { idle, working, done, error }

@immutable
class FxResult {
  const FxResult({
    required this.from,
    required this.to,
    required this.amount,
    required this.converted,
    required this.rate,
    this.asOf,
    this.source,
  });
  final String from;
  final String to;
  final double amount;
  final double converted;
  final double rate; // 1 [from] = rate [to]
  final String? asOf;

  /// Where [rate] came from; null for a same-currency result. The screen
  /// credits ExchangeRate-API whenever it supplied the rate.
  final FxSource? source;
}

@immutable
class FxState {
  const FxState({this.phase = FxPhase.idle, this.result, this.error});
  final FxPhase phase;
  final FxResult? result;
  final String? error;

  /// Whether this state holds a rate for [from]→[to] that a new amount can be
  /// converted with at once: one loaded, or one kept for offline use under an
  /// error (TOOLS-02). Over a kept rate the network is asked again only by
  /// Retry, Refresh exchange rate or another pair (owner, 2026-11-25,
  /// TOOLS-48 line 2 A).
  bool holdsRateFor(String from, String to) =>
      (phase == FxPhase.done || phase == FxPhase.error) &&
      result?.from == from &&
      result?.to == to;
}

/// Fetches daily reference rates from keyless FX APIs, then computes the
/// converted amount locally.
class CurrencyController extends Notifier<FxState> {
  static const _cacheKey = 'convert.fxCache';

  @override
  FxState build() {
    final operations = _operations;
    ref.onDispose(() => operations.cancel('rate'));
    ref.onDispose(_activity.releaseAll);
    // Older rates remain available offline; only current-hour pairs skip fetch.
    _cacheReady = Future.microtask(_loadCache);
    return const FxState();
  }

  late final KeyedOperationOwner<String, LlmCancelToken> _operations = ref.read(
    convertOperationOwnerProvider,
  );
  late final Future<void> _cacheReady;

  /// Rate loads, registered so quitting asks; the rate cache is in no backup,
  /// so they leave Back up available.
  final _activity = ActivityOwner(Activity.currency);

  /// Recomputes the converted amount live (as the user types) using the rate
  /// from the current result — no network. Only applies when a rate for the
  /// same [from]→[to] pair is already loaded, or kept under an error, which
  /// then stays with its message and Retry ([FxState.holdsRateFor]);
  /// otherwise does nothing (the caller should [convert] to fetch it).
  void recompute({
    required double amount,
    required String from,
    required String to,
  }) {
    final f = from.trim().toUpperCase();
    final t = to.trim().toUpperCase();
    if (f == t) {
      _operations.cancel('rate');
      state = FxState(
        phase: FxPhase.done,
        result: FxResult(
          from: f,
          to: t,
          amount: amount,
          converted: amount,
          rate: 1,
        ),
      );
      return;
    }
    final r = state.result;
    if (r != null && state.holdsRateFor(f, t)) {
      _operations.cancel('rate');
      state = FxState(
        phase: state.phase,
        error: state.error,
        result: FxResult(
          from: f,
          to: t,
          amount: amount,
          converted: amount * r.rate,
          rate: r.rate,
          asOf: r.asOf,
          source: r.source,
        ),
      );
    }
  }

  Future<void> convert({
    required double amount,
    required String from,
    required String to,
    bool force = false,
  }) => _activity.run(
    () => _convert(amount: amount, from: from, to: to, force: force),
  );

  Future<void> _convert({
    required double amount,
    required String from,
    required String to,
    required bool force,
  }) async {
    final f = from.trim().toUpperCase();
    final t = to.trim().toUpperCase();
    if (f.isEmpty || t.isEmpty) return;
    final ticket = _operations.begin('rate');
    if (f == t) {
      state = FxState(
        phase: FxPhase.done,
        result: FxResult(
          from: f,
          to: t,
          amount: amount,
          converted: amount,
          rate: 1,
        ),
      );
      _operations.release('rate', ticket);
      return;
    }

    // Keep the previous result visible (the card dims it) so refreshing an
    // existing pair doesn't collapse the card to its empty placeholder height.
    state = FxState(phase: FxPhase.working, result: state.result);
    final cancel = LlmCancelToken();
    _operations.attach('rate', ticket, cancel);
    Object? failure;
    try {
      await _cacheReady;
      if (!ref.mounted || ticket.isStale || cancel.isCancelled) return;
      final api = await _apiRate(
        f,
        t,
        ticket: ticket,
        cancel: cancel,
        force: force,
      );
      if (!ref.mounted || ticket.isStale || cancel.isCancelled) return;
      if (api != null) {
        state = FxState(
          phase: FxPhase.done,
          result: FxResult(
            from: f,
            to: t,
            amount: amount,
            converted: amount * api.rate,
            rate: api.rate,
            asOf: api.asOf,
            source: api.source,
          ),
        );
        return;
      }
    } catch (error) {
      if (!ref.mounted || ticket.isStale || cancel.isCancelled) return;
      failure = error;
    } finally {
      _operations.release('rate', ticket);
    }

    final l10n = ref.read(appLocalizationsProvider);
    final message = failure == null
        ? l10n.toolsConvertRateUnavailable
        : describeError(l10n, failure, context: ErrorContext.tool);
    final cached = _cache['${f}_$t'];
    if (cached != null) {
      state = FxState(
        phase: FxPhase.error,
        error: message,
        result: FxResult(
          from: f,
          to: t,
          amount: amount,
          converted: amount * cached.rate,
          rate: cached.rate,
          asOf: cached.asOf,
          source: cached.source,
        ),
      );
      return;
    }
    state = FxState(phase: FxPhase.error, error: message);
  }

  /// Persisted last-known rates, keyed "FROM_TO". Freshness expires hourly,
  /// but the rates themselves are replaced only after a successful request.
  final Map<String, _FxRate> _cache = {};
  DateTime? _cacheHour;
  final Set<String> _freshPairs = {};

  /// Fetches a live rate from free, key-less FX APIs. Returns the rate, its
  /// date and source, or null if no source has the pair. A superseded result
  /// never warms the in-memory or persisted cache.
  Future<({double rate, String? asOf, FxSource? source})?> _apiRate(
    String from,
    String to, {
    required OperationTicket ticket,
    required LlmCancelToken cancel,
    bool force = false,
  }) async {
    // Truncate "now" to the current hour; in a new hour no cached rate counts
    // as fresh any more (the rates themselves stay until newer ones arrive).
    final now = DateTime.now();
    final hour = DateTime(now.year, now.month, now.day, now.hour);
    if (_cacheHour != hour) {
      _freshPairs.clear();
      _cacheHour = hour;
    }

    final key = '${from}_$to';
    if (!force && _freshPairs.contains(key)) {
      final cached = _cache[key];
      if (cached != null) {
        return (rate: cached.rate, asOf: cached.asOf, source: cached.source);
      }
    }

    final res = await ref.read(fxClientProvider).rate(from, to, cancel: cancel);
    if (!ref.mounted || ticket.isStale || cancel.isCancelled) return null;
    if (res != null) {
      final asOf = _normalizeAsOf(res.asOf);
      _cacheRate(from, to, res.rate, asOf, res.source);
      return (rate: res.rate, asOf: asOf, source: res.source);
    }
    return null;
  }

  /// Caches a fetched rate for both directions: a `from→to` rate implies the
  /// `to→from` rate is its reciprocal (same as-of date and source), so the
  /// inverse pair never needs a separate network fetch. Skips the inverse if
  /// [rate] is 0.
  void _cacheRate(
    String from,
    String to,
    double rate,
    String? asOf,
    FxSource source,
  ) {
    _cache['${from}_$to'] = _FxRate(rate: rate, asOf: asOf, source: source);
    _freshPairs.add('${from}_$to');
    if (rate != 0) {
      _cache['${to}_$from'] = _FxRate(
        rate: 1 / rate,
        asOf: asOf,
        source: source,
      );
      _freshPairs.add('${to}_$from');
    }
    unawaited(_saveCache());
  }

  /// The current clock-hour bucket key (e.g. "2026-07-17T14").
  static String _hourKey(DateTime h) =>
      '${h.year}-${h.month.toString().padLeft(2, '0')}-'
      '${h.day.toString().padLeft(2, '0')}T${h.hour.toString().padLeft(2, '0')}';

  /// Loads even stale rates for offline use, without treating them as fresh.
  Future<void> _loadCache() async {
    try {
      final raw = await ref.read(settingsRepoProvider).getString(_cacheKey);
      if (!ref.mounted) return;
      if (raw == null || raw.isEmpty) return;
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final now = DateTime.now();
      final hour = DateTime(now.year, now.month, now.day, now.hour);
      final rates = json['rates'] as Map<String, dynamic>?;
      if (rates == null) return;
      _cache.clear();
      rates.forEach((k, v) {
        // Before the v1 spot cutover, `frankfurter` identified v2 quotes.
        final r = _FxRate.fromJson(
          v,
          legacyFrankfurterV2: json['sourceVersion'] != 2,
        );
        if (r != null) _cache[k] = r;
      });
      _cacheHour = hour;
      if (json['hour'] == _hourKey(hour)) _freshPairs.addAll(_cache.keys);
    } catch (_) {
      // Corrupt cache is non-fatal — just start empty.
    }
  }

  /// Persists the current cache tagged with its clock-hour bucket.
  Future<void> _saveCache() async {
    try {
      final json = {
        'sourceVersion': 2,
        'hour': _cacheHour == null || _freshPairs.length != _cache.length
            ? null
            : _hourKey(_cacheHour!),
        'rates': {for (final e in _cache.entries) e.key: e.value.toJson()},
      };
      await ref
          .read(settingsRepoProvider)
          .setString(_cacheKey, jsonEncode(json));
    } catch (_) {}
  }

  /// Normalizes the sources' differing timestamps to a single YYYY-MM-DD date.
  /// Frankfurter returns "2026-07-15"; er-api returns an RFC-1123 string like
  /// "Thu, 16 Jul 2026 00:02:31 +0000".
  static String? _normalizeAsOf(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final s = raw.trim();
    // Already an ISO date (Frankfurter).
    final iso = RegExp(r'^\d{4}-\d{2}-\d{2}').firstMatch(s);
    if (iso != null) return iso.group(0);
    // RFC-1123 "… 16 Jul 2026 …" → parse day/month/year.
    const months = {
      'Jan': '01',
      'Feb': '02',
      'Mar': '03',
      'Apr': '04',
      'May': '05',
      'Jun': '06',
      'Jul': '07',
      'Aug': '08',
      'Sep': '09',
      'Oct': '10',
      'Nov': '11',
      'Dec': '12',
    };
    final m = RegExp(r'(\d{1,2})\s+([A-Za-z]{3})\s+(\d{4})').firstMatch(s);
    if (m != null) {
      final d = m.group(1)!.padLeft(2, '0');
      final mo = months[m.group(2)];
      final y = m.group(3);
      if (mo != null) return '$y-$mo-$d';
    }
    return s; // fall back to whatever the source gave
  }

  void clear() {
    _operations.cancel('rate');
    state = const FxState();
  }
}

final currencyControllerProvider =
    NotifierProvider<CurrencyController, FxState>(CurrencyController.new);

/// The rate client, a provider so tests can fake the network.
final fxClientProvider = Provider<FxClient>((ref) => FxClient());

/// A cached single from→to rate, kept (and persisted) until a newer one
/// arrives; it counts as fresh only within the clock hour it was fetched in.
class _FxRate {
  _FxRate({required this.rate, required this.asOf, required this.source});
  final double rate;
  final String? asOf;
  final FxSource? source;

  Map<String, dynamic> toJson() => {
    'rate': rate,
    'asOf': asOf,
    'source': source?.name,
  };

  static _FxRate? fromJson(Object? j, {bool legacyFrankfurterV2 = false}) {
    if (j is! Map) return null;
    final rate = j['rate'];
    if (rate is! num) return null;
    return _FxRate(
      rate: rate.toDouble(),
      asOf: j['asOf'] as String?,
      source: legacyFrankfurterV2 && j['source'] == 'frankfurter'
          ? FxSource.frankfurterV2
          : FxSource.values.asNameMap()[j['source']],
    );
  }
}

/// Persisted last-used Convert selections (currency + unit pair + amounts),
/// restored across restarts.
@immutable
class ConvertPrefs {
  const ConvertPrefs({
    this.curFrom = 'USD',
    this.curTo = 'EUR',
    this.curAmount = '1',
    this.currencyPins = const [],
    this.unitCategory = 'length',
    this.unitFrom = '',
    this.unitTo = '',
    this.unitAmount = '1',
    this.loaded = false,
  });

  /// True once persisted values have been read (or confirmed absent), so a
  /// consumer knows the state is real and not the transient default.
  final bool loaded;

  final String curFrom;
  final String curTo;
  final String curAmount;

  /// Explicit, insertion-ordered pins shared by both currency selectors.
  final List<String> currencyPins;
  final String unitCategory;
  final String unitFrom; // Unit.id (empty = use category default)
  final String unitTo;
  final String unitAmount;

  ConvertPrefs copyWith({
    String? curFrom,
    String? curTo,
    String? curAmount,
    List<String>? currencyPins,
    String? unitCategory,
    String? unitFrom,
    String? unitTo,
    String? unitAmount,
    bool? loaded,
  }) => ConvertPrefs(
    curFrom: curFrom ?? this.curFrom,
    curTo: curTo ?? this.curTo,
    curAmount: curAmount ?? this.curAmount,
    currencyPins: currencyPins ?? this.currencyPins,
    unitCategory: unitCategory ?? this.unitCategory,
    unitFrom: unitFrom ?? this.unitFrom,
    unitTo: unitTo ?? this.unitTo,
    unitAmount: unitAmount ?? this.unitAmount,
    loaded: loaded ?? this.loaded,
  );

  Map<String, dynamic> toJson() => {
    'curFrom': curFrom,
    'curTo': curTo,
    'curAmount': curAmount,
    'currencyPins': currencyPins,
    'unitCategory': unitCategory,
    'unitFrom': unitFrom,
    'unitTo': unitTo,
    'unitAmount': unitAmount,
  };

  /// A saved currency Convert no longer lists ([convertListsCurrency]: one
  /// with no flag or official mark, or ZWL) is read as none: its field takes
  /// the currency a fresh install starts with, and its pin goes, so it is
  /// never converted with: for ZWL the owner's choice (2026-11-26, "ZWL
  /// saved choice" A); for the codes the owner's request of that day
  /// removed, the same, the builder's choice kept by the owner (2026-11-27,
  /// CH-31 A).
  static ConvertPrefs fromJson(Map<String, dynamic> j) => ConvertPrefs(
    curFrom: _kept(j['curFrom']) ?? 'USD',
    curTo: _kept(j['curTo']) ?? 'EUR',
    curAmount: (j['curAmount'] as String?) ?? '1',
    currencyPins: List<String>.unmodifiable(
      (j['currencyPins'] as List? ?? const [])
          .whereType<String>()
          .where(convertListsCurrency)
          .toSet(),
    ),
    unitCategory: (j['unitCategory'] as String?) ?? 'length',
    unitFrom: (j['unitFrom'] as String?) ?? '',
    unitTo: (j['unitTo'] as String?) ?? '',
    unitAmount: (j['unitAmount'] as String?) ?? '1',
    loaded: true,
  );

  static String? _kept(Object? code) {
    final saved = code as String?;
    return saved != null && convertListsCurrency(saved) ? saved : null;
  }
}

class ConvertPrefsNotifier extends Notifier<ConvertPrefs> {
  static const _key = 'convert.prefs';
  final _pinRemovals = PendingListRemovals<String>();

  @override
  ConvertPrefs build() {
    Future.microtask(() async {
      final raw = await ref.read(settingsRepoProvider).getString(_key);
      if (raw == null || raw.isEmpty) {
        state = state.copyWith(loaded: true);
        return;
      }
      try {
        state = ConvertPrefs.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      } catch (_) {
        state = state.copyWith(loaded: true);
      }
    });
    return const ConvertPrefs();
  }

  Future<void> update(ConvertPrefs Function(ConvertPrefs) f) async {
    final before = state.currencyPins;
    final next = f(state).copyWith(loaded: true);
    final removed = before
        .where((pin) => !next.currencyPins.contains(pin))
        .toList();
    final removals = [
      for (final pin in removed) _pinRemovals.detach(pin, before, (p) => p),
    ];
    for (final pin in next.currencyPins) {
      _pinRemovals.forget(pin);
    }
    state = next;
    await _persist();
    if (removals.isNotEmpty) {
      unawaited(
        offerRemovalUndo(
          ref,
          successMessage: ref
              .read(appLocalizationsProvider)
              .removalItemUnpinned,
          failureMessage: ref
              .read(appLocalizationsProvider)
              .removalCurrencyUnpinFailed,
          restore: () {
            for (final removal in removals) {
              state = state.copyWith(
                currencyPins: _pinRemovals.restore(
                  removal,
                  state.currencyPins,
                  (p) => p,
                ),
              );
            }
          },
          commit: () async {
            for (final removal in removals) {
              await _pinRemovals.commit(
                removal,
                _persist,
                isActive: () => ref.mounted,
              );
            }
          },
        ),
      );
    }
  }

  Future<void> _persist() => ref
      .read(settingsRepoProvider)
      .setString(
        _key,
        jsonEncode(
          state
              .copyWith(
                currencyPins: _pinRemovals.including(
                  state.currencyPins,
                  (p) => p,
                ),
              )
              .toJson(),
        ),
      );
}

final convertPrefsProvider =
    NotifierProvider<ConvertPrefsNotifier, ConvertPrefs>(
      ConvertPrefsNotifier.new,
    );
