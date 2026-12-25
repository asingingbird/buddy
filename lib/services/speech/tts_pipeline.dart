import 'dart:async';
import 'dart:collection';

/// Bounded-prefetch pipeline shared by [SherpaOnnxTts] and [CloudTts]: pulls
/// segments from [next], starts async work for each via [submit] keeping up to
/// [prefetchAhead] extra requests in flight AHEAD of the one about to play, and
/// hands each result to [consume] strictly in order.
///
/// **First-dispatch latency fix:** the pipeline only ever WAITS on ONE
/// in-flight request before its first [consume] — it does NOT wait for the
/// full `prefetchAhead + 1`-deep window to fill before playing anything. The old
/// shape called `next()` up to `prefetchAhead + 1` times BEFORE ever awaiting
/// the first result, and [next] blocks until its upstream segment exists — for
/// live LLM streaming (`speakCallStream`), that meant segment 1's audio (whose
/// synthesis may already be finished) sat unplayed until segments 2 and 3 had
/// ALSO been streamed, segmented, and queued, adding one or two sentences'
/// worth of live generation latency before any sound was heard. Priming to
/// depth 1 removes that dependency: segment 1 starts synthesizing (and then
/// playing) the moment it exists, with no need to wait on segment 2/3's text.
///
/// **No serial start ([topUpWhileAwaiting]):** when set, right after priming
/// the window tops up to the full `prefetchAhead + 1` depth CONCURRENTLY with
/// awaiting segment 1's result — never behind it. Waiting for segment 1's
/// result before submitting segment 2 serializes the first two requests: a
/// cloud voice that takes as long to synthesize as to play (Gemini TTS: 3-5 s
/// per request, served in parallel) then leaves a multi-second gap after a
/// short first sentence. With it, segments 2 and 3 are submitted as soon as
/// their text exists, while segment 1 is still synthesizing; segment 1 is
/// still consumed first and never waits on their text. Only a caller whose
/// submitted requests a stop can abort should set it (CloudTts: the cancel
/// token aborts every in-flight request). The on-device voice leaves it off:
/// its worker cannot drop queued syntheses, so requests submitted early would
/// still run after a stop, ahead of the next utterance's first sentence.
///
/// Either way the window tops up concurrently before each [consume],
/// pipelining segment N+1's synthesis behind segment N's playback.
/// Segmentation itself ([next]'s source) is untouched: this changes only WHEN
/// the pipeline submits and consumes what the segmenter already produced.
///
/// [isCancelled] is polled between awaits so an external stop() unwinds
/// promptly. [next] returns null once the producer is exhausted. A failure
/// awaiting a submitted request is routed to [onError] (so the caller can tally
/// it) rather than aborting the whole run — matching both backends' "skip one
/// bad segment, keep the reply playing" behavior. A throw from [next] itself
/// (or from [submit], before it returns a future) ends the producer: the
/// requests already submitted still play, then the run throws it.
Future<void> runBoundedPrefetch<S, R>({
  required int prefetchAhead,
  required Future<S?> Function() next,
  required Future<R> Function(S segment) submit,
  required Future<void> Function(R result) consume,
  required bool Function() isCancelled,
  void Function(Object error, StackTrace stack)? onError,
  bool topUpWhileAwaiting = false,
}) async {
  final inFlight = Queue<Future<R>>();
  var producerDone = false;
  Future<void>? activeFill;
  // The depth the running fill aims for; the latest [topUp] sets it, so a
  // fill started while a result was being awaited deepens to the full window
  // once that result is in hand.
  var fillTarget = 0;
  Completer<void>? availability;
  // A throw from [next] or [submit] in a fill nobody awaits would leave the
  // loop below waiting for a segment that never comes (UNC-336). It ends the
  // producer instead: the requests already submitted still play, then the run
  // ends with that error.
  (Object, StackTrace)? producerError;

  void signalAvailability() {
    final signal = availability;
    if (signal != null && !signal.isCompleted) signal.complete();
  }

  Future<void> fill() async {
    try {
      while (!producerDone && inFlight.length < fillTarget && !isCancelled()) {
        final segment = await next();
        if (segment == null) {
          producerDone = true;
          signalAvailability();
          break;
        }
        // A stop may have come while [next] waited for this segment's text: a
        // submitted segment can't be taken back from the on-device worker
        // (UNC-294). Wake a loop waiting for this segment, or the run never
        // ends.
        if (isCancelled()) {
          signalAvailability();
          break;
        }
        final future = submit(segment);
        // A submitted request can sit in [inFlight] for a while before its
        // turn to be awaited (below) — e.g. it fails on the SAME microtask it
        // is created, well before [fill] returns and the caller reaches the
        // `try { await future }` that actually handles the error.
        // [Future.ignore] marks the error "observed" for the zone's
        // uncaught-error reporting WITHOUT consuming it — a later
        // `await future` (below) still throws it normally, exactly as if
        // `.ignore()` had never been called.
        future.ignore();
        inFlight.add(future);
        signalAvailability();
      }
    } catch (error, stack) {
      producerError = (error, stack);
      producerDone = true;
      signalAvailability();
    }
  }

  Future<void> topUp(int upTo) {
    fillTarget = upTo;
    final current = activeFill;
    if (current != null) return current;
    late final Future<void> started;
    started = fill().whenComplete(() {
      if (identical(activeFill, started)) activeFill = null;
    });
    activeFill = started;
    return started;
  }

  // Prime exactly ONE request — see the doc comment above for why this must
  // not be `prefetchAhead` deep.
  await topUp(1);
  while (inFlight.isNotEmpty) {
    if (isCancelled()) return;
    final future = inFlight.removeFirst();
    if (topUpWhileAwaiting) {
      // Keep [prefetchAhead] requests going behind this one WHILE it
      // finishes, not after: for the first segment this is what stops
      // segment 2 from waiting out segment 1's whole synthesis (see "No
      // serial start" above). It may block on [next], so it never gates
      // awaiting [future].
      topUp(prefetchAhead).ignore();
    }
    final R result;
    try {
      result = await future;
    } catch (e, s) {
      onError?.call(e, s);
      if (isCancelled()) return;
      // Top up (may itself block on the next segment's text) before trying
      // the next in-flight item — there is nothing to consume yet.
      final refill = topUp(prefetchAhead + 1);
      refill.ignore();
      if (inFlight.isEmpty && !producerDone) {
        availability = Completer<void>();
        if (inFlight.isNotEmpty || producerDone) signalAvailability();
        await availability.future;
        availability = null;
      }
      continue;
    }
    if (isCancelled()) return;
    // Top up the window CONCURRENTLY with consuming this result, not before
    // it: topping up can block on [next] (waiting for more live-streamed
    // text), and blocking THAT ahead of [consume] is exactly the bug this
    // pipeline exists to fix — it would re-impose the "wait for segment 2/3's
    // text before playing segment 1" stall on every iteration, not just the
    // first. Running them concurrently keeps the steady-state benefit (segment
    // N+1 synthesizes while segment N plays) without gating playback on it.
    final refill = topUp(prefetchAhead + 1);
    refill.ignore();
    await consume(result);
    if (isCancelled()) return;
    if (inFlight.isEmpty && !producerDone) {
      availability = Completer<void>();
      if (inFlight.isNotEmpty || producerDone) signalAvailability();
      await availability.future;
      availability = null;
    }
  }
  final error = producerError;
  if (error != null) Error.throwWithStackTrace(error.$1, error.$2);
}
