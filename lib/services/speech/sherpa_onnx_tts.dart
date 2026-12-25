import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:path/path.dart' as p;

import '../../core/buddy_temp_dir.dart';
import '../../core/log.dart';
import '../../domain/speech/speech.dart';
import 'cloud/pcm_wav.dart';
import 'read_aloud_focus.dart';
import 'sherpa_tts_isolate.dart';
import 'tts_backend.dart';
import 'tts_pipeline.dart';
import 'tts_script.dart';
import 'tts_segment_queue.dart';
import 'tts_segmenter.dart';

/// How many segments to synthesize AHEAD of the one currently playing. Playback
/// (seconds of audio) hides synth time, so after the first segment audio is
/// gapless; bounded so we don't synth a whole long reply up front (memory +
/// wasted work when the user hits stop).
const int _kPrefetchAhead = 2;

/// On-device American English text-to-speech: Kokoro through `sherpa_onnx`,
/// via a persistent synth isolate ([SherpaTtsSynthesizer]).
///
/// Pipeline (see docs/VOICE_CONVERSATION_PLAN.md §4):
///  1. [segmentForSpeech] parses the reply's markdown into natural speech units
///     (headings, list items, paragraph sentences; code/tables skipped).
///  2. A bounded prefetch queue synthesizes the next [_kPrefetchAhead] segments
///     while the current one plays, on the load-once persistent isolate.
///  3. Playback is in order via `audioplayers`; [TtsCompleted] is emitted after
///     the last segment finishes.
///
/// [providesWordBoundaries] is false — sherpa TTS returns raw samples with no
/// per-word timing, so read-aloud degrades to plain playback (no highlight),
/// exactly as the [TtsBackend] contract anticipates for non-native engines.
class SherpaOnnxTts implements TtsBackend {
  SherpaOnnxTts({
    required this.modelDir,
    this.speakerId = 0,
    this.speed = 1.0,
    this.numThreads = 4,
    this.provider = 'cpu',
    SherpaTtsSynthesizer? synthesizer,
  }) : _synth = synthesizer ?? SherpaTtsSynthesizer();

  /// Absolute path to the extracted model directory.
  final String modelDir;

  /// Kokoro speaker id (an American English voice).
  /// Mutable: it's a per-request `sid` in the native `generate()` call, NOT a
  /// model-load param, so the cached backend can switch voice with no reload.
  @override
  int speakerId;

  /// Playback speed multiplier (1.0 = normal). Mutable for the same reason as
  /// [speakerId] — per-request, no reload needed.
  @override
  double speed;

  @override
  void updateParameters({double? speed, int? speakerId}) {
    if (speed != null) this.speed = speed;
    if (speakerId != null) this.speakerId = speakerId;
  }

  @override
  void refreshFrom(TtsBackend other) {
    updateParameters(speed: other.speed, speakerId: other.speakerId);
  }

  /// Threads for the native ONNX runtime.
  final int numThreads;

  /// onnxruntime execution provider ('cpu' | 'coreml' | 'nnapi' | ...).
  final String provider;

  final SherpaTtsSynthesizer _synth;
  StreamController<TtsEvent>? _controller;
  bool _cancelled = false;
  final AudioPlayer _player = AudioPlayer();

  /// The current run's segment queue, so every place that flips [_cancelled]
  /// can also WAKE a `next()` already parked waiting for the next sentence.
  /// Without that wake the run only unwound via the defensive 2-second
  /// `previous?.timeout(...)` below — two seconds of silence after a
  /// tap-to-stop.
  TtsSegmentQueue? _segments;

  /// The in-flight run, so a new [speak] can wait for it to release the shared
  /// [_player] before starting (prevents overlapping runs racing the player).
  Future<void>? _runFuture;

  @override
  String get id => 'sherpa';

  @override
  String get label => 'On-device (sherpa-onnx)';

  /// sherpa TTS emits raw audio only — no word-boundary timing.
  @override
  bool get providesWordBoundaries => false;

  @override
  Future<bool> isSupported() async {
    try {
      for (final file in _packFiles) {
        if (!await file.exists()) return false;
      }
      return true;
    } catch (e, s) {
      AppLog.error('tts', 'sherpa isSupported failed', e, s);
      return false;
    }
  }

  /// The Kokoro pack files the engine loads: model, tokens and voices.
  List<File> get _packFiles => [
    for (final name in const ['model.onnx', 'tokens.txt', 'voices.bin'])
      File(p.join(modelDir, name)),
  ];

