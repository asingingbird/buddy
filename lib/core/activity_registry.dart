/// One place that knows which work that saves something is running, so Back
/// up and Restore start only when nothing else can write behind them, and
/// quitting asks first.
///
/// WHY THIS EXISTS: a backup reads every table and file while it runs. A reply
/// still streaming, a word lookup, an Undo window whose deletion commits
/// mid-read or a settings write in flight changes the data under the reader,
/// and whatever it writes afterwards is missing from the backup the user
/// trusts. A restore racing them is worse. So every activity that saves
/// something registers here while it runs, and Back up and Restore hold the
/// one exclusive token while they run. Only work that writes data a backup
/// carries holds them back ([Activity.backedUp]; owner, 2026-11-08,
/// DATA-42.4): a model download's files and download rows are not backed up,
/// so it still makes quitting ask but leaves Back up available. Speech downloads
/// also register their model, On-device provider and Local tag at the start;
/// these rows are backed up, and disk reconciliation re-adds ready model rows.
/// Work that
/// starts by itself (a chat title, a startup sweep, a background
/// settings or notification write) waits until that token is released, then
/// runs: deferred, never dropped.
///
/// HOW IT IS USED:
/// ```dart
/// // A controller's work, released in `finally` even when it throws.
/// await ActivityRegistry.instance.run(Activity.dictionary, () => lookUp(w));
///
/// // Work nobody asked for right now waits for a running backup first.
/// await ActivityRegistry.instance.run(Activity.cleanup, sweep, automatic: true);
///
/// // Back up: false (and nothing starts) while backed-up work is registered.
/// final started = await ActivityRegistry.instance.runExclusive(
///   Activity.backup,
///   writeBackup,
/// );
/// ```
/// A controller that can be disposed mid-work runs it through an
/// [ActivityOwner], whose `releaseAll` on disposal releases what its work
/// never got to release, so a future that never completes cannot keep Back up
/// unavailable after its owner is gone.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'log.dart';

/// Work that saves something, as the backup hub and the quit question name it
/// while it runs.
enum Activity {
  chat,
  draw,
  call,
  workshop,
  scribe,
  translate,

  /// The OCR tool reading a picture: its card is saved to the history
  /// (owner, 2026-11-24, DOC-X03 A).
  ocr,
  dictionary,
  weather,
  currency,
  modelDownload,
  undo,
  settings,
  notifications,
  cleanup,
  erase,
  backup,
  restore;

  /// Back up and Restore exclude each other and every other activity.
  bool get exclusive => this == backup || this == restore;

  /// Whether this kind of work writes data a backup carries, so Back up and
  /// Restore wait for it (owner, 2026-11-08, DATA-42.4). Downloads are an
  /// exception: their files and download rows are not backed up, but speech
  /// downloads register backed-up model/provider/tag rows at the start; disk
  /// reconciliation re-adds ready model rows. Other excluded work is a currency
  /// rate or history load (caches) and a notification write (the
  /// notification list). A registration whose work
  /// differs from its kind's says so itself: a settings write of a key no
  /// backup carries, the dictionary-cache prune, the Undo window of a model
  /// package or a notification.
  bool get backedUp => switch (this) {
    modelDownload || currency || notifications => false,
    _ => true,
  };
}

/// One registration; [release] is idempotent, so `finally` and an owner's
/// disposal may both call it.
final class ActivityToken {
  ActivityToken._(this._registry, this.activity, this.backedUp, [this._flush]);

  final ActivityRegistry _registry;
  final Activity activity;

  /// Whether this work writes data a backup carries; see [Activity.backedUp].
  final bool backedUp;

  /// Writes the save a debounce holds back, when this registration is one
  /// (see [ActivityRegistry.begin]).
  final Future<void> Function()? _flush;
  bool _released = false;

  bool get released => _released;

  void release() {
    if (_released) return;
    _released = true;
    _registry._release(this);
  }
}

/// The app's registry. Process-wide like the quit guard: a data wipe and a
/// restore replace the provider scope while their own registration lives on.
final class ActivityRegistry extends ChangeNotifier {
  ActivityRegistry();

  static final instance = ActivityRegistry();

  static final _ownerKey = Object();

  final _tokens = <ActivityToken>[];
  ActivityToken? _exclusive;

  /// What is registered now, each kind once, in [Activity] order: what the
  /// quit question names. A save a debounce holds back isn't named: quitting
  /// writes it first ([flushPending]).
  List<Activity> get running =>
      _kinds(_tokens.where((token) => token._flush == null));

  /// What holds Back up and Restore now: registered work that writes data a
  /// backup carries, each kind once, in [Activity] order. The busy line names
  /// these.
  List<Activity> get blockingBackup =>
      _kinds(_tokens.where((token) => token.backedUp));

  static List<Activity> _kinds(Iterable<ActivityToken> tokens) {
    final kinds = {for (final token in tokens) token.activity};
    return [
      for (final kind in Activity.values)
        if (kinds.contains(kind)) kind,
    ];
  }

  bool get idle => _tokens.isEmpty;

  /// The Back up or Restore that holds the exclusive token, if one does.
  Activity? get exclusive => _exclusive?.activity;

  /// Automatic work waits while another zone's backup or restore runs; the
  /// backup's own writes (its receipt, a restore's settings) never do.
  bool get _blocksAutomatic {
    final exclusive = _exclusive;
    return exclusive != null && !identical(Zone.current[_ownerKey], exclusive);
  }

