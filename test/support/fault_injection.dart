/// Deterministic fault injection for LIFECYCLE tests: making a slow operation
/// finish at an exact chosen moment, so "the stale one is ignored" can be
/// asserted rather than hoped for.
///
/// WHY THIS EXISTS: a stale-completion bug only appears when an old operation
/// finishes AFTER a newer one started. Reproducing that with real timing means
/// `Future.delayed` races and a test that passes on a fast machine and fails on
/// a loaded CI box — so those tests do not get written, and the guard rots. The
/// helpers here remove the timing entirely: the test decides when each step
/// completes, so the interleaving is exact and identical every run.
///
/// NOTHING HERE KNOWS ABOUT ANY FEATURE. They are plumbing over `Completer` and
/// `StreamController`, usable to pin a lifecycle in any controller.
library;

import 'dart:async';

/// A future the TEST completes, plus a signal for "the code under test is now
/// waiting on me".
///
/// The two halves are what make an interleaving expressible. [pending] resolves
/// once the code being tested has actually reached the await — so a test can
/// safely act (open another session, start another turn) knowing the first
/// operation is parked, rather than guessing with a `pump`.
///
/// ```dart
/// final gate = Gate<int>();
/// final running = controller.load(gate.future);  // not awaited
/// await gate.pending;          // the load is now parked mid-flight
/// controller.openSomethingElse();   // supersede it
/// gate.complete(7);            // the stale load finishes LAST
/// await running;
/// expect(controller.state, isUnchangedBy(7));
/// ```
class Gate<T> {
  Gate();

  final Completer<T> _value = Completer<T>();
  final Completer<void> _reached = Completer<void>();

  /// Resolves once the code under test has awaited [future].
  Future<void> get pending => _reached.future;

  /// Whether anything is waiting on this gate yet.
  bool get wasReached => _reached.isCompleted;

  /// Whether the gate has been opened (completed or failed).
  bool get isOpen => _value.isCompleted;

  /// The future the code under test awaits. Reading it marks the gate reached.
  Future<T> get future {
    if (!_reached.isCompleted) _reached.complete();
    return _value.future;
  }

  /// Lets the awaited operation finish with [value].
  void complete(T value) {
    if (_value.isCompleted) return;
    _value.complete(value);
  }

  /// Lets the awaited operation finish by THROWING — the other half of a
  /// lifecycle guard, since a superseded operation's error handler must be just
  /// as silent as its success path.
  void fail([Object error = const InjectedFault()]) {
    if (_value.isCompleted) return;
    _value.completeError(error);
  }
}

/// The error [Gate.fail] throws by default. A named type so a test can assert
/// it was (or was not) surfaced, instead of matching on a string.
class InjectedFault implements Exception {
  const InjectedFault([this.message = 'injected fault']);
  final String message;
  @override
  String toString() => 'InjectedFault: $message';
}

/// A stream whose every event the test emits by hand, with the same
/// "someone is listening now" signal [Gate] has.
///
/// For the streaming half of the same problem: a chat turn or an image
/// generation is a stream, and a stale one must be ignored PER EVENT, not just
/// at the end. This lets a test deliver event 1, supersede the operation, then
/// deliver event 2 and assert only the first landed.
class ScriptedStream<T> {
  ScriptedStream() {
    _controller = StreamController<T>(
      onListen: () {
        if (!_listened.isCompleted) _listened.complete();
      },
    );
  }

  late final StreamController<T> _controller;
  final Completer<void> _listened = Completer<void>();

  /// Resolves once the code under test has subscribed.
  Future<void> get listened => _listened.future;

  /// Whether anything has subscribed yet.
  bool get wasListened => _listened.isCompleted;

  /// The stream to hand to the code under test.
  Stream<T> get stream => _controller.stream;

  /// Emits [event] and lets the listener process it before returning, so the
  /// next line of the test observes the state that event produced.
  Future<void> emit(T event) async {
    _controller.add(event);
    await pumpMicrotasks();
  }

  /// Emits an error, then drains — the failure path of the same interleaving.
  Future<void> emitError([Object error = const InjectedFault()]) async {
    _controller.addError(error);
    await pumpMicrotasks();
  }

  /// Closes the stream and lets the listener's `finally`/`onDone` run.
  Future<void> close() async {
    await _controller.close();
    await pumpMicrotasks();
  }
}

/// Lets every already-scheduled microtask and zero-duration timer run.
///
/// The one wait a lifecycle test needs: `await`ing a chain of already-resolved
/// futures is microtask work, so a handful of turns of the event loop is enough
/// — and unlike a `Duration` delay it cannot be too short on a slow machine.
Future<void> pumpMicrotasks({int turns = 8}) async {
  for (var i = 0; i < turns; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Records everything an operation tried to write, so a test can assert that a
/// STALE one wrote nothing at all.
///
/// The difference matters: asserting on final state proves only that the last
/// write won. A stale operation that wrote and was then overwritten still burnt
/// a frame, still fired a listener, and — in the bugs this guards — still wrote
/// to a database. This records the attempts themselves.
class WriteLog<T> {
  final List<T> writes = <T>[];

  /// Records one write.
  void add(T value) => writes.add(value);

  /// Records a write only when [allowed] — the shape a guarded call site has,
  /// so a test can drive both branches through one helper.
  void addIf(bool allowed, T value) {
    if (allowed) writes.add(value);
  }

  bool get isEmpty => writes.isEmpty;
  bool get isNotEmpty => writes.isNotEmpty;
  int get length => writes.length;
  T? get last => writes.isEmpty ? null : writes.last;

  void clear() => writes.clear();
}
