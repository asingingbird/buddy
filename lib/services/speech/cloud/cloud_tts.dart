import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../../core/log.dart';
import '../../../domain/speech/speech.dart';
import '../read_aloud_focus.dart';
import '../tts_backend.dart';
import '../tts_pipeline.dart';
import '../tts_segment_queue.dart';
import '../tts_segmenter.dart';
import 'cloud_clip_player.dart' as clip_player;
import 'cloud_speech_adapter.dart';

/// How many sentences to synthesize AHEAD of the one playing. Network latency
/// hides behind playback exactly as synth time does on-device; bounded so a
/// long reply isn't fully fetched up front (wasted cost when the user stops).
const int _kPrefetchAhead = 2;

/// Cloud text-to-speech backend. Mirrors [SherpaOnnxTts]'s proven pipeline
/// (single shared player, sentence queue, bounded prefetch, ordered gapless
/// playback, cancel-safe) but swaps on-device synthesis for a per-sentence
/// [CloudTtsAdapter.synthesize] call.
///
/// [providesWordBoundaries] is false — cloud clips carry no per-word timing, so
/// read-aloud degrades to plain playback (no highlight), exactly as the
/// [TtsBackend] contract anticipates.
class CloudTts implements TtsBackend {
  // Public named params intentionally map to private fields, which initialising
  // formals cannot express.
  // ignore_for_file: prefer_initializing_formals
  CloudTts({
    required CloudTtsAdapter adapter,
    required CloudSpeechConfig config,
    required String backendId,
  }) : _adapter = adapter,
       _config = config,
       _backendId = backendId;

  final CloudTtsAdapter _adapter;
  final CloudSpeechConfig _config;
  final String _backendId;

  final AudioPlayer _player = AudioPlayer();
  StreamController<TtsEvent>? _controller;
  bool _cancelled = false;
  Future<void>? _runFuture;
  CancelSignal? _cancel;

  /// The current run's segment queue, so every place that flips [_cancelled]
  /// can also WAKE a `next()` already parked waiting for the next sentence.
  /// Without that wake the run only unwound via the defensive 2-second
  /// `previous?.timeout(...)` below — two seconds of silence after a
  /// tap-to-stop.
  TtsSegmentQueue? _segments;

  @override
  String get id => _backendId;

  @override
  String get label => 'Cloud (${_adapter.id})';

  @override
  bool get providesWordBoundaries => false;

  /// A configured cloud backend is always "supported" (network availability is
  /// surfaced as a runtime [TtsError], not a capability gate).
  @override
  Future<bool> isSupported() async => true;

  /// The facade tracks the human language label; cloud TTS accepts any text.
  @override
  Future<List<String>> languages() async => const [];

  CancelSignal? _preconnectCancel;

  @override
  Future<void> warmUp() => preconnect();

  double? _speed;

  @override
  double? get speed => _speed ?? _config.speed;

  @override
  int? get speakerId => null;

  @override
  void updateParameters({double? speed, int? speakerId}) {
    if (speed != null) _speed = speed;
  }

  @override
  void refreshFrom(TtsBackend other) {
    _speed = other.speed;
  }

  Future<void> preconnect() async {
    _preconnectCancel?.cancel();
    final cancel = CancelSignal();
    _preconnectCancel = cancel;
    await _adapter.preconnect(_config, cancel: cancel);
    if (identical(_preconnectCancel, cancel)) _preconnectCancel = null;
  }

  @override
  Stream<TtsEvent> speak(String text, {String? localeId, String? instruct}) {
    return _speakInternal(
      Stream.value(text),
      localeId: localeId,
      instruct: instruct,
    );
  }

  @override
  Stream<TtsEvent> speakStream(
    Stream<String> sentences, {
    String? localeId,
    String? instruct,
  }) {
    return _speakInternal(sentences, localeId: localeId, instruct: instruct);
  }

  Stream<TtsEvent> _speakInternal(
    Stream<String> input, {
    String? localeId,
    String? instruct,
  }) {
    // One utterance at a time: cancel + await the prior run before starting, so
    // both runs never race the single shared AudioPlayer (see SherpaOnnxTts).
    final previous = _runFuture;
    _controller?.close();
    _cancelled = true;
    _cancel?.cancel();
    // Unpark the superseded run if it is waiting on the next sentence: its
    // input sink is NOT closed here, so nothing else would wake it and the
    // await below would burn its whole 2s timeout in silence.
    _segments?.cancel();
    final controller = StreamController<TtsEvent>();
    _controller = controller;
    controller.onCancel = () {
      if (!identical(_controller, controller)) return;
      _controller = null;
      _cancelled = true;
      _cancel?.cancel();
      _segments?.cancel();
    };
    _runFuture = () async {
      try {
        await _player.stop();
      } catch (_) {}
      try {
        await previous?.timeout(const Duration(seconds: 2));
      } catch (_) {}
      if (identical(_controller, controller)) {
        _cancelled = false;
        _cancel = CancelSignal();
        await _run(
          controller,
          input,
          language: localeId?.split('-').first.toLowerCase(),
          instruct: instruct,
        );
      } else {
        if (!controller.isClosed) await controller.close();
      }
    }();
    return controller.stream;
  }