  /// sherpa TTS models are single-language; the facade tracks the human label.
  @override
  Future<List<String>> languages() async => const [];

  /// Spawns the synth isolate and loads the model and its English lexicon
  /// ahead of time so the first [speak] doesn't pay the ~330MB load.
  /// Best-effort; ignores errors (a real [speak] will surface them).
  @override
  Future<void> warmUp() async {
    try {
      final config = await _resolveModelConfig();
      if (config != null) await _synth.preload(config);
    } catch (e, s) {
      AppLog.error('tts', 'warmUp failed (non-fatal)', e, s);
    }
  }

  @override
  Stream<TtsEvent> speak(String text, {String? localeId, String? instruct}) {
    // One-shot: feed the full text as a single chunk, then close the input.
    // localeId and instruct are ignored: each sherpa model reads one language
    // and has no tone-instruction support.
    return _speakInternal(Stream.value(text));
  }

  /// Reads a STREAM of text as it arrives (read-while-streaming). Each element
  /// is appended text (already sentence-sized from the caller) — segmented,
  /// script-gated, and fed to the prefetch pipeline in order, synthesizing the
  /// next while the current plays. Playback starts after the first sentence.
  @override
  Stream<TtsEvent> speakStream(
    Stream<String> sentences, {
    String? localeId,
    String? instruct,
  }) {
    return _speakInternal(sentences);
  }

  Stream<TtsEvent> _speakInternal(Stream<String> input) {
    // One utterance at a time. Cancel any prior run and WAIT for it to unwind
    // before starting the new one — otherwise both runs race the single shared
    // AudioPlayer, interrupting each other's setFilePath() ("Loading
    // interrupted") and garbling/dropping audio.
    final previous = _runFuture;
    _controller?.close();
    _cancelled = true; // stop the old run's playback loop
    // ...and unpark it if it is waiting on the next sentence. The previous run
    // is superseded here WITHOUT its input stream being closed (a tap-to-stop
    // cancels the LLM stream, it does not end the text sink), so nothing else
    // would wake it and the await below would burn its whole 2s timeout.
    _segments?.cancel();
    final controller = StreamController<TtsEvent>();
    final requested = Stopwatch()..start();
    var cancelled = false;
    _controller = controller;
    controller.onCancel = () {
      cancelled = true;
      if (!identical(_controller, controller)) return;
      _cancelled = true;
      _segments?.cancel();
      unawaited(_stopPlayer());
    };
    _runFuture = () async {
      // Let the previous run observe _cancelled and release the player.
      await _stopPlayer();
      try {
        // Bounded: never let a wedged previous run block the new utterance
        // forever (defensive — the player.stop() above should unblock it).
        await previous?.timeout(const Duration(seconds: 2));
      } catch (_) {}
      if (!cancelled && identical(_controller, controller)) {
        _cancelled = false; // clear only for THIS (latest) run
        await _run(controller, input, requested);
      } else {
        // A newer speak() superseded us before we even started.
        if (!controller.isClosed) await controller.close();
      }
    }();
    return controller.stream;
  }

