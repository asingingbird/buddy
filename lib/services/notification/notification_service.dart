import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/activity_registry.dart';
import '../../core/log.dart';
import '../../data/repos/repos_provider.dart';
import '../../data/secure/secure_key_store.dart';
import '../../data/secure/secure_key_store_provider.dart';
import '../settings/app_localizations_provider.dart';
import 'durable_removal.dart';

/// Severity of an in-app notification (drives color + icon).
enum NotificationLevel { info, warning, error }

/// A stable destination survives restoring the notification after a restart.
enum NotificationAction {
  generalSettings,
  speechModels,
  voiceSettings,

  /// Call's Options sheet on its Models tab, where its reply model is chosen
  /// (CALL-51).
  callModels,

  /// Settings → Providers & models, where a model is added: Free talk with
  /// no model at all (owner, 2026-11-25, REG-312.1 A).
  providers;

  String get location => switch (this) {
    generalSettings => '/settings/general',
    speechModels => '/settings/providers?section=speech',
    voiceSettings => '/settings/voice',
    callModels => '/call?options=models',
    providers => '/settings/providers',
  };
}

/// A transient toast's one action (Undo): a pill beside the message, or under
/// it when the message wraps. Callbacks never enter persisted notification
/// data; a saved notice's toast has none.
class ToastAction {
  const ToastAction({required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;
}

enum ToastDismissReason { dismissed, action, replaced }

/// Delivery and completion belong to the pop-up, not the saved notification.
class NotificationToast {
  NotificationToast({
    required this.notice,
    required this.saved,
    this.action,
    this.undo = false,
  });

  final AppNotification notice;
  final bool saved;
  final ToastAction? action;

  /// A removal's Undo window ([NotificationService.flashUndo]).
  final bool undo;
  final completion = Completer<ToastDismissReason>();
  Future<ToastDismissReason> get closed => completion.future;

  void complete(ToastDismissReason reason) {
    if (!completion.isCompleted) completion.complete(reason);
  }
}

/// A notice's words: the whole [message] the notification centre keeps, and
/// the toast's shorter [summary] of a message that can be long (null where it
/// is always short; [AppNotification.summary]).
typedef NoticeText = ({String message, String? summary});

/// One in-app notification. [dedupeKey] lets the sink collapse repeats (e.g. the
/// same key hitting its limit from concurrent searches) within a short window.
class AppNotification {
  AppNotification({
    required this.id,
    required this.message,
    required this.level,
    required this.at,
    this.summary,
    this.dedupeKey,
    this.action,
  });

  final int id;

  /// The full text: the notification centre shows it.
  final String message;

  /// A shorter text for the toast of a message that can be long: the toast
  /// shows it where [message] would take more than two lines there, and the
  /// centre keeps [message] whole (owner, 2026-11-13). Null where the message
  /// is always short.
  final String? summary;
  final NotificationLevel level;
  final DateTime at;

  /// Optional collapse key; repeats with the same key are suppressed briefly.
  final String? dedupeKey;
  final NotificationAction? action;

  Map<String, dynamic> toJson() => {
    'id': id,
    'm': message,
    if (summary != null) 's': summary,
    'l': level.name,
    'at': at.millisecondsSinceEpoch,
    if (dedupeKey != null) 'k': dedupeKey,
    if (action != null) 'action': action!.name,
  };

  /// Null for a row that cannot be read, so one bad entry cannot take the
  /// whole restored list down with it.
  static AppNotification? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final m = raw['m'];
    final at = raw['at'];
    if (m is! String || at is! int) return null;
    return AppNotification(
      id: raw['id'] is int ? raw['id'] as int : 0,
      message: m,
      summary: raw['s'] is String ? raw['s'] as String : null,
      level: NotificationLevel.values.firstWhere(
        (e) => e.name == raw['l'],
        orElse: () => NotificationLevel.info,
      ),
      at: DateTime.fromMillisecondsSinceEpoch(at),
      dedupeKey: raw['k'] is String ? raw['k'] as String : null,
      action: NotificationAction.values
          .where((action) => action.name == raw['action'])
          .firstOrNull,
    );
  }
}

/// Holds reviewable notifications and independently delivers one top toast.
/// Transient confirmations share delivery without accumulating in the centre.
class NotificationService extends Notifier<List<AppNotification>> {
  static const _maxHistory = 50;

