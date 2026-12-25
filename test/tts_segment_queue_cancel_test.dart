import 'package:buddy/services/speech/tts_segment_queue.dart';
import 'package:flutter_test/flutter_test.dart';

/// A streaming TTS run parks on the segment queue whenever the queue is empty
/// but the model is still generating the next sentence. Interrupting the run
/// (barge-in) must UNPARK it immediately.
///
/// The regression this guards: `CallController.interrupt()` cancels the TTS
/// subscription and the LLM stream but never closes the text sink, so nothing
/// woke the parked waiter. The run future stayed pending, and the next
/// utterance — which waits for the previous run to release the shared audio
/// player behind a defensive 2-second timeout — was silent for that full
/// 2 seconds before it could start.
///
/// Deterministic by construction: no sleeps, no wall-clock timing. The parked
/// `next()` is observed via a completion flag on its future, and the test
/// asserts it resolves within a bounded number of microtask drains.
void main() {
  test('a parked next() resolves as soon as the run is cancelled', () async {
    final q = TtsSegmentQueue();

    // Park: queue empty, producer still streaming.
    var resolved = false;
    String? got;
    final pending = q.next().then((v) {
      resolved = true;
      got = v;
    });

    await pumpEventQueue();
    expect(
      resolved,
      isFalse,
      reason: 'nothing to speak yet and more text is coming — must wait',
    );

    q.cancel();
    await pending;

    expect(resolved, isTrue, reason: 'cancel must unpark the waiter');
    expect(
      got,
      isNull,
      reason:
          'a cancelled run has no next segment — it must not be left '
          'waiting for text that will never arrive',
    );
  });

  test(
    'a parked next() resolves when an externally-flagged cancel is woken',
    () async {
      // The backends flip their own `_cancelled` field from several places (a
      // superseding speak(), the event stream's onCancel, stop()). Polling it
      // is not enough on its own: a PARKED next() is not running, so the flip
      // must be paired with a wake().
      var cancelled = false;
      final q = TtsSegmentQueue(isCancelledExternally: () => cancelled);

      var resolved = false;
      final pending = q.next().then((_) => resolved = true);
      await pumpEventQueue();
      expect(resolved, isFalse);

      cancelled = true;
      q.wake();
      await pending;

      expect(resolved, isTrue);
    },
  );

  test('a parked next() still resolves on real arriving text', () async {
    final q = TtsSegmentQueue();

    final pending = q.next();
    await pumpEventQueue();

    q.add('Hello there.');

    expect(await pending, 'Hello there.');
  });

  test('a parked next() resolves to null when the producer finishes', () async {
    final q = TtsSegmentQueue();

    final pending = q.next();
    await pumpEventQueue();

    q.markInputDone();

    expect(await pending, isNull);
  });

  test('queued segments are handed out in order, then null', () async {
    final q = TtsSegmentQueue()
      ..add('One.')
      ..add('Two.')
      ..markInputDone();

    expect(await q.next(), 'One.');
    expect(await q.next(), 'Two.');
    expect(await q.next(), isNull);
  });

  test('cancelling mid-queue abandons the remaining segments rather than '
      'draining them', () async {
    final q = TtsSegmentQueue()
      ..add('One.')
      ..add('Two.');

    expect(await q.next(), 'One.');
    q.cancel();

    expect(
      await q.next(),
      isNull,
      reason:
          'a barge-in must stop the reply, not keep speaking what was '
          'already queued',
    );
  });
}