  /// Registers [activity] until the token is released. [backedUp] overrides
  /// the kind's [Activity.backedUp] for work its kind doesn't describe.
  /// [flush] makes it a save a debounce holds back (Scribe's typing): it holds
  /// Back up and Restore as any work does, but quitting writes it rather
  /// than asking about it (REG-303 line 24).
  ActivityToken begin(
    Activity activity, {
    bool? backedUp,
    Future<void> Function()? flush,
  }) {
    assert(!activity.exclusive, 'Back up and Restore use beginExclusive');
    final token = ActivityToken._(
      this,
      activity,
      backedUp ?? activity.backedUp,
      flush,
    );
    _tokens.add(token);
    notifyListeners();
    return token;
  }

  /// Like [begin], but first waits while a backup or restore runs.
  Future<ActivityToken> beginAutomatic(
    Activity activity, {
    bool? backedUp,
  }) async {
    while (_blocksAutomatic) {
      await _changed();
    }
    // Checked and registered in one synchronous step: nothing can take the
    // exclusive token in between.
    return begin(activity, backedUp: backedUp);
  }

  /// The exclusive token for Back up or Restore, or null while work that
  /// writes backed-up data is registered (which includes another backup or
  /// restore).
  ActivityToken? beginExclusive(Activity activity) {
    assert(activity.exclusive, 'only Back up and Restore are exclusive');
    if (_tokens.any((token) => token.backedUp)) return null;
    final token = ActivityToken._(this, activity, true);
    _tokens.add(token);
    _exclusive = token;
    notifyListeners();
    return token;
  }

  /// Runs [work] registered as [activity]; [automatic] work first waits while
  /// a backup or restore runs. Unblocked, [work] starts synchronously, so
  /// writes keep the order they were issued in. [backedUp] is as in [begin].
  Future<T> run<T>(
    Activity activity,
    Future<T> Function() work, {
    bool automatic = false,
    bool? backedUp,
  }) {
    if (automatic && _blocksAutomatic) {
      return beginAutomatic(
        activity,
        backedUp: backedUp,
      ).then((token) => _runHeld(token, work));
    }
    return _runHeld(begin(activity, backedUp: backedUp), work);
  }

  static Future<T> _runHeld<T>(
    ActivityToken token,
    Future<T> Function() work,
  ) async {
    try {
      return await work();
    } finally {
      token.release();
    }
  }

  /// Runs [work] holding the exclusive token for [activity]. Returns false,
  /// without running it, while work that writes backed-up data is registered.
  Future<bool> runExclusive(
    Activity activity,
    Future<void> Function() work,
  ) async {
    final token = beginExclusive(activity);
    if (token == null) return false;
    try {
      await runZoned(work, zoneValues: {_ownerKey: token});
    } finally {
      token.release();
    }
    return true;
  }

  /// Whether a save a debounce holds back is registered.
  bool get pendingSaves => _tokens.any((token) => token._flush != null);

  /// Writes the saves debounces hold back, for a quit that goes ahead. A
  /// write that fails or hangs holds the quit no longer than [limit].
  Future<void> flushPending({
    Duration limit = const Duration(seconds: 2),
  }) async {
    final flushes = [for (final token in _tokens) ?token._flush];
    if (flushes.isEmpty) return;
    try {
      await Future.wait([for (final flush in flushes) flush()]).timeout(limit);
    } catch (error) {
      AppLog.warn('activity', 'save before quitting failed: $error');
    }
  }

  /// Completes once none of [activities] is registered.
  Future<void> untilNone(Set<Activity> activities) async {
    while (_tokens.any((token) => activities.contains(token.activity))) {
      await _changed();
    }
  }

  void _release(ActivityToken token) {
    if (!_tokens.remove(token)) return;
    if (identical(_exclusive, token)) _exclusive = null;
    notifyListeners();
  }

  Future<void> _changed() {
    final changed = Completer<void>();
    void listener() {
      removeListener(listener);
      changed.complete();
    }

    addListener(listener);
    return changed.future;
  }

  /// Drops every registration, for tests that end with work still running.
  @visibleForTesting
  void reset() {
    _tokens.clear();
    _exclusive = null;
    notifyListeners();
  }
}

/// A controller's or screen's registrations for one [activity], so its
/// disposal ([releaseAll]) releases whatever its work never got to release.
final class ActivityOwner {
  ActivityOwner(this.activity, {ActivityRegistry? registry})
    : _registry = registry ?? ActivityRegistry.instance;

  final Activity activity;
  final ActivityRegistry _registry;
  final _tokens = <ActivityToken>{};
  ActivityToken? _tracked;

  /// Runs [work] registered; [automatic] work first waits while a backup or
  /// restore runs. Unblocked, [work] starts synchronously.
  Future<T> run<T>(Future<T> Function() work, {bool automatic = false}) {
    if (automatic && _registry._blocksAutomatic) {
      return _registry
          .beginAutomatic(activity)
          .then((token) => _runHeld(token, work));
    }
    return _runHeld(_registry.begin(activity), work);
  }

  Future<T> _runHeld<T>(ActivityToken token, Future<T> Function() work) async {
    _tokens.add(token);
    try {
      return await work();
    } finally {
      _tokens.remove(token);
      token.release();
    }
  }

  /// Keeps one registration while [busy], for state a controller already
  /// tracks (a call in progress). [flush] makes it a save a debounce holds
  /// back ([ActivityRegistry.begin]).
  void track(bool busy, {Future<void> Function()? flush}) {
    if (!busy) {
      _tracked?.release();
      _tracked = null;
    } else {
      _tracked ??= _registry.begin(activity, flush: flush);
    }
  }

  /// For the owner's disposal. Work still running afterwards is no longer
  /// registered; work started afterwards registers as usual.
  void releaseAll() {
    track(false);
    final tokens = [..._tokens];
    _tokens.clear();
    for (final token in tokens) {
      token.release();
    }
  }
}