  int _seq = 0;
  int _startupSeq = 0;
  bool _restoring = true;
  bool _acknowledgingHardware = false;
  Future<void> _writes = Future.value();
  final Map<String, DateTime> _lastByKey = {};

  /// The dedupe keys of notices raised once per run ([push]'s `oncePerRun`)
  /// that have been raised. Held here, where the app's provider scope keeps
  /// it, so closing and reopening the tool that raises one never resets it;
  /// only a restart does (a fresh scope, as after Delete all data, is one).
  final Set<String> _raisedThisRun = {};
  final _removals = PendingListRemovals<AppNotification>(newestFirst: true);

  /// The latest notification that still needs to be shown as a toast, or null
  /// once drained. Kept separate from the list so unrelated rebuilds don't
  /// re-trigger old toasts.
  NotificationToast? _pendingToast;
  NotificationToast? get pendingToast => _pendingToast;
  bool _hideRequested = false;
  bool get hideRequested => _hideRequested;

  /// Undo windows still open: shown, or waiting to be.
  final _undoWindows = <NotificationToast>{};

  static const _storeKey = 'notifications.unread';

  @override
  List<AppNotification> build() {
    ref.onDispose(() => _pendingToast?.complete(ToastDismissReason.replaced));
    // Restored, because a notification the user has not dismissed is one they
    // have not dealt with — a rate-limited key or a failed download is still
    // true after a restart, and dropping it on exit meant the only record of
    // it vanished while the problem remained.
    //
    // Async, like the other persisted settings: the center opens empty for a
    // frame and fills in. Nothing depends on it being there synchronously.
    final repo = ref.read(settingsRepoProvider);
    _writes = Future.microtask(() async {
      try {
        final raw = await repo.getString(_storeKey);
        if (!ref.mounted || raw == null || raw.isEmpty) return;
        final decoded = jsonDecode(raw);
        if (decoded is! List) return;
        final restored = decoded
            .map(AppNotification.fromJson)
            .whereType<AppNotification>()
            .toList();
        final used = state.map((n) => n.id).toSet();
        var hasSpeechNotice = state.any(
          (notice) => notice.action == NotificationAction.speechModels,
        );
        _seq = [
          ...state,
          ...restored,
        ].fold<int>(0, (next, n) => n.id >= next ? n.id + 1 : next);
        final merged = [...state];
        for (final n in restored) {
          if (n.action == NotificationAction.speechModels) {
            if (hasSpeechNotice) continue;
            hasSpeechNotice = true;
          }
          // A notice raised once a run, already raised in this one before
          // the list came back: its new copy replaces the saved one, as
          // [push] does once the list is here (SET-47 line 3).
          if (_raisedThisRun.contains(n.dedupeKey) &&
              state.any((now) => now.dedupeKey == n.dedupeKey)) {
            continue;
          }
          merged.add(
            AppNotification(
              id: used.add(n.id) ? n.id : _seq++,
              message: n.message,
              summary: n.summary,
              level: n.level,
              at: n.at,
              dedupeKey: n.dedupeKey,
              action: n.action,
            ),
          );
        }
        state = merged.take(_maxHistory).toList();
        // The merged, bounded list replaces the stored one (ids renumbered
        // past startup pushes, oldest beyond the cap dropped).
        _persist();
      } on Object {
        // Unreadable store (bad JSON or a malformed entry) — start clean
        // rather than fail the app.
      }
    }).whenComplete(() => _restoring = false);
    return const [];
  }

  /// Writes the current list. Fire-and-forget: the notifier API is sync, and a
  /// failed write costs a notification, not correctness. During a backup or
  /// restore the write waits for it to end, then saves the list as it is then.
  void _persist() {
    // Read now, not when the queued write runs: by then the provider may be
    // disposed (a test container, an invalidation), and reading its ref or
    // state then throws.
    final repo = ref.read(settingsRepoProvider);
    _writes = _writes.then(
      (_) => ActivityRegistry.instance.run(Activity.notifications, () async {
        if (!ref.mounted) return;
        try {
          await repo.setString(
            _storeKey,
            jsonEncode([
              for (final n in _removals.including(state, (n) => n.id))
                n.toJson(),
            ]),
          );
        } on Object catch (error, stackTrace) {
          AppLog.error('notifications', 'persist failed', error, stackTrace);
        }
      }, automatic: true),
    );
    unawaited(_writes);
  }

