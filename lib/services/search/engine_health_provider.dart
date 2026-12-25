import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/operation_owner.dart';
import '../../data/repos/repos_provider.dart';
import '../../data/repos/settings_repo.dart';
import '../../domain/search/key_health.dart';
import '../../domain/search/search.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/widgets/error_presenter.dart' show proxyFailureNotice;
import '../llm/llm_service.dart' show LlmCancelToken;
import '../notification/notification_service.dart';
import '../notification/report.dart';
import '../settings/app_localizations_provider.dart';
import 'search_backend.dart' show SearchRedirectRefused;
import 'search_config.dart';
import 'search_service.dart';
import 'search_service_provider.dart';

/// How long a rate-limit block lasts before it auto-expires and the key is
/// retried lazily (cheaper than forcing the user to probe). Auth-invalid never
/// expires — only a new key value (new fingerprint) clears it.
const _rateLimitTtl = Duration(minutes: 15);

/// Persisted-KV prefix for sticky auth-invalid marks, keyed by fingerprint.
String _authKey(String fingerprint) => 'search.keyhealth.auth.$fingerprint';
const _authKeyPrefix = 'search.keyhealth.auth.';

/// Owns per-key web-search health and implements [KeyHealthSink] for the
/// search loop. rateLimited is in-memory + TTL; authInvalid is sticky +
/// persisted (by fingerprint) so a known-bad key isn't re-probed every launch.
/// Raises an in-app notification when a key transitions into a blocked state.
class EngineHealthNotifier extends Notifier<Map<String, KeyHealth>>
    implements KeyHealthSink {
  final _probes = KeyedOperationOwner<String, LlmCancelToken>(
    cancel: (token) => token.cancel(),
  );
  bool _disposed = false;

  @override
  Map<String, KeyHealth> build() {
    // Capture the repo synchronously (reading ref inside the later microtask
    // can throw if the provider was disposed meanwhile — e.g. in short-lived
    // tests). Load persisted auth-invalid marks; in-memory rate-limits start
    // empty. Stale fingerprints are pruned lazily by the settings screen.
    final settings = ref.read(settingsRepoProvider);
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
      _probes.cancelAll();
    });
    Future.microtask(() async {
      final loaded = await _readPersistedAuth(settings);
      if (_disposed || loaded.isEmpty) return;
      state = {...state, ...loaded};
    });
    return const {};
  }

  SettingsRepo get _settings => ref.read(settingsRepoProvider);
  NotificationService get _notify =>
      ref.read(notificationServiceProvider.notifier);

  /// The active catalog, for the copy this notifier raises. The health *state*
  /// carries English reason strings for the log and for the settings screen's
  /// fallback; only the notification text a user reads is translated.
  AppLocalizations get _l10n => ref.read(appLocalizationsProvider);

  Future<Map<String, KeyHealth>> _readPersistedAuth(
    SettingsRepo settings,
  ) async {
    final entries = await settings.entriesWithPrefix(_authKeyPrefix);
    final now = DateTime.now();
    return {
      for (final e in entries.entries)
        if (!e.key
            .substring(_authKeyPrefix.length)
            .startsWith(kKeylessFingerprintPrefix))
          e.key.substring(_authKeyPrefix.length): KeyHealth(
            fingerprint: e.key.substring(_authKeyPrefix.length),
            status: KeyHealthStatus.authInvalid,
            since: now,
            message: e.value.isEmpty ? 'Invalid or expired key' : e.value,
          ),
    };
  }

  // ---- KeyHealthSink (synchronous, called from the search loop) ------------

  @override
  bool isBlocked(String fingerprint) {
    if (fingerprint.isEmpty) return false; // keyless engine
    final h = _effective(fingerprint);
    return h != null && h.isBlocked;
  }

  @override
  void report(String engineId, String fingerprint, SearchErrorKind? kind) {
    if (fingerprint.isEmpty) return; // keyless engine — nothing to track
    switch (kind) {
      case null:
        // Success clears an in-memory rate-limit (but NOT sticky auth-invalid,
        // which only a new key value fixes).
        final cur = state[fingerprint];
        if (cur != null && cur.status == KeyHealthStatus.rateLimited) {
          _set(fingerprint, null);
        }
      case SearchErrorKind.rateLimited:
        _mark(
          engineId,
          fingerprint,
          KeyHealthStatus.rateLimited,
          'Rate/usage limit reached',
        );
      case SearchErrorKind.authInvalid:
        if (fingerprint.startsWith(kKeylessFingerprintPrefix)) {
          _set(fingerprint, null);
          return;
        }
        _mark(
          engineId,
          fingerprint,
          KeyHealthStatus.authInvalid,
          'Invalid or expired key',
        );
      case SearchErrorKind.transient:
      case SearchErrorKind.other:
        break; // not the key's fault — leave state untouched
    }
  }

  // ---- transitions ---------------------------------------------------------

  void _mark(
    String engineId,
    String fingerprint,
    KeyHealthStatus status,
    String message,
  ) {
    final prev = _effective(fingerprint);
    // Only notify on a NEW block (fresh, or status change), not on repeats —
    // the notification service also dedupes by key within a window.
    final isNew = prev == null || prev.status != status;
    _set(
      fingerprint,
      KeyHealth(
        fingerprint: fingerprint,
        status: status,
        since: DateTime.now(),
        message: message,
      ),
    );
    if (status == KeyHealthStatus.authInvalid) {
      // Persist sticky auth failures (fire-and-forget; sink API is sync).
      _settings.setString(_authKey(fingerprint), message);
    }
    // A KEYLESS engine is tracked but never announced.
    //
    // The notification tells the user to refresh a key in settings, which is
    // the right advice for a key that hit its quota — and nonsense for an
    // engine that has no key: there is nothing to refresh, nothing they did,
    // and nothing to do. Its limit lifts on its own, the block expires on the
    // same timer, and the chain has already fallen through to the next engine,
    // so the search they asked for succeeded anyway.
    //
    // Tracking still matters (it stops the engine being re-probed every
    // search); only the interruption is wrong.
    if (isNew && !fingerprint.startsWith(kKeylessFingerprintPrefix)) {
      final label = SearchConfigRepo.engineLabel(engineId);
      final limited = status == KeyHealthStatus.rateLimited;
      _notify.push(
        limited
            ? _l10n.webSearchKeyLimitNotice(label)
            : _l10n.webSearchKeyInvalidNotice(label),
        summary: limited
            ? _l10n.webSearchKeyLimitNoticeShort(label)
            : _l10n.webSearchKeyInvalidNoticeShort(label),
        level: limited ? NotificationLevel.warning : NotificationLevel.error,
        dedupeKey: 'keyhealth:$fingerprint:${status.name}',
      );
    }
  }

  void _set(String fingerprint, KeyHealth? health) {
    final next = {...state};
    if (health == null) {
      next.remove(fingerprint);
    } else {
      next[fingerprint] = health;
    }
    state = next;
  }

  /// Current health for a fingerprint with rate-limit TTL applied: an expired
  /// rate-limit is treated as cleared (so the key is retried lazily).
  KeyHealth? _effective(String fingerprint) {
    final h = state[fingerprint];
    if (h == null) return null;
    if (h.status == KeyHealthStatus.rateLimited &&
        DateTime.now().difference(h.since) >= _rateLimitTtl) {
      return null; // expired → healthy again
    }
    return h;
  }

  /// Public read for the UI (TTL-applied).
  KeyHealth? healthOf(String fingerprint) =>
      fingerprint.isEmpty ? null : _effective(fingerprint);

  /// Drop any persisted/in-memory health for fingerprints not in [liveFps].
  /// Called by the settings screen after reconciling with the live key list so
  /// removed/edited keys don't leave orphan marks.
  Future<void> pruneTo(Set<String> liveFps) async {
    final next = <String, KeyHealth>{};
    for (final e in state.entries) {
      if (liveFps.contains(e.key)) next[e.key] = e.value;
    }
    if (next.length != state.length) state = next;
    // Prune persisted auth entries too.
    final persisted = await _settings.entriesWithPrefix(_authKeyPrefix);
    for (final k in persisted.keys) {
      final fp = k.substring(_authKeyPrefix.length);
      if (!liveFps.contains(fp)) await _settings.remove(k);
    }
  }

  /// Re-check a key by spending ONE minimal request. On success → clear;
  /// rateLimited/authInvalid → (re)mark; transient/other → INCONCLUSIVE, leave
  /// the prior state untouched (never flip a bad key to healthy on a fluke).
  Future<void> probeKey(
    String engineId,
    String secret, {
    LlmCancelToken? cancelToken,
  }) async {
    final fp = keyFingerprint(secret);
    final token = cancelToken ?? LlmCancelToken();
    if (token.isCancelled || _probes.handle(fp) != null) return;
    final prior = state[fp];
    final ticket = _probes.begin(fp);
    _probes.attach(fp, ticket, token);
    bool ownsProbe() => !_disposed && ticket.isCurrent;
    bool acceptsResult() => ownsProbe() && !token.isCancelled;
    unawaited(
      token.dioToken.whenCancel.then((_) {
        if (!ownsProbe()) return;
        _set(fp, prior);
        _probes.release(fp, ticket);
      }),
    );
    // Show a spinner state while checking.
    _set(
      fp,
      KeyHealth(
        fingerprint: fp,
        status: KeyHealthStatus.checking,
        since: DateTime.now(),
        message: 'Checking…',
      ),
    );

    final backend = ref.read(searchBackendsProvider)[engineId];
    if (backend == null) {
      _set(fp, prior); // restore
      _probes.release(fp, ticket);
      return;
    }
    try {
      final baseUrl = await ref
          .read(searchConfigRepoProvider)
          .baseUrlFor(engineId, withKey: secret.isNotEmpty);
      if (!acceptsResult()) return;
      await backend.search(
        const SearchQuery('ping', maxResults: 1),
        apiKey: secret,
        baseUrlOverride: baseUrl,
        cancelToken: token.dioToken,
      );
      if (!acceptsResult()) return;
      // Success: clear everything (incl. sticky auth) — the key works now.
      _set(fp, null);
      await _settings.remove(_authKey(fp));
      if (!acceptsResult()) return;
      // Recovery confirmation expires without adding a saved notification.
      Report.info(
        'search',
        _l10n.webSearchKeyRecovered(SearchConfigRepo.engineLabel(engineId)),
        ref: ref,
      );
    } on SearchException catch (e) {
      if (!acceptsResult()) return;
      switch (e.kind) {
        case SearchErrorKind.rateLimited:
          _mark(
            engineId,
            fp,
            KeyHealthStatus.rateLimited,
            'Still rate-limited',
          );
        case SearchErrorKind.authInvalid:
          _mark(
            engineId,
            fp,
            KeyHealthStatus.authInvalid,
            'Invalid or expired key',
          );
        case SearchErrorKind.transient:
        case SearchErrorKind.other:
          _set(fp, prior); // inconclusive — restore prior state
          final notice = e is SearchRedirectRefused
              ? describeSearchRefusal(
                  _l10n,
                  e.error,
                  withKey: secret.isNotEmpty,
                )
              // The user's proxy failed, not the service (owner,
              // 2026-11-27, SET-51.7 A).
              : proxyFailureNotice(_l10n, e.cause) ??
                    (message: _l10n.toolServiceUnreachable, summary: null);
          // The message and its short text name the engine, as a search's
          // warning does (LLM-35).
          final engine = SearchConfigRepo.engineLabel(engineId);
          Report.error(
            ref,
            'search',
            _l10n.searchEngineNotice(engine, notice.message),
            summary: switch (notice.summary) {
              final summary? => _l10n.searchEngineNotice(engine, summary),
              null => null,
            },
          );
      }
    } catch (_) {
      if (!acceptsResult()) return;
      _set(fp, prior); // inconclusive — restore prior state
      Report.error(
        ref,
        'search',
        _l10n.searchEngineNotice(
          SearchConfigRepo.engineLabel(engineId),
          _l10n.toolServiceUnreachable,
        ),
      );
    } finally {
      if (ownsProbe() && token.isCancelled) _set(fp, prior);
      _probes.release(fp, ticket);
    }
  }
}

final engineHealthProvider =
    NotifierProvider<EngineHealthNotifier, Map<String, KeyHealth>>(
      EngineHealthNotifier.new,
    );
