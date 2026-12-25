import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:record/record.dart';

import 'audio_source.dart';

/// Microphone PCM source backed by the `record` package, for STT backends that
/// don't own the mic (sherpa/whisper/cloud). Streams 16-bit little-endian PCM
/// mono at the requested sample rate (16 kHz by default — what sherpa STT
/// expects). Native STT (if any) sets `capturesOwnAudio=true` and ignores this.
class RecordAudioSource implements AudioSource {
  RecordAudioSource({
    Future<Stream<Uint8List>> Function(RecordConfig config)? startStream,
    @visibleForTesting AudioRecorder? recorder,
    this.fallbackStream,
    this.startProcess,
    this.onFallbackProcess,
    bool? isLinux,
    this.onDeviceReady,
  }) : _startStream = startStream,
       _recorder = recorder ?? (startStream == null ? AudioRecorder() : null),
       _isLinux = isLinux ?? Platform.isLinux;

  /// Fires the instant the device (primary or fallback) is actually open —
  /// before any audio byte flows. Silence is valid audio, so "device
  /// ready" and "first byte arrived" are deliberately different moments:
  /// a caller that needs to know capture genuinely started (not just that
  /// a lazy `Stream` object was constructed) waits on this, not on data.
  /// Never fires if both the primary device and the fallback fail to open.
  final void Function()? onDeviceReady;

  final AudioRecorder? _recorder;
  final Future<Stream<Uint8List>> Function(RecordConfig config)? _startStream;
  final Future<Stream<Uint8List>> Function(int sampleRate)? fallbackStream;
  final Future<Process> Function(String, List<String>)? startProcess;
  final void Function(Process process)? onFallbackProcess;

  /// Whether the Linux subprocess fallback (`pw-record`) — and its
  /// remediation message on failure — applies to this host. Defaults to the
  /// real platform; overridable so tests can exercise the non-Linux path
  /// without needing a Linux host to prove the Linux one and vice versa.
  final bool _isLinux;
  Future<void> Function()? _stopFallback;

  /// Whether capture is paused. The `record` recorder stalls its own stream
  /// on [pause]/[resume], except on Linux, and a raw subprocess stdout stream
  /// (the `pw-record` fallback, or a test's injected [fallbackStream]) keeps
  /// producing bytes regardless — those bytes must be dropped in real time
  /// (never buffered for later replay) while this flag is set, so paused
  /// audio never reaches the STT backend.
  bool _paused = false;
  int _captureGeneration = 0;

  /// Whether Buddy paused `record`'s recorder: a pause it makes on its own
  /// means the input was lost (REG-311).
  bool _recorderPaused = false;

  /// Ends the current take with [AudioSourceUnavailable], while one is
  /// watched for a lost input.
  void Function(Object cause)? _loseInput;