  Future<void> _run(
    StreamController<TtsEvent> controller,
    Stream<String> input, {
    String? instruct,
    String? language,
  }) async {
    // Ordered queue of speakable sentences; producer segments incoming chunks,
    // consumer synth+plays. The queue owns the "wait for the next sentence"
    // park, and a cancel unparks it — see [TtsSegmentQueue].
    final segments = TtsSegmentQueue(
      isCancelledExternally: () => controller.isClosed || _cancelled,
    );
    _segments = segments;
    StreamSubscription<String>? sub;
    try {
      controller.add(const TtsStarted());

      sub = input.listen(
        (chunk) {
          for (final seg in segmentForSpeech(chunk, language: language)) {
            if (seg.trim().isEmpty) continue;
            segments.add(seg);
          }
        },
        onDone: segments.markInputDone,
        onError: (_) => segments.markInputDone(),
      );

      final tally = await _pipelinePlay(
        controller: controller,
        instruct: instruct,
        next: segments.next,
      );
      await sub.cancel();

      if (!controller.isClosed && !_cancelled) {
        // Nothing was spoken but segments were attempted → the voice is broken
        // (bad key, wrong endpoint, a model this provider can't actually serve).
        // Report it: finishing "successfully" in silence is indistinguishable
        // from the app being broken, and the only other evidence is a log line.
        if (tally.played == 0 && tally.failed > 0) {
          controller.add(
            TtsError(
              'Cloud voice failed: ${_reasonOf(tally.lastError)}. '
              'Pick a different read-aloud voice in Settings.',
              cause: tally.lastError,
            ),
          );
        } else {
          if (tally.failed > 0) {
            // Partial loss: some sentences were dropped from the reading,
            // which the screen says after the read (SPEECH-56 A).
            AppLog.log(
              'tts',
              'cloud speak finished with ${tally.failed} skipped segment(s)',
            );
          }
          controller.add(TtsCompleted(skipped: tally.failed));
        }
        await controller.close();
      }
    } on TtsPlaybackHalted {
      // Another app took the audio focus mid-clip (Android): the read ends
      // as its Stop ends it, its requests cancelled (SPEECH-57.3 A).
      if (identical(_controller, controller)) await _halt();
    } catch (e, s) {
      AppLog.error('tts', 'cloud speak failed', e, s);
      final cause = TtsPlaybackBrokeOff.causeOf(e);
      if (!controller.isClosed) {
        controller.add(TtsError('Cloud TTS failed: $cause', cause: cause));
        await controller.close();
      }
    } finally {
      // A read that ended early lets go of its text and of a wait for more.
      segments.cancel();
      await sub?.cancel();
      if (identical(_controller, controller)) _controller = null;
      if (identical(_segments, segments)) _segments = null;
    }
  }

