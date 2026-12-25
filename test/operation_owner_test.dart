import 'package:buddy/core/operation_owner.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fault_injection.dart';

/// The primitive five controllers had each hand-written, pinned once.
///
/// Every test here corresponds to a way the hand-written version could be got
/// wrong while still LOOKING right — which is the whole reason to have one
/// implementation instead of five:
///
///  * reading the field instead of the captured epoch, making the guard a
///    tautology that always passes;
///  * bumping the epoch without cancelling, so the abandoned request keeps
///    streaming (and billing);
///  * cancelling without bumping, so the abandoned request's handlers still
///    write to the state that replaced it;
///  * letting a superseded operation's `finally` clear the LIVE operation's
///    cancel handle, silently disarming `stop()`.
///
/// The interleavings are driven by [Gate], so each is exact rather than timed.
void main() {
  /// A cancellable handle that records whether it was cancelled — the shape of
  /// `LlmCancelToken` without the transport.
  OperationOwner<_Token> owner() =>
      OperationOwner<_Token>(cancel: (t) => t.cancel());

  group('ticket identity', () {
    test('a fresh ticket owns the state', () {
      final op = owner().begin();
      expect(op.isCurrent, isTrue);
      expect(op.isStale, isFalse);
    });

    test('beginning again makes the earlier ticket stale', () {
      final o = owner();
      final first = o.begin();
      final second = o.begin();
      expect(first.isStale, isTrue);
      expect(second.isCurrent, isTrue);
    });

    test('a ticket cannot be made current again by a later operation', () {
      // The tautology guard: `epoch != _epoch` written against a re-read field
      // would come back true here, because the counter moved on twice.
      final o = owner();
      final first = o.begin();
      o.begin();
      o.begin();
      expect(first.isStale, isTrue);
    });
  });

  group('cancellation is tied to the epoch', () {
    test('supersede cancels the previous operation AND invalidates it', () {
      final o = owner();
      final first = o.begin();
      final token = _Token();
      o.attach(first, token);

      final second = o.supersede();

      expect(
        token.cancelled,
        isTrue,
        reason: 'bumping without cancelling leaves the old request streaming',
      );
      expect(
        first.isStale,
        isTrue,
        reason: 'cancelling without bumping leaves its handlers able to write',
      );
      expect(second.isCurrent, isTrue);
      expect(o.isActive, isFalse);
    });

    test('begin() supersedes WITHOUT cancelling, deliberately', () {
      // Draw wants this: a second generation takes over the canvas while the
      // first is left to finish saving its images elsewhere.
      final o = owner();
      final first = o.begin();
      final token = _Token();
      o.attach(first, token);

      o.begin();

      expect(token.cancelled, isFalse);
      expect(first.isStale, isTrue);
    });

    test('cancelActive stops the operation but leaves it current', () {
      // A user-initiated stop: the run must still reach its own `finally` to
      // mark the attempt interrupted, which a bumped epoch would skip.
      final o = owner();
      final op = o.begin();
      final token = _Token();
      o.attach(op, token);

      o.cancelActive();

      expect(token.cancelled, isTrue);
      expect(
        op.isCurrent,
        isTrue,
        reason: 'the cancelled run still owns its own tidy-up',
      );
      expect(o.isActive, isFalse);
    });

    test('cancelActive on an idle owner is harmless', () {
      final o = owner();
      expect(o.cancelActive, returnsNormally);
      expect(o.isActive, isFalse);
    });

    test('the handle is reachable for passing to a service call', () {
      final o = owner();
      final op = o.begin();
      final token = _Token();
      o.attach(op, token);
      expect(o.handle, same(token));
    });
  });

  group('a stale operation cannot disarm the live one', () {
    test('attaching from a stale ticket is ignored', () {
      // A handle is created after the first await, so by then the operation may
      // already be superseded. Recording it anyway means the NEXT stop() cancels
      // the abandoned token and leaves the visible operation unstoppable.
      final o = owner();
      final stale = o.begin();
      final live = o.begin();
      final liveToken = _Token();
      o.attach(live, liveToken);

      final staleToken = _Token();
      o.attach(stale, staleToken);

      expect(o.handle, same(liveToken));
      o.cancelActive();
      expect(liveToken.cancelled, isTrue);
      expect(staleToken.cancelled, isFalse);
    });

    test('releasing from a stale ticket leaves the live handle armed', () {
      final o = owner();
      final stale = o.begin();
      final live = o.begin();
      final liveToken = _Token();
      o.attach(live, liveToken);

      // The superseded run's `finally`, arriving late.
      o.release(stale);

      expect(
        o.isActive,
        isTrue,
        reason: 'a late finally must not silently disarm stop()',
      );
      o.cancelActive();
      expect(liveToken.cancelled, isTrue);
    });

    test('releasing from the owning ticket clears the handle', () {
      final o = owner();
      final op = o.begin();
      o.attach(op, _Token());
      o.release(op);
      expect(o.isActive, isFalse);
    });
  });

  group('deterministic stale completion', () {
    test('a superseded operation writes nothing after it resumes', () async {
      final o = owner();
      final writes = WriteLog<String>();
      final gate = Gate<String>();

      Future<void> load(String label, Future<String> slow) async {
        final op = o.begin();
        final value = await slow;
        // The one line every controller repeats. With the ticket it cannot be
        // written as a tautology.
        if (op.isStale) return;
        writes.add('$label:$value');
      }

      final first = load('first', gate.future);
      await gate.pending;

      // The user moves on before the slow load returns.
      final second = load('second', Future.value('fresh'));
      await second;

      gate.complete('stale');
      await first;

      expect(writes.writes, ['second:fresh']);
    });

    test('a superseded operation that FAILS is equally silent', () async {
      final o = owner();
      final errors = WriteLog<Object>();
      final gate = Gate<String>();

      Future<void> load(Future<String> slow) async {
        final op = o.begin();
        try {
          await slow;
        } catch (e) {
          // A guard on the success path only is half a guard: a stale failure
          // used to surface as an error banner over the new session's content.
          if (op.isStale) return;
          errors.add(e);
        }
      }

      final failing = load(gate.future);
      await gate.pending;
      o.begin(); // the user moves on
      gate.fail();
      await failing;

      expect(errors.isEmpty, isTrue);
    });

    test('a live operation that fails DOES surface its error', () async {
      // The other half — a guard that silences everything is not a guard.
      final o = owner();
      final errors = WriteLog<Object>();
      final gate = Gate<String>();

      Future<void> load(Future<String> slow) async {
        final op = o.begin();
        try {
          await slow;
        } catch (e) {
          if (op.isStale) return;
          errors.add(e);
        }
      }

      final failing = load(gate.future);
      await gate.pending;
      gate.fail(const InjectedFault('provider refused'));
      await failing;

      expect(errors.length, 1);
      expect(errors.last, isA<InjectedFault>());
    });

    test('a superseded STREAM stops landing events mid-flight', () async {
      final o = owner();
      final writes = WriteLog<int>();
      final script = ScriptedStream<int>();

      Future<void> run() async {
        final op = o.begin();
        await for (final event in script.stream) {
          // Per-event, not just at the end: a stream superseded halfway must
          // stop writing from that point on.
          if (op.isStale) continue;
          writes.add(event);
        }
      }

      final running = run();
      await script.listened;
      await script.emit(1);
      await script.emit(2);

      o.begin(); // superseded while still streaming

      await script.emit(3);
      await script.emit(4);
      await script.close();
      await running;

      expect(writes.writes, [1, 2]);
    });

    test('a stale run finishing last does not clear the live cancel', () async {
      // The full interleaving the `release(ticket)` scoping exists for.
      final o = owner();
      final gate = Gate<void>();

      Future<void> run(Future<void> slow, _Token token) async {
        final op = o.begin();
        o.attach(op, token);
        try {
          await slow;
        } finally {
          o.release(op);
        }
      }

      final staleToken = _Token();
      final stale = run(gate.future, staleToken);
      await gate.pending;

      final liveToken = _Token();
      await run(Future<void>.value(), liveToken);
      // The live run has finished and released its own handle; re-arm it the way
      // a second turn would.
      final live = o.begin();
      o.attach(live, liveToken);

      gate.complete(null); // the stale run's finally runs LAST
      await stale;

      expect(
        o.isActive,
        isTrue,
        reason: 'the late release must not have cleared the live handle',
      );
      o.cancelActive();
      expect(liveToken.cancelled, isTrue);
      expect(staleToken.cancelled, isFalse);
    });
  });
}

/// A minimal cancellable handle: `LlmCancelToken` reduced to the one property a
/// lifecycle test cares about.
class _Token {
  bool cancelled = false;
  void cancel() => cancelled = true;
}