  @override
  Stream<Uint8List> start({int sampleRate = 16000}) async* {
    final generation = ++_captureGeneration;
    _paused = false;
    _recorderPaused = false;
    final config = RecordConfig(
      encoder: AudioEncoder.pcm16bits,
      sampleRate: sampleRate,
      numChannels: 1,
      // A lost input (a headset unplugged, Bluetooth buds gone) moves
      // capture to the system's default one. record 7.2's default pauses the
      // take, and the stream would just stop (REG-311); with no input left,
      // record still pauses, which [_watchInput] ends with an error.
      audioRouteChange: AudioRouteChangeMode.follow,
      // Dictation wants the raw signal: echo cancellation and noise
      // suppression stay at record's default, off.
      // iOS: `record` owns the shared AVAudioSession. Its default category is
      // `.playAndRecord`, but without `mixWithOthers` the session is taken
      // exclusively and torn down on stop() — which silenced our TTS playback
      // (the audio player doesn't manage the session itself, so the
      // record→play handoff left no active playback route). `mixWithOthers`
      // keeps the session shareable so playback can go through it, and
      // `defaultToSpeaker` routes to the loudspeaker (not the earpiece).
      iosConfig: const IosRecordConfig(
        categoryOptions: [
          IosAudioCategoryOption.defaultToSpeaker,
          IosAudioCategoryOption.allowBluetooth,
          IosAudioCategoryOption.allowBluetoothA2DP,
          IosAudioCategoryOption.mixWithOthers,
        ],
      ),
    );
    late final Stream<Uint8List> stream;
    AudioRecorder? watched;
    try {
      if (_startStream case final start?) {
        stream = await start(config);
      } else {
        stream = await _recorder!.startStream(config);
        watched = _recorder;
      }
    } catch (e) {
      if (generation != _captureGeneration) return;
      try {
        final fallback =
            await (fallbackStream?.call(sampleRate) ??
                (_isLinux
                    ? _startLinuxFallback(sampleRate, generation)
                    : Future<Stream<Uint8List>>.error(e)));
        // Gate the fallback path here, uniformly, whether it is a real
        // subprocess (`_startLinuxFallback`) or an injected [fallbackStream]
        // (tests): the fallback producer has no pause primitive of its own,
        // so paused chunks are dropped on our side of the pipe instead of
        // being forwarded — and never buffered for a later "catch-up" replay
        // on resume.
        stream = _gateFallback(fallback);
      } catch (fallbackError) {
        throw AudioSourceUnavailable(
          _isLinux
              ? 'Microphone capture is unavailable. On Linux, install '
                    'PipeWire tools (`pw-record`) or PulseAudio tools '
                    '(`parecord`) and restart Buddy.'
              : 'Microphone capture is unavailable: $fallbackError',
          fallbackError,
        );
      }
    }
    // A device acquisition can finish after stop; retire it before publishing
    // readiness or forwarding PCM, rather than resurrecting the microphone.
    if (generation != _captureGeneration) {
      await stream.listen((_) {}).cancel();
      return;
    }
    onDeviceReady?.call();
    final gated = stream.where((_) => !_paused);
    yield* watched == null ? gated : _watchInput(gated, watched, generation);
  }

  /// [pcm], ended with [AudioSourceUnavailable] when `record` pauses or ends
  /// the take on its own: following the default input, it pauses only when
  /// none is left, and a take paused that way would otherwise just stop
  /// sending audio, with no error, while Buddy shows it listening (REG-311).
  /// A take record ends on its own (an error, an interruption) ends its
  /// stream with no [stop] from Buddy, which ends it with the error too. A
  /// pause Buddy asked for is no loss, nor a pause reported late, once the
  /// recorder records again.
  Stream<Uint8List> _watchInput(
    Stream<Uint8List> pcm,
    AudioRecorder recorder,
    int generation,
  ) {
    final out = StreamController<Uint8List>();
    StreamSubscription<Uint8List>? audio;
    StreamSubscription<RecordState>? states;
    Future<void> cancel() async {
      await states?.cancel();
      await audio?.cancel();
    }

    void lose(Object cause) {
      if (generation != _captureGeneration || out.isClosed) return;
      out.addError(
        AudioSourceUnavailable(
          'Microphone capture is unavailable: the microphone was lost '
          '($cause).',
          cause,
        ),
      );
      unawaited(out.close());
      unawaited(cancel());
    }

    Future<void> paused() async {
      if (_recorderPaused || !await recorder.isPaused()) return;
      if (!_recorderPaused) lose(RecordState.pause);
    }

    out
      ..onListen = () {
        _loseInput = lose;
        states = recorder.onStateChanged().listen((state) {
          if (state == RecordState.pause) unawaited(paused());
        });
        audio = pcm.listen(
          out.add,
          onError: out.addError,
          onDone: () {
            lose(RecordState.stop);
            if (!out.isClosed) unawaited(out.close());
            unawaited(states?.cancel());
          },
        );
      }
      ..onPause = (() => audio?.pause())
      ..onResume = (() => audio?.resume())
      ..onCancel = () {
        if (identical(_loseInput, lose)) _loseInput = null;
        return cancel();
      };
    return out.stream;
  }

