import 'dart:async';

import 'package:buddy/services/speech/tts_pipeline.dart';
import 'package:flutter_test/flutter_test.dart';

/// [runBoundedPrefetch] is what both [SherpaOnnxTts] and [CloudTts] use to
/// pipeline segment synthesis behind playback. The property under test is
/// FIRST-DISPATCH LATENCY: the pipeline must start consuming (synthesizing/
/// playing) segment 1 the moment it exists, without first blocking on
/// segments 2 and 3 becoming available from a live upstream (LLM streaming).
/// The old shape filled the whole `prefetchAhead + 1`-deep window before ever
/// awaiting the first result, so segment 1 sat idle behind however long
/// segments 2/3 took to arrive — this is exactly the bug being fixed.
///
/// Segmentation correctness is untouched: this file tests only WHEN
/// [runBoundedPrefetch] starts consuming, never what a segment IS or how many
/// there are.
void main() {
  // The early top-up is opt-in (CloudTts only); every guarantee below holds
  // with it off (the on-device voice) and on.
  for (final eager in [false, true]) {
    group('topUpWhileAwaiting: $eager', () {
      _sharedGuarantees(eager);
    });
  }

  test(
    'off: segment 2 waits for segment 1 to be back (on-device voice)',
    () async {
      final synth = <String, Completer<String>>{};
      final segments = ['one', 'two', 'three', 'four'];
      var i = 0;
      final done = runBoundedPrefetch<String, String>(
        prefetchAhead: 2,
        next: () async => i < segments.length ? segments[i++] : null,
        submit: (segment) => (synth[segment] = Completer<String>()).future,
        consume: (_) async {},
        isCancelled: () => false,
      );

      await pumpEventQueue();
      expect(synth.keys, ['one']);
      synth['one']!.complete('one');
      await pumpEventQueue();
      expect(synth.keys, segments);
      for (final segment in segments.skip(1)) {
        synth[segment]!.complete(segment);
      }
      await done;
    },
  );

  test('off: a stop during segment 1 leaves nothing else submitted', () async {
    // Kokoro's worker cannot drop a queued synthesis: anything submitted
    // early would still run after a stop, ahead of the next utterance.
    final synth = <Completer<String>>[];
    var cancelled = false;
    var nextCalls = 0;
    final done = runBoundedPrefetch<String, String>(
      prefetchAhead: 2,
      next: () async => ++nextCalls <= 6 ? 's$nextCalls' : null,
      submit: (segment) {
        final request = Completer<String>();
        synth.add(request);
        return request.future;
      },
      consume: (_) async {},
      isCancelled: () => cancelled,
    );

    await pumpEventQueue();
    expect(synth, hasLength(1));
    cancelled = true;
    synth.single.complete('s1');
    await done;
    expect(synth, hasLength(1));
  });
  test(
    'segments 2 and 3 are submitted while segment 1 still synthesizes',
    () async {
      // A cloud voice whose synthesis is as slow as playback: waiting for
      // segment 1's result before submitting segment 2 serialized the first
      // two requests and left a multi-second gap after a short sentence.
      final synth = <String, Completer<String>>{};
      final submitted = <String>[];
      final consumed = <String>[];
      final segments = ['one', 'two', 'three', 'four'];
      var i = 0;
      final done = runBoundedPrefetch<String, String>(
        prefetchAhead: 2,
        topUpWhileAwaiting: true,
        next: () async => i < segments.length ? segments[i++] : null,
        submit: (segment) {
          submitted.add(segment);
          return (synth[segment] = Completer<String>()).future;
        },
        consume: (result) async => consumed.add(result),
        isCancelled: () => false,
      );

      await pumpEventQueue();
      expect(
        submitted,
        ['one', 'two', 'three'],
        reason:
            'segments 2-3 must be in flight before segment 1 is back — '
            'prefetchAhead behind the one being awaited, no deeper',
      );
      // Later segments finishing first must not jump the queue.
      synth['three']!.complete('three');
      synth['two']!.complete('two');
      await pumpEventQueue();
      expect(consumed, isEmpty);

      synth['one']!.complete('one');
      await pumpEventQueue();
      expect(consumed, ['one', 'two', 'three']);
      expect(submitted, segments);

      synth['four']!.complete('four');
      await done;
      expect(consumed, segments);
    },
  );

  test('live segment 2 is submitted the moment its text arrives, before '
      'segment 1 is back', () async {
    final secondText = Completer<String?>();
    final synth = <String, Completer<String>>{};
    final consumed = <String>[];
    var index = 0;
    final done = runBoundedPrefetch<String, String>(
      prefetchAhead: 2,
      topUpWhileAwaiting: true,
      next: () async {
        index++;
        if (index == 1) return 'one';
        if (index == 2) return secondText.future;
        return null;
      },
      submit: (segment) => (synth[segment] = Completer<String>()).future,
      consume: (result) async => consumed.add(result),
      isCancelled: () => false,
    );

    await pumpEventQueue();
    expect(synth.keys, ['one']);
    // The LLM streams sentence 2 while sentence 1 is still synthesizing.
    secondText.complete('two');
    await pumpEventQueue();
    expect(synth.keys, ['one', 'two']);
    expect(consumed, isEmpty);

    synth['one']!.complete('one');
    await pumpEventQueue();
    expect(consumed, ['one']);
    synth['two']!.complete('two');
    await done;
    expect(consumed, ['one', 'two']);
  });

  test(
    'a cancel while segment 1 synthesizes unwinds without consuming',
    () async {
      final synth = <Completer<String>>[];
      final consumed = <String>[];
      var cancelled = false;
      var nextCalls = 0;
      final done = runBoundedPrefetch<String, String>(
        prefetchAhead: 2,
        topUpWhileAwaiting: true,
        next: () async => ++nextCalls <= 6 ? 's$nextCalls' : null,
        submit: (segment) {
          final request = Completer<String>();
          synth.add(request);
          return request.future;
        },
        consume: (result) async => consumed.add(result),
        isCancelled: () => cancelled,
      );

      await pumpEventQueue();
      expect(synth, hasLength(3));
      // stop(): the cancel token aborts every in-flight request.
      cancelled = true;
      for (final request in synth) {
        request.completeError(StateError('cancelled'));
      }
      await done;
      expect(consumed, isEmpty);
      expect(synth, hasLength(3), reason: 'nothing new submitted after stop');
    },
  );
}