  /// Bounded-prefetch pipeline (see [runBoundedPrefetch] for the
  /// first-dispatch-latency contract). [next] awaits the next sentence or null.
  ///
  /// Returns a tally of how many segments played vs. failed, so the caller can
  /// tell "a sentence was skipped" (said after the read) from "this voice is
  /// broken" (must be surfaced — otherwise a model that fails EVERY request
  /// just plays silence and the only evidence is a log line).
  Future<({int played, int failed, Object? lastError})> _pipelinePlay({
    required StreamController<TtsEvent> controller,
    required Future<String?> Function() next,
    String? instruct,
  }) async {
    var played = 0;
    var failed = 0;
    Object? lastError;

    await runBoundedPrefetch<String, CloudAudioClip>(
      prefetchAhead: _kPrefetchAhead,
      // Submit sentences 2-3 while sentence 1 is still synthesizing: a slow
      // cloud voice otherwise leaves a gap after a short first sentence, and
      // a stop aborts every in-flight request through [_cancel].
      topUpWhileAwaiting: true,
      next: next,
      // A sentence whose request fails is asked for once more, after a
      // 429's Retry-After (at most 5 s) or a short pause; a Stop never is
      // (owner, 2026-11-30, SPEECH-56 A).
      submit: (seg) {
        final cancel = _cancel;
        final config = _config.copyWith(speed: _speed ?? _config.speed);
        return sendSpeechRequestOnceMore(
          () => _adapter.synthesize(
            seg,
            config,
            cancel: cancel,
            instruct: instruct,
          ),
          cancel: cancel,
          onRetry: (e, wait) => AppLog.log(
            'tts',
            'cloud synth failed for a segment (${_reasonOf(e)}); '
                'asking again in ${wait.inMilliseconds} ms',
          ),
        );
      },
      isCancelled: () => controller.isClosed || _cancelled,
      onError: (e, s) {
        // A user stop aborts the in-flight request via its cancel token: that
        // is the cancel path, not a broken voice — never logged or tallied.
        if (controller.isClosed || _cancelled) return;
        // Skip a sentence that failed its second request too and keep the
        // run going, but count it: the read ends with the count, or, if
        // nothing played, with the voice's error.
        failed++;
        lastError = e;
        AppLog.error('tts', 'cloud synth failed for a segment', e, s);
      },
      consume: (clip) async {
        // A write/playback failure here must NOT silently count as a played
        // segment (that would let a broken voice finish "successfully" in
        // silence — see the tally doc above) but must also NOT abort the
        // whole run: skip this one clip and keep going, exactly like a synth
        // failure from [onError] above. Cancellation is reported as `false`
        // (not thrown) by [_playClip] — it is the user stopping playback, not
        // a failure, so it must never be tallied as one.
        try {
          if (await _playClip(clip, controller)) played++;
        } on TtsPlaybackBrokeOff {
          // Not skipped: a clip that broke off ends the read ([_run]).
          rethrow;
        } on TtsPlaybackHalted {
          // Not skipped: another app took the audio, which ends the read
          // as Stop does ([_run]).
          rethrow;
        } catch (e, s) {
          failed++;
          lastError = e;
          AppLog.error('tts', 'cloud clip playback failed', e, s);
        }
      },
    );
    return (played: played, failed: failed, lastError: lastError);
  }

  /// A short, human-readable reason from a synth failure, for the UI.
  static String _reasonOf(Object? error) {
    if (error is DioException) {
      final code = error.response?.statusCode;
      if (code == 401 || code == 403) return 'the API key was rejected';
      if (code == 429) return 'the provider rate-limited the request';
      if (code == 404) return 'the model or endpoint was not found';
      if (code != null && code >= 500) {
        return 'the provider returned a server error ($code)';
      }
      if (code != null) return 'the provider returned HTTP $code';
      return error.message ?? 'the request failed';
    }
    return error?.toString() ?? 'unknown error';
  }

  @visibleForTesting
  static void resetScavengeForTesting() =>
      clip_player.resetScavengeForTesting();

  Future<bool> _playClip(
    CloudAudioClip clip,
    StreamController<TtsEvent> controller,
  ) {
    return clip_player.playCloudClip(
      player: _player,
      clip: clip,
      isCancelled: () => controller.isClosed || _cancelled,
    );
  }

  @override
  Future<void> stop() async {
    // A disposed voice has already ended its run, and its player is gone.
    if (_disposed) return;
    await _halt();
  }

  Future<void> _halt() async {
    final c = _controller;
    if (c != null && identical(_controller, c)) _controller = null;
    _preconnectCancel?.cancel();
    _preconnectCancel = null;
    _cancelled = true;
    _cancel?.cancel();
    // Unpark a run waiting on the next sentence: stop() is the tap-to-stop
    // path, and its input stream is NOT closed here.
    _segments?.cancel();
    await _stopPlayer();
    if (c != null && !c.isClosed) {
      c.add(const TtsCancelled());
      await c.close();
    }
  }

  /// As [SherpaOnnxTts]: a player that fails to stop is logged, not thrown.
  Future<void> _stopPlayer() async {
    try {
      await _player.stop();
    } catch (error, stack) {
      AppLog.error('tts', 'cloud player stop failed', error, stack);
    }
  }

  bool _disposed = false;

  /// Ends a playing run first, as [SherpaOnnxTts.dispose] does: the cache can
  /// swap this voice out mid-read (SPEECH-36), and that read must end with
  /// [TtsCancelled] rather than wait for a player that no longer exists.
  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(() async {
      try {
        await _halt();
        await _runFuture?.timeout(const Duration(seconds: 2));
      } catch (_) {
      } finally {
        try {
          await _player.dispose();
        } catch (error, stack) {
          AppLog.error('tts', 'cloud player dispose failed', error, stack);
        }
      }
    }());
  }
}