  /// Drops chunks from a capture stream while [_paused] is
  /// set, in real time. `.where` re-evaluates the predicate per event and
  /// never queues skipped events, so there is no buffer to accidentally
  /// replay once [resume] flips the flag back.
  Stream<Uint8List> _gateFallback(Stream<Uint8List> source) =>
      source.where((_) => !_paused);

  @override
  Future<void> stop() async {
    ++_captureGeneration;
    _paused = false;
    _recorderPaused = false;
    await _stopFallback?.call();
    await _recorder?.stop();
  }

  @override
  Future<void> pause() async {
    // Gate the fallback stream too: unlike `record`'s own pause, a raw
    // subprocess (pw-record) keeps writing to stdout even while "paused" —
    // there is nothing to pause on the process itself, so the dropping has
    // to happen on our side of the pipe.
    _paused = true;
    // On Linux `record` pauses parecord with SIGSTOP, and the sound server
    // keeps what the microphone hears meanwhile (up to 4 MiB, about two
    // minutes) for parecord to write out on SIGCONT, after the gate opened
    // (SPEECH-49). So parecord keeps reading and the gate drops it, as for
    // the fallback.
    if (_isLinux) return;
    if (await _recorder?.isRecording() ?? false) {
      _recorderPaused = true;
      await _recorder!.pause();
    }
  }

  @override
  Future<void> resume() async {
    _paused = false;
    if (await _recorder?.isPaused() ?? false) {
      try {
        await _recorder!.resume();
      } on RecordResumeNoDeviceException catch (e) {
        // The input went while Buddy held the take paused, and none is left.
        _loseInput?.call(e);
      }
    }
    _recorderPaused = false;
  }

  /// Checks the microphone permission without presenting an OS prompt.
  @override
  Future<bool> hasPermission() =>
      _recorder?.hasPermission(request: false) ?? Future.value(true);

  /// record's `hasPermission()` requests the permission if not yet granted.
  @override
  Future<bool> requestPermission() =>
      _recorder?.hasPermission() ?? Future.value(true);

  void dispose() {
    ++_captureGeneration;
    unawaited(_stopFallback?.call());
    unawaited(_recorder?.dispose());
  }

  Future<Stream<Uint8List>> _startLinuxFallback(
    int sampleRate,
    int generation,
  ) async {
    final args = pipeWireArguments(sampleRate);
    final process = await (startProcess ?? Process.start)('pw-record', args);
    onFallbackProcess?.call(process);
    final controller = StreamController<Uint8List>();
    final stderr = StringBuffer();
    var stopped = false;
    final stderrSub = process.stderr
        .transform(utf8.decoder)
        .listen(stderr.write);
    final stdoutSub = process.stdout.listen(
      (chunk) => controller.add(
        chunk is Uint8List ? chunk : Uint8List.fromList(chunk),
      ),
      onError: controller.addError,
    );
    Future<void>? stopping;
    Future<void> stopProcess() => stopping ??= () async {
      stopped = true;
      process.kill();
      if (identical(_stopFallback, stopProcess)) _stopFallback = null;
      await stdoutSub.cancel();
      await stderrSub.cancel();
      if (!controller.isClosed) unawaited(controller.close());
    }();
    controller.onCancel = stopProcess;
    // A late acquisition owns only its own pipes, never the replacement's.
    if (generation != _captureGeneration) {
      await stopProcess();
      return const Stream.empty();
    }
    _stopFallback = stopProcess;
    unawaited(
      process.exitCode.then((code) async {
        await stdoutSub.cancel();
        await stderrSub.cancel();
        if (identical(_stopFallback, stopProcess)) _stopFallback = null;
        if (code != 0 && !stopped && !controller.isClosed) {
          controller.addError(
            AudioSourceUnavailable(
              'PipeWire microphone capture failed${stderr.isEmpty ? '' : ': ${stderr.toString().trim()}'}',
            ),
          );
        }
        if (!controller.isClosed) await controller.close();
      }),
    );
    return controller.stream;
  }
}

List<String> pipeWireArguments(int sampleRate) => [
  '--rate=$sampleRate',
  '--channels=1',
  '--format=s16',
  '--latency=100ms',
  '-',
];
