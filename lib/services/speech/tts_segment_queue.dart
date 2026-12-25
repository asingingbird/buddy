import 'dart:async';
import 'dart:collection';

/// The ordered segment queue that feeds [runBoundedPrefetch]'s `next` in both
/// TTS backends (`SherpaOnnxTts`, `CloudTts`): a producer segments incoming
/// text chunks and [add]s them, the pipeline [next]s them out in order, and
/// [next] AWAITS when the queue is empty but more text is still coming (live
/// LLM streaming — the sentence has not been generated yet).
///
/// The awaiting is why this exists as its own type. Both backends had the same
/// wait open-coded around a local `Completer` woken only from the input
/// stream's `onData`/`onDone`/`onError` callbacks — so a run cancelled WITHOUT
/// its input being closed (a tap-to-stop: `CallController.interrupt()` cancels
/// the TTS subscription and the LLM stream but never closes the text sink)
/// left `next()` parked on a completer nothing would ever complete. The run
/// future then never unwound, and the NEXT utterance — which waits for the
/// previous run to release the shared audio player, bounded by a 2-second
/// defensive timeout — paid that full 2 seconds of silence before it could
/// start.
///
/// [cancel] is therefore part of the contract, not a convenience: cancelling
/// wakes a parked [next] so it returns immediately.
class TtsSegmentQueue {
  /// [isCancelledExternally] is polled (not just [cancel]-driven) because a
  /// backend flips its own `_cancelled` flag from several places — a
  /// superseding `speak()`, the event stream's `onCancel`, `stop()` — and
  /// [next] must observe all of them. Those call sites must still call [cancel]
  /// (or [wake]) so a PARKED [next] re-checks the flag rather than sleeping
  /// through it.
  TtsSegmentQueue({
    bool Function()? isCancelled,
    bool Function()? isCancelledExternally,
  }) : isCancelledExternally = isCancelledExternally ?? isCancelled;

  final bool Function()? isCancelledExternally;
  final Queue<String> _queue = Queue<String>();
  bool _inputDone = false;
  bool _cancelled = false;
  Completer<void>? _waiter;

  /// Whether this queue is done handing out segments — cancelled, or drained
  /// after its producer finished.
  bool get isCancelled =>
      _cancelled || (isCancelledExternally?.call() ?? false);

  /// Enqueues one speakable segment and wakes a parked [next].
  void add(String segment) {
    _queue.add(segment);
    wake();
  }

  /// The producer will send no more text (its stream is done or errored).
  /// A parked [next] wakes and drains whatever is left.
  void markInputDone() {
    _inputDone = true;
    wake();
  }

  /// Abandons the run: a parked [next] wakes and returns null immediately
  /// instead of waiting for text that is never coming.
  void cancel() {
    _cancelled = true;
    wake();
  }

  /// Re-checks [next]'s loop conditions now. Call after flipping an external
  /// cancellation flag that [isCancelled] reads.
  void wake() {
    final waiter = _waiter;
    if (waiter != null && !waiter.isCompleted) waiter.complete();
  }

  /// The next segment to synthesize, awaiting its arrival while the producer is
  /// still streaming. Null once the queue is drained and no more is coming, or
  /// as soon as the run is cancelled.
  ///
  /// Cancellation ABANDONS whatever is still queued rather than draining it: a
  /// tap-to-stop means stop talking, not finish the sentences already
  /// segmented. (A producer that merely FINISHED — [markInputDone] — still
  /// drains, which is how a normal reply plays out to its last sentence.)
  Future<String?> next() async {
    while (_queue.isEmpty && !_inputDone && !isCancelled) {
      final waiter = _waiter = Completer<void>();
      await waiter.future;
      _waiter = null;
    }
    if (isCancelled) return null;
    if (_queue.isEmpty) return null;
    return _queue.removeFirst();
  }
}