  /// A rejected dictation tap stays reviewable without accumulating duplicates.
  /// Only a stable destination is saved; navigation never starts a transfer.
  /// The saved copy keeps the words it was raised in, as every saved notice
  /// does; the pop-up of a repeat tap is raised now, so it says [message] in
  /// the language of now. With [onceKey], it is raised only the first time
  /// in an app run under that key, as [push]'s `oncePerRun` (owner,
  /// 2026-11-24, CALL-52 line 2: Call's start, which says it on its screen).
  void missingSpeechInput(String message, {String? onceKey}) {
    if (!ref.mounted) return;
    if (onceKey != null && !_raisedThisRun.add(onceKey)) return;
    AppLog.warn('voice', message);
    final existing = state
        .where((notice) => notice.action == NotificationAction.speechModels)
        .firstOrNull;
    if (existing != null) {
      _replacePending(
        NotificationToast(
          notice: AppNotification(
            id: existing.id,
            message: message,
            level: existing.level,
            at: existing.at,
            dedupeKey: existing.dedupeKey,
            action: existing.action,
          ),
          saved: true,
        ),
      );
      return;
    }
    push(
      message,
      level: NotificationLevel.warning,
      action: NotificationAction.speechModels,
    );
  }

  /// Read-aloud met text the on-device voice can't read. Every tap shows the
  /// warning again (a deduped push would stay silent), but the centre keeps one
  /// copy per message, whose underlined “Settings → Voice & speech” opens the
  /// page where a cloud model is chosen. With [onceKey], it is raised only
  /// the first time in an app run under that key, as [missingSpeechInput].
  void readAloudNeedsCloudVoice(
    String message, {
    String? summary,
    String? onceKey,
  }) {
    if (!ref.mounted) return;
    if (onceKey != null && !_raisedThisRun.add(onceKey)) return;
    AppLog.warn('voice', message);
    final existing = state
        .where(
          (notice) =>
              notice.action == NotificationAction.voiceSettings &&
              notice.message == message,
        )
        .firstOrNull;
    if (existing != null) {
      _replacePending(NotificationToast(notice: existing, saved: true));
      return;
    }
    push(
      message,
      summary: summary,
      level: NotificationLevel.warning,
      action: NotificationAction.voiceSettings,
    );
  }

  /// A read-aloud that left out sentences ([TtsCompleted.skipped]): one
  /// warning after the read, kept in the centre, in Chat, Translate and Call
  /// alike (owner, 2026-11-30, SPEECH-56 A). The text is still on screen;
  /// this says to look at it.
  void readAloudSkipped(String message) {
    AppLog.warn('tts', message);
    push(
      message,
      level: NotificationLevel.warning,
      dedupeKey: 'voice.tts.skipped',
    );
  }

  /// Push a notification. Returns false if it was deduped (suppressed). The
  /// centre keeps [message]; the toast says [summary] where there is one. A
  /// saved notice's toast has no action: tapping it opens the centre.
  ///
  /// With [oncePerRun], a notice with [dedupeKey] is raised only the first
  /// time in an app run: one whose problem the tool raising it also shows on
  /// its own screen, every time it is opened, needs saying once (owner,
  /// 2026-11-24: Call's "No model is set to reply"). Raised again after a
  /// restart, it pops up again but replaces the copy saved in the last run,
  /// so the centre keeps one (SET-47 line 3).
  bool push(
    String message, {
    String? summary,
    NotificationLevel level = NotificationLevel.info,
    String? dedupeKey,
    NotificationAction? action,
    bool oncePerRun = false,
  }) =>
      raise(
        message,
        summary: summary,
        level: level,
        dedupeKey: dedupeKey,
        action: action,
        oncePerRun: oncePerRun,
      ) !=
      null;

