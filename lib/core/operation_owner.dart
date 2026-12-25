/// Ownership of a feature's one in-flight operation, so a superseded operation
/// cannot write into the state that replaced it.
///
/// WHY THIS EXISTS: five controllers had grown the same three-part bookkeeping
/// by hand — a monotonic `int` epoch, a cancel handle, and a `if (epoch !=
/// _epoch) return;` after every await. Written out each time, it is easy to get
/// subtly wrong in ways nothing catches: bumping the counter without cancelling
/// (the old request keeps burning tokens), cancelling without bumping (its
/// error handler still writes), or reading the field instead of the captured
/// local (the guard becomes `x != x` and always passes).
///
/// This is deliberately NOT a task scheduler, a queue, or a retry policy. It
/// owns exactly one question — "is this operation still the current one?" — and
/// answers it the same way the hand-written code did, so adopting it is a
/// mechanical substitution rather than a behaviour change.
///
/// HOW IT IS USED:
/// ```dart
/// final _ops = OperationOwner<LlmCancelToken>(cancel: (t) => t.cancel());
///
/// Future<void> run() async {
///   final op = _ops.begin();           // claims ownership, supersedes older
///   final token = LlmCancelToken();
///   _ops.attach(op, token);            // so stop()/dispose() can reach it
///   try {
///     await for (final e in service.stream(cancel: token)) {
///       if (op.isStale) continue;      // a newer operation owns the state now
///       …
///     }
///   } finally {
///     _ops.release(op);                // only clears if still the owner
///   }
/// }
///
/// void newSession() => _ops.supersede();  // cancel + invalidate in one step
/// void stop() => _ops.cancelActive();
/// ```
///
/// The cancel HANDLE is generic and cancelled through a callback, so this file
/// stays in `core/` with no dependency on whatever a feature happens to cancel
/// with (`LlmCancelToken`, a `StreamSubscription`, a timer).
library;

/// The right to write state for one operation.
///
/// Capture it in a local BEFORE the first await and ask [isStale] after each
/// one. Holding a ticket rather than re-reading a counter is what makes the
/// guard impossible to write as a tautology.
class OperationTicket {
  const OperationTicket(this.epoch, this._currentEpoch);

  /// This operation's epoch — the value [OperationOwner.epoch] had when it
  /// began.
  final int epoch;

  final int Function() _currentEpoch;

  /// True while no later operation has begun.
  bool get isCurrent => _currentEpoch() == epoch;

  /// True once a later operation has begun — this one's results must be
  /// discarded.
  bool get isStale => !isCurrent;
}

/// The per-feature owner. One instance per lifecycle a controller manages
/// (Chat has one for the session's turn; a controller with two independent
/// operations should hold two).
class OperationOwner<H extends Object> {
  OperationOwner({required void Function(H handle) cancel})
    : _cancelHandle = cancel;

  /// How to cancel a handle. Injected so `core/` needs no knowledge of the
  /// transport (see the class doc).
  final void Function(H handle) _cancelHandle;

  int _epoch = 0;
  H? _handle;

  /// The current epoch. Compare through an [OperationTicket] instead of reading
  /// this directly — that is the mistake this type exists to prevent.
  int get epoch => _epoch;

  /// The cancel handle of the operation in flight, or null when idle.
  ///
  /// Exposed so a controller can pass it straight to a service call
  /// (`service.chat(req, cancel: owner.handle)`).
  H? get handle => _handle;

  /// Whether an operation currently holds a cancel handle.
  bool get isActive => _handle != null;

  /// Claims ownership for a new operation, invalidating every earlier ticket.
  ///
  /// Does NOT cancel the previous operation's handle: some call sites want a
  /// new operation to supersede an old one silently (the old stream is already
  /// finished), and the ones that must stop it call [supersede] instead. Making
  /// that an explicit choice is the point — the hand-written versions differed
  /// on it and it was impossible to see which meant to.
  OperationTicket begin() {
    _epoch++;
    return OperationTicket(_epoch, () => _epoch);
  }

  /// Cancels whatever is in flight and then claims ownership. The combination
  /// every "start over" path (new session, open a different session) wants.
  OperationTicket supersede() {
    cancelActive();
    return begin();
  }

  /// Records the handle that can cancel [ticket]'s operation.
  ///
  /// A no-op when [ticket] is already stale — and it CAN be, because a handle is
  /// usually created after the first await. Attaching one anyway would let a
  /// superseded operation's token be cancelled by the next `stop()`, leaving
  /// the operation the user is actually watching without a cancel path.
  void attach(OperationTicket ticket, H handle) {
    if (ticket.isStale) return;
    _handle = handle;
  }

  /// Cancels the in-flight operation, if any, and clears the handle.
  ///
  /// Does not bump the epoch: a user-initiated stop leaves the operation as the
  /// current one so its own `finally` can finish tidying up (that is how a
  /// cancelled generation still marks itself "interrupted").
  void cancelActive() {
    final handle = _handle;
    if (handle == null) return;
    _handle = null;
    _cancelHandle(handle);
  }

  /// Clears the handle when [ticket] still owns it. Call from a `finally`.
  ///
  /// Scoped to the ticket so a slow, superseded operation finishing later
  /// cannot clear the handle of the one that replaced it — which would silently
  /// disarm `stop()`.
  void release(OperationTicket ticket) {
    if (ticket.isStale) return;
    _handle = null;
  }
}

/// One screen's owner when its existing UX permits independent concurrent work
/// (for example translation entries or a Call's reply and learning aids).
///
/// Starting the same key cancels its predecessor; different keys remain live.
/// [cancel] and teardown invalidate tickets as well as cancelling transport.
/// [cancelActive] preserves ownership for successful billed Draw images and
/// their persistence; that caller discards late errors/progress using its token.
class KeyedOperationOwner<K extends Object, H extends Object> {
  KeyedOperationOwner({required void Function(H handle) cancel})
    : _cancelHandle = cancel;

  final void Function(H handle) _cancelHandle;
  final _owners = <K, OperationOwner<H>>{};

  bool get isActive => _owners.isNotEmpty;
  Iterable<K> get keys => _owners.keys;

  OperationTicket begin(K key) => _owners
      .putIfAbsent(key, () => OperationOwner<H>(cancel: _cancelHandle))
      .supersede();

  H? handle(K key) => _owners[key]?.handle;

  void attach(K key, OperationTicket ticket, H handle) {
    if (ticket.isStale) {
      _cancelHandle(handle);
      return;
    }
    _owners[key]?.attach(ticket, handle);
  }

  void release(K key, OperationTicket ticket) {
    if (ticket.isStale) return;
    final owner = _owners.remove(key);
    owner?.release(ticket);
    owner?.begin();
  }

  void cancel(K key) => _owners.remove(key)?.supersede();

  /// Stops transport while retaining the right to accept a billed success.
  /// As with [OperationOwner.cancelActive], the caller must distinguish allowed
  /// successes from cancelled events and release its ticket after cleanup.
  void cancelActive(K key) => _owners[key]?.cancelActive();

  void cancelAll() {
    final owners = _owners.values.toList(growable: false);
    _owners.clear();
    for (final owner in owners) {
      owner.supersede();
    }
  }
}