  Future<void> _run(
    StreamController<TtsEvent> controller,
    Stream<String> input,
    Stopwatch requested,
  ) async {
    // Ordered queue of speakable segments; producer appends as text arrives,
    // consumer (the pipeline) synth+plays. The queue owns the "wait for the
    // next sentence" park, and a cancel unparks it — see [TtsSegmentQueue].
    // Registered as [_segments] BEFORE any await so a cancel arriving during
    // model resolution still finds it.
    final segments = TtsSegmentQueue(
      isCancelledExternally: () => controller.isClosed || _cancelled,
    );
    _segments = segments;
    StreamSubscription<String>? sub;
    try {
      controller.add(const TtsStarted());

      final config = await _resolveModelConfig();
      if (config == null) {
        if (!controller.isClosed) {
          controller.add(const TtsError('sherpa TTS: model files missing'));
          await controller.close();
        }
        return;
      }

      var reportedSkip = false;

      // Producer: segment each incoming chunk, script-gate it, enqueue.
      sub = input.listen(
        (chunk) {
          for (final seg in segmentForSpeech(chunk, language: 'en')) {
            if (seg.trim().isEmpty) continue;
            // Reject the segment if it holds ANY rune this voice can't
            // pronounce (not just when the DOMINANT script is unsupported):
            // a mostly-English segment with a stray CJK char would otherwise
            // be read with that character silently missing.
            final bad = SupportedScripts.english.firstUnsupported(seg);
            if (bad != null) {
              if (!reportedSkip) {
                reportedSkip = true;
                // The SCRIPT travels, not a label: the notification sentence is
                // localized, so a name chosen here would be English inside it.
                if (!controller.isClosed) {
                  controller.add(TtsUnsupportedScript(bad));
                }
              }
              continue;
            }
            segments.add(seg);
          }
        },
        onDone: segments.markInputDone,
        onError: (_) => segments.markInputDone(),
      );

      final (:played, :skipped) = await _pipelinePlay(
        controller: controller,
        config: config,
        next: segments.next,
        requested: requested,
      );
      await sub.cancel();

      if (!controller.isClosed && !_cancelled) {
        controller.add(
          played
              ? TtsCompleted(skipped: skipped)
              : const TtsError('sherpa TTS produced no audio'),
        );
        await controller.close();
      }
    } on TtsPlaybackHalted {
      // Another app took the audio focus mid-clip (Android): the read ends
      // as its Stop ends it (SPEECH-57.3 A).
      if (!controller.isClosed) {
        controller.add(const TtsCancelled());
        await controller.close();
      }
    } catch (e, s) {
      AppLog.error('tts', 'sherpa speak failed', e, s);
      final cause = TtsPlaybackBrokeOff.causeOf(e);
      if (!controller.isClosed) {
        controller.add(TtsError('sherpa TTS failed: $cause', cause: cause));
        await controller.close();
      }
    } finally {
      // A read that ended early lets go of its text and of a wait for more.
      segments.cancel();
      await sub?.cancel();
      if (identical(_controller, controller)) {
        await _stopPlayer();
        if (identical(_controller, controller)) _controller = null;
      }
      if (identical(_segments, segments)) _segments = null;
    }
  }

  /// Bounded-prefetch pipeline over an ASYNC segment source (see
  /// [runBoundedPrefetch] for the first-dispatch-latency contract). [next]
  /// returns the next segment (awaiting arrival) or null when done.
  ///
  /// [played] is whether anything played (or nothing was asked for);
  /// [skipped] counts segments that made no sound, which the screen says
  /// after the read, as a cloud voice's (owner, 2026-11-30, SPEECH-56 A).
  Future<({bool played, int skipped})> _pipelinePlay({
    required StreamController<TtsEvent> controller,
    required SynthModelConfig config,
    required Future<String?> Function() next,
    required Stopwatch requested,
  }) async {
    var played = false;
    var attempted = false;
    var skipped = 0;
    await runBoundedPrefetch<String, SynthResult>(
      prefetchAhead: _kPrefetchAhead,
      next: next,
      submit: (seg) {
        attempted = true;
        return _synth.synthesize(
          seg,
          config: config,
          speakerId: speakerId,
          speed: speed,
        );
      },
      isCancelled: () => controller.isClosed || _cancelled,
      onError: (e, s) {
        if (controller.isClosed || _cancelled) return;
        skipped++;
        AppLog.error('tts', 'segment produced no audio (err=$e)', e, s);
      },
      consume: (result) async {
        if (result.spelled > 0) {
          // A count only: the words themselves are the user's text.
          AppLog.log('tts', 'segment spelled out ${result.spelled} words');
        }
        if (!result.ok) {
          // A segment with nothing pronounceable has no audio and no error:
          // nothing was lost there.
          if (result.error != null) {
            skipped++;
            AppLog.error(
              'tts',
              'segment produced no audio (err=${result.error})',
            );
          }
          return;
        }
        final sounded = await _playSamples(
          result.samples!,
          result.sampleRate,
          controller,
          requested,
        );
        // A clip that didn't play for a Stop ends the run, uncounted.
        if (!sounded && !controller.isClosed && !_cancelled) skipped++;
        played = sounded || played;
      },
    );
    return (played: played || !attempted, skipped: skipped);
  }