  /// [push], giving the pop-up it raised, or null when it was suppressed:
  /// what [closeToast] takes down early.
  NotificationToast? raise(
    String message, {
    String? summary,
    NotificationLevel level = NotificationLevel.info,
    String? dedupeKey,
    NotificationAction? action,
    bool oncePerRun = false,
  }) {
    // An async operation can retain the sink while its provider scope restarts.
    if (!ref.mounted) return null;
    if (_acknowledgingHardware && dedupeKey == 'secure.hardware.changed') {
      return null;
    }
    assert(!oncePerRun || dedupeKey != null, 'oncePerRun needs a dedupeKey');
    if (oncePerRun && dedupeKey != null && !_raisedThisRun.add(dedupeKey)) {
      return null;
    }
    final now = DateTime.now();
    if (dedupeKey != null) {
      final last = _lastByKey[dedupeKey];
      if (last != null &&
          now.difference(last) < ref.read(notificationDedupeWindowProvider)) {
        return null; // recent duplicate → suppress
      }
      _lastByKey[dedupeKey] = now;
    }
    final n = AppNotification(
      id: _restoring ? --_startupSeq : _seq++,
      message: message,
      summary: summary,
      level: level,
      at: now,
      dedupeKey: dedupeKey,
      action: action,
    );
    final toast = NotificationToast(notice: n, saved: true);
    _replacePending(toast);
    final next = [
      n,
      for (final saved in state)
        if (!oncePerRun || saved.dedupeKey != dedupeKey) saved,
    ];
    state = next.length > _maxHistory ? next.sublist(0, _maxHistory) : next;
    _persist();
    return toast;
  }

  /// Sends feedback without writing it to the notification centre or storage.
  /// Its pop-up has only ✕: a button goes only on a removal's Undo pop-up,
  /// [flashUndo] (owner, 2026-11-13; 2026-11-29, XC723-320 C).
  NotificationToast flash(
    String message, {
    NotificationLevel level = NotificationLevel.info,
  }) => _flash(
    NotificationToast(notice: _transient(message, level), saved: false),
  );

  /// A removal's Undo pop-up. Its [NotificationToast.closed] completes when
  /// the window closes: after its eight seconds whether or not Buddy is
  /// visible, at once when a newer pop-up replaces it, and at
  /// [closeUndoWindows] (owner, 2026-11-08, REG-213).
  NotificationToast flashUndo(String message, {required VoidCallback onUndo}) {
    if (!ref.mounted) return flash(message);
    final toast = _flash(
      NotificationToast(
        notice: _transient(message, NotificationLevel.info),
        saved: false,
        action: ToastAction(
          label: ref.read(appLocalizationsProvider).actionUndo,
          onPressed: onUndo,
        ),
        undo: true,
      ),
    );
    _undoWindows.add(toast);
    unawaited(toast.closed.whenComplete(() => _undoWindows.remove(toast)));
    return toast;
  }

  /// Closes every open Undo window now, as if its eight seconds had passed,
  /// so its removal goes ahead: a phone sending Buddy to the background and
  /// quitting on a computer leave none waiting (owner, 2026-11-08, REG-213).
  /// A window on screen leaves it at once; one not shown yet never shows.
  void closeUndoWindows() {
    if (_pendingToast?.undo ?? false) _pendingToast = null;
    for (final toast in [..._undoWindows]) {
      toast.complete(ToastDismissReason.dismissed);
    }
  }

  /// Closes one Undo window now, as [closeUndoWindows] closes them all.
  void closeUndoWindow(NotificationToast toast) => closeToast(toast);

  /// Takes [toast] down now: off the screen at once while it is the pop-up
  /// shown, never shown while it waits. A pop-up raised since stays, and a
  /// saved notice stays in the centre.
  void closeToast(NotificationToast toast) {
    if (identical(_pendingToast, toast)) _pendingToast = null;
    toast.complete(ToastDismissReason.dismissed);
  }

  static AppNotification _transient(String message, NotificationLevel level) =>
      AppNotification(
        id: 0,
        message: message,
        level: level,
        at: DateTime.now(),
      );

  NotificationToast _flash(NotificationToast toast) {
    if (!ref.mounted) {
      toast.complete(ToastDismissReason.replaced);
      return toast;
    }
    _replacePending(toast);
    return toast;
  }

  void _replacePending(NotificationToast toast) {
    _pendingToast?.complete(ToastDismissReason.replaced);
    _pendingToast = toast;
    _hideRequested = false;
    ref.read(notificationToastSignalProvider.notifier).wake();
  }

  void hideToast() {
    _pendingToast?.complete(ToastDismissReason.dismissed);
    _pendingToast = null;
    _hideRequested = true;
    ref.read(notificationToastSignalProvider.notifier).wake();
  }

  void clearHideRequest() => _hideRequested = false;