/// Run in both modes: first dispatch, steady state, order, cancel, errors.
void _sharedGuarantees(bool eager) {
  test(
    'consumes segment 1 WITHOUT waiting for segment 2/3 text to arrive',
    () async {
      final produced = <String>[];
      final consumed = <String>[];
      // Segment 2 is gated behind a completer the test controls, standing in
      // for "still streaming from the LLM" — it must never need to complete
      // before segment 1 is consumed.
      final seg2Gate = Completer<void>();
      var nextCalls = 0;

      Future<String?> next() async {
        nextCalls++;
        switch (nextCalls) {
          case 1:
            produced.add('seg1');
            return 'seg1';
          case 2:
            await seg2Gate.future; // simulates a slow live producer
            produced.add('seg2');
            return 'seg2';
          case 3:
            produced.add('seg3');
            return 'seg3';
          default:
            return null;
        }
      }

      final consumedFirst = Completer<void>();

      await runBoundedPrefetch<String, String>(
        prefetchAhead: 2,
        topUpWhileAwaiting: eager,
        next: next,
        submit: (seg) async => seg, // synthesis stands in as identity
        isCancelled: () => false,
        consume: (result) async {
          consumed.add(result);
          if (result == 'seg1' && !consumedFirst.isCompleted) {
            consumedFirst.complete();
            // Segment 1 was consumed — NOW release segment 2's gate, proving
            // the pipeline did not need it to have arrived already.
            expect(
              produced,
              ['seg1'],
              reason:
                  'segment 2 must not have been produced/fetched yet when '
                  'segment 1 is consumed — the old code fetched all '
                  'prefetchAhead+1 segments up front before consuming any',
            );
            seg2Gate.complete();
          }
        },
      );

      expect(consumed, ['seg1', 'seg2', 'seg3']);
    },
  );

  test('steady state still tops the window back up to prefetchAhead', () async {
    // After the first consume, the pipeline should pipeline again: segment
    // N+1 (and N+2, up to prefetchAhead) synthesize while segment N "plays".
    final submitted = <String>[];
    final consumed = <String>[];
    final segments = ['a', 'b', 'c', 'd', 'e'];
    var i = 0;

    await runBoundedPrefetch<String, String>(
      prefetchAhead: 2,
      topUpWhileAwaiting: eager,
      next: () async => i < segments.length ? segments[i++] : null,
      submit: (seg) async {
        submitted.add(seg);
        return seg;
      },
      isCancelled: () => false,
      consume: (result) async {
        consumed.add(result);
      },
    );

    expect(consumed, segments);
    expect(submitted, segments);
  });

  test('consumes segment 2 while segment 3 text is still gated', () async {
    final second = Completer<String?>();
    final third = Completer<String?>();
    final consumed = <String>[];
    var index = 0;
    final done = runBoundedPrefetch<String, String>(
      prefetchAhead: 2,
      topUpWhileAwaiting: eager,
      next: () async {
        index++;
        if (index == 1) return 'one';
        if (index == 2) return second.future;
        if (index == 3) return third.future;
        return null;
      },
      submit: (segment) async => segment,
      consume: (result) async => consumed.add(result),
      isCancelled: () => false,
    );

    await Future<void>.delayed(Duration.zero);
    expect(consumed, ['one']);
    second.complete('two');
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(consumed, ['one', 'two']);
    third.complete(null);
    await done;
  });

  test('cancellation stops without consuming further segments', () async {
    final consumed = <String>[];
    var cancelled = false;
    var i = 0;
    final segments = ['a', 'b', 'c'];

    await runBoundedPrefetch<String, String>(
      prefetchAhead: 2,
      topUpWhileAwaiting: eager,
      next: () async => i < segments.length ? segments[i++] : null,
      submit: (seg) async => seg,
      isCancelled: () => cancelled,
      consume: (result) async {
        consumed.add(result);
        if (result == 'a') cancelled = true; // stop() called mid-run
      },
    );

    expect(consumed, ['a']);
  });

  test('a segment whose text arrives after a stop is not submitted', () async {
    // Kokoro's worker cannot drop a synthesis it was handed (UNC-294).
    var cancelled = false;
    final submitted = <int>[];
    final secondText = Completer<void>();
    var nextCalls = 0;
    await runBoundedPrefetch<int, int>(
      prefetchAhead: 2,
      topUpWhileAwaiting: eager,
      next: () async {
        nextCalls++;
        if (nextCalls == 2) await secondText.future;
        return nextCalls <= 5 ? nextCalls : null;
      },
      submit: (segment) async {
        submitted.add(segment);
        return segment;
      },
      consume: (segment) async {
        if (segment != 1) return;
        cancelled = true; // Stop during segment 1's playback.
        secondText.complete();
      },
      isCancelled: () => cancelled,
    );
    await pumpEventQueue();

    expect(submitted, [1]);
  });

  test('a stop while waiting for text ends the run when the text still '
      'arrives', () async {
    // Segment 1 has played and the run waits for segment 2's text when the
    // stop comes; the text then arrives anyway. The run must still end.
    var cancelled = false;
    final submitted = <int>[];
    final secondText = Completer<void>();
    var nextCalls = 0;
    var ended = false;
    unawaited(
      runBoundedPrefetch<int, int>(
        prefetchAhead: 2,
        topUpWhileAwaiting: eager,
        next: () async {
          nextCalls++;
          if (nextCalls == 2) await secondText.future;
          return nextCalls <= 3 ? nextCalls : null;
        },
        submit: (segment) async {
          submitted.add(segment);
          return segment;
        },
        consume: (_) async {},
        isCancelled: () => cancelled,
      ).then((_) => ended = true),
    );

    await pumpEventQueue();
    expect(submitted, [1]);
    expect(ended, isFalse);
    cancelled = true;
    secondText.complete();
    await pumpEventQueue();

    expect(ended, isTrue);
    expect(submitted, [1]);
  });

  test('a submit failure is routed to onError and the run continues', () async {
    final consumed = <String>[];
    final errors = <Object>[];
    var i = 0;
    final segments = ['ok1', 'boom', 'ok2'];

    await runBoundedPrefetch<String, String>(
      prefetchAhead: 2,
      topUpWhileAwaiting: eager,
      next: () async => i < segments.length ? segments[i++] : null,
      submit: (seg) async {
        if (seg == 'boom') throw StateError('synth failed');
        return seg;
      },
      isCancelled: () => false,
      onError: (e, s) => errors.add(e),
      consume: (result) async => consumed.add(result),
    );

    expect(consumed, ['ok1', 'ok2']);
    expect(errors, hasLength(1));
  });

  test(
    'a failed first segment does not hold the second behind gated text',
    () async {
      final third = Completer<String?>();
      final consumed = <String>[];
      var index = 0;
      final done = runBoundedPrefetch<String, String>(
        prefetchAhead: 2,
        topUpWhileAwaiting: eager,
        next: () async {
          index++;
          if (index == 1) return 'bad';
          if (index == 2) return 'good';
          if (index == 3) return third.future;
          return null;
        },
        submit: (segment) async {
          if (segment == 'bad') throw StateError('failed');
          return segment;
        },
        consume: (result) async => consumed.add(result),
        isCancelled: () => false,
        onError: (_, _) {},
      );

      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(consumed, ['good']);
      third.complete(null);
      await done;
    },
  );
}