  /// Encodes [samples] to a temp WAV (main isolate — sandbox-safe) and plays it
  /// to completion. Skips silently on encode/playback error (keeps the run going).
  Future<bool> _playSamples(
    Float32List samples,
    int sampleRate,
    StreamController<TtsEvent> controller,
    Stopwatch requested,
  ) async {
    String? wavPath;
    var clipEnded = false;
    var started = false;
    StreamSubscription<void>? doneSub;
    try {
      final dir = (await buddyTempDir()).path;
      wavPath = p.join(
        dir,
        'sherpa_tts_${DateTime.now().microsecondsSinceEpoch}.wav',
      );
      await File(
        wavPath,
      ).writeAsBytes(encodeWavFromFloat32(samples, sampleRate));
    } catch (e, s) {
      AppLog.error('tts', 'wav write failed', e, s);
      return false;
    }
    try {
      if (controller.isClosed || _cancelled) return false;
      // Wait for THIS clip to finish before the next segment. audioplayers
      // fires onPlayerComplete when playback ends; race it against cancel/close
      // so an external stop() (e.g. leaving the Call screen) can't hang this
      // run forever (which would block the next speak() awaiting it).
      final done = Completer<void>();
      // Awaited only once the clip has started; an error before that fails
      // play() as well.
      done.future.ignore();
      doneSub = _player.onPlayerComplete.listen(
        (_) {
          if (!done.isCompleted) done.complete();
        },
        // A clip that breaks off while it plays is reported here, with no
        // completion after it: without this the read waited until Stop.
        onError: (Object error, StackTrace stack) {
          if (!done.isCompleted) done.completeError(error, stack);
        },
      );
      await _player.play(
        DeviceFileSource(wavPath),
        ctx: readAloudAudioContext(),
      );
      started = true;
      if (requested.isRunning) {
        // Debug builds only (DC-010): the request to the first clip playing.
        requested.stop();
        AppLog.logLazy(
          'tts',
          () => 'first-audio ms=${requested.elapsedMilliseconds}',
        );
      }
      if (controller.isClosed || _cancelled) return false;
      final halt = ReadAloudHaltWatch(_player);
      await Future.any<void>([
        done.future,
        Future(() async {
          while (!clipEnded && !controller.isClosed && !_cancelled) {
            await Future<void>.delayed(ReadAloudHaltWatch.tick);
            if (clipEnded || controller.isClosed || _cancelled) break;
            await halt.check();
          }
        }),
      ]);
      if (controller.isClosed || _cancelled) return false;
      if (identical(_controller, controller)) await _player.stop();
      return true;
    } on TtsPlaybackHalted {
      // Another app took the audio: the read ends as Stop ends it ([_run]).
      rethrow;
    } catch (e, s) {
      if (_cancelled) {
        AppLog.log('tts', 'playback interrupted (segment preempted)');
      } else if (started) {
        // Broke off while it played: the read ends here, with the error.
        AppLog.error('tts', 'playback broke off', e, s);
        Error.throwWithStackTrace(TtsPlaybackBrokeOff(e), s);
      } else {
        AppLog.error('tts', 'playback failed', e, s);
      }
      return false;
    } finally {
      clipEnded = true;
      await doneSub?.cancel();
      if (identical(_controller, controller) &&
          (controller.isClosed || _cancelled)) {
        await _stopPlayer();
      }
      try {
        await File(wavPath).delete();
      } catch (_) {
        /* ignore */
      }
    }
  }

  /// Resolves the Kokoro pack's files (cheap, main isolate) into the isolate
  /// load config. Returns null if any is missing.
  Future<SynthModelConfig?> _resolveModelConfig() async {
    final files = _packFiles;
    for (final file in files) {
      if (!await file.exists()) {
        AppLog.error('tts', 'missing ${p.basename(file.path)} in $modelDir');
        return null;
      }
    }
    return SynthModelConfig(
      modelPath: files[0].path,
      tokens: files[1].path,
      voices: files[2].path,
      numThreads: numThreads,
      provider: provider,
    );
  }

  // ----------------------------- Lifecycle --------------------------------

  Future<void> _stopPlayer() async {
    try {
      await _player.stop();
    } catch (error, stack) {
      AppLog.error('tts', 'player stop failed', error, stack);
    }
  }

  @override
  Future<void> stop() async {
    final c = _controller;
    if (c != null && identical(_controller, c)) _controller = null;
    _cancelled = true;
    // Unpark a run waiting on the next sentence: stop() is the tap-to-stop
    // path, and its input stream is NOT closed here.
    _segments?.cancel();
    await _stopPlayer();
    if (c != null && !c.isClosed) {
      c.add(const TtsCancelled());
      await c.close();
    }
  }

  /// Frees the player and tears down the persistent synth isolate.
  @override
  void dispose() {
    unawaited(() async {
      try {
        await stop();
        await _runFuture;
      } finally {
        try {
          await _player.dispose();
        } catch (error, stack) {
          AppLog.error('tts', 'player dispose failed', error, stack);
        }
      }
    }());
    unawaited(_synth.dispose());
  }
}