  /// Called by the global listener after it has shown [pendingToast].
  void clearPendingToast() => _pendingToast = null;

  /// Removes a single notification from the center by id.
  Future<void> _persistRemoval() async {
    final repo = ref.read(settingsRepoProvider);
    final json = jsonEncode([
      for (final n in _removals.including(state, (n) => n.id)) n.toJson(),
    ]);
    final write = _writes.then(
      (_) => ActivityRegistry.instance.run(
        Activity.notifications,
        () => repo.setString(_storeKey, json),
        automatic: true,
      ),
    );
    _writes = write.then((_) {}, onError: (Object _) {});
    await write;
  }

  void dismiss(int id) {
    final notice = state.where((n) => n.id == id).firstOrNull;
    if (notice == null || _removals.contains(id)) return;
    final removal = _removals.detach(id, state, (n) => n.id);
    state = state.where((n) => n.id != id).toList();
    unawaited(
      ref
          .read(durableRemovalServiceProvider)
          .offer(
            removal: removal,
            // The notification list is in no backup.
            backedUp: false,
            successMessage: ref
                .read(appLocalizationsProvider)
                .removalNotificationsCleared(1),
            failureMessage: ref
                .read(appLocalizationsProvider)
                .removalNotificationFailed,
            restore: () {
              if (ref.mounted) {
                state = _removals.restore(removal, state, (n) => n.id);
              }
            },
            commit: () async {
              if (!ref.mounted) return;
              await _removals.commit(removal, () async {
                await _persistRemoval();
                if (ref.mounted) _acknowledgeDismissed([notice]);
              }, isActive: () => ref.mounted);
            },
          ),
    );
  }

  /// Clears the notification center.
  void clearAll() {
    if (_restoring) {
      unawaited(
        _writes.then((_) {
          if (ref.mounted) clearAll();
        }),
      );
      return;
    }
    final removed = [...state];
    if (removed.isEmpty) return;
    final removals = [
      for (final n in removed) _removals.detach(n.id, state, (n) => n.id),
    ];
    state = const [];
    unawaited(
      ref
          .read(durableRemovalServiceProvider)
          .offer(
            // The notification list is in no backup.
            backedUp: false,
            successMessage: ref
                .read(appLocalizationsProvider)
                .removalNotificationsCleared(removed.length),
            failureMessage: ref
                .read(appLocalizationsProvider)
                .removalNotificationsFailed,
            restore: () {
              if (!ref.mounted) return;
              for (final removal in removals) {
                state = _removals.restore(removal, state, (n) => n.id);
              }
            },
            commit: () async {
              if (!ref.mounted) return;
              for (final removal in removals) {
                await _removals.commit(
                  removal,
                  _persistRemoval,
                  isActive: () => ref.mounted,
                );
              }
              if (ref.mounted) _acknowledgeDismissed(removed);
            },
          ),
    );
  }

  void _acknowledgeDismissed(Iterable<AppNotification> notices) {
    final notice = notices
        .where((notice) => notice.dedupeKey == 'secure.hardware.changed')
        .firstOrNull;
    if (notice == null || _acknowledgingHardware) return;
    final store = ref.read(secureKeyStoreProvider);
    if (store is! HardwareChangeAwareKeyStore) return;
    _acknowledgingHardware = true;
    unawaited(() async {
      try {
        await store.acknowledgeHardwareChange();
      } on Object catch (error, stack) {
        AppLog.error(
          'secure',
          'fingerprint acknowledgement failed',
          error,
          stack,
        );
        if (ref.mounted) {
          state = [
            notice,
            ...state.where((entry) => entry.dedupeKey != notice.dedupeKey),
          ];
          _persist();
        }
      } finally {
        _acknowledgingHardware = false;
      }
    }());
  }
}

final notificationServiceProvider =
    NotifierProvider<NotificationService, List<AppNotification>>(
      NotificationService.new,
    );

/// How long a repeat of a notice with the same dedupe key stays suppressed;
/// tests override it.
final notificationDedupeWindowProvider = Provider<Duration>(
  (ref) => const Duration(seconds: 5),
);

/// Delivery attaches without opening the database until a message is raised.
class NotificationToastSignal extends Notifier<int> {
  @override
  int build() => 0;

  void wake() => state++;
}

final notificationToastSignalProvider =
    NotifierProvider<NotificationToastSignal, int>(NotificationToastSignal.new);
