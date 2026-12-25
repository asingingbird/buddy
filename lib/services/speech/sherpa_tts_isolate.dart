import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa_onnx;

import 'english_g2p.dart';
import 'speech_worker.dart';

/// A persistent, long-lived text-to-speech synthesis isolate that loads the
/// sherpa Kokoro engine **once** and services many synth requests over a
/// port — instead of the old per-chunk `Isolate.run`, which reloaded the
/// ~330MB model on every sentence (the single biggest read-aloud latency sink).
///
/// The engine is (re)loaded lazily: the first request loads it, and a request
/// whose [SynthModelConfig] differs from the resident one reloads it. Text is
/// phonemized here by [EnglishG2p], whose lexicon stays resident beside the
/// engine. Synthesis runs in the isolate; the raw [Float32List] samples are
/// sent back to the main isolate, which owns WAV encoding + file writes (the
/// sandbox blocks writes from `Isolate.run`).
///
/// Lifecycle: one instance per [SherpaOnnxTts]-like owner; call [dispose] to
/// tear the isolate down. Requests are FIFO; [synthesize] returns the samples
/// (or throws on synth error). Concurrent calls are queued by request id.
class SherpaTtsSynthesizer {
  SherpaTtsSynthesizer();

  late final _worker = SpeechWorker(_onWorkerMessage);
  SendPort? get _toWorker => _worker.port;
  final Completer<bool> _ready = Completer<bool>();
  bool _spawning = false;
  bool _disposed = false;

  int _nextId = 0;
  final Map<int, Completer<SynthResult>> _pending = {};

  /// Ensures the worker isolate is spawned and its command port is known.
  /// Idempotent; concurrent callers await the same [_ready] completer.
  Future<void> _ensureSpawned() async {
    if (_disposed) throw StateError('SherpaTtsSynthesizer disposed');
    if (_ready.isCompleted || _spawning) {
      if (!await _ready.future) throw StateError('synth disposed');
      return;
    }
    _spawning = true;

    try {
      await _worker.start(
        (port) => Isolate.spawn(
          _synthIsolateEntry,
          port,
          debugName: 'sherpa-tts',
          errorsAreFatal: false,
          onExit: _worker.exitPort,
          onError: _worker.errorPort,
        ),
      );
    } catch (error) {
      if (!_ready.isCompleted) _ready.complete(false);
      rethrow;
    }
    if (!_ready.isCompleted) _ready.complete(!_disposed);
    if (!await _ready.future) throw StateError('synth disposed');
  }

  void _onWorkerMessage(dynamic message) {
    if (message is SpeechWorkerFailure) {
      if (!_ready.isCompleted) _ready.complete(false);
      for (final request in _pending.entries) {
        request.value.complete(
          SynthResult(id: request.key, error: message.message),
        );
      }
      _pending.clear();
      return;
    }
    if (message is SynthResult) {
      final c = _pending.remove(message.id);
      c?.complete(message);
      return;
    }
  }

  /// Synthesizes [text] with [config] (speaker/speed), returning raw mono
  /// Float32 samples + sample rate. Reloads the engine only if [config]'s model
  /// identity differs from the resident one. Throws on synth failure.
  Future<SynthResult> synthesize(
    String text, {
    required SynthModelConfig config,
    required int speakerId,
    required double speed,
  }) async {
    await _ensureSpawned();
    final port = _toWorker;
    if (port == null) throw StateError('synth isolate not ready');
    final id = _nextId++;
    final completer = Completer<SynthResult>();
    _pending[id] = completer;
    port.send(
      _SynthRequest(
        id: id,
        config: config,
        text: text,
        speakerId: speakerId,
        speed: speed,
      ),
    );
    return completer.future;
  }

  /// Spawns the worker (if needed) and loads [config]'s engine and English
  /// lexicon WITHOUT synthesizing, so the first real [synthesize] doesn't pay
  /// the load. Idempotent; returns once both are resident (or on load error).
  Future<void> preload(SynthModelConfig config) async {
    await _ensureSpawned();
    final port = _toWorker;
    if (port == null) return;
    final id = _nextId++;
    final completer = Completer<SynthResult>();
    _pending[id] = completer;
    port.send(_PreloadRequest(id: id, config: config));
    await completer.future; // wait for the load to finish
  }

  /// Tears down the worker isolate and fails any in-flight requests.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    if (!_ready.isCompleted) _ready.complete(false);
    for (final c in _pending.values) {
      if (!c.isCompleted) {
        c.complete(const SynthResult(id: -1, error: 'synth disposed'));
      }
    }
    _pending.clear();
    await _worker.dispose();
  }
}

/// Identity + load parameters for the resident Kokoro engine. The worker
/// reloads only when [modelPath] (the effective model identity) changes;
/// [numThreads] / [provider] are load-time and treated as part of identity too.
class SynthModelConfig {
  const SynthModelConfig({
    required this.modelPath,
    required this.tokens,
    required this.voices,
    required this.numThreads,
    required this.provider,
  });

  final String modelPath;
  final String tokens;
  final String voices;
  final int numThreads;
  final String provider;

  /// Whether [other] would require reloading the engine (different model
  /// identity or load params). Text/speaker/speed are per-request, NOT here.
  bool requiresReloadFrom(SynthModelConfig? other) {
    if (other == null) return true;
    return modelPath != other.modelPath ||
        tokens != other.tokens ||
        voices != other.voices ||
        numThreads != other.numThreads ||
        provider != other.provider;
  }
}

/// A synth request sent to the worker.
class _SynthRequest {
  const _SynthRequest({
    required this.id,
    required this.config,
    required this.text,
    required this.speakerId,
    required this.speed,
  });
  final int id;
  final SynthModelConfig config;
  final String text;
  final int speakerId;
  final double speed;
}

/// Asks the worker to load [config]'s engine without synthesizing (warm-up), so
/// the first real synth is fast. Replies with an empty [SynthResult] (ok=false,
/// no samples) once the engine is resident, or an error on load failure.
class _PreloadRequest {
  const _PreloadRequest({required this.id, required this.config});
  final int id;
  final SynthModelConfig config;
}

/// The synth result sent back to the main isolate — raw samples (sendable) or
/// an error. WAV encoding happens on the main isolate.
class SynthResult {
  const SynthResult({
    required this.id,
    this.samples,
    this.sampleRate = 0,
    this.error,
    this.spelled = 0,
  });
  final int id;
  final Float32List? samples;
  final int sampleRate;
  final String? error;

  /// How many English words no rule could pronounce, so were spelled out
  /// letter by letter.
  final int spelled;

  bool get ok => error == null && (samples?.isNotEmpty ?? false);
}

/// Worker isolate entry point. Loads the sherpa engine on first request and
/// keeps it resident, reloading only on a model-identity change.
void _synthIsolateEntry(SendPort toMain) {
  sherpa_onnx.initBindings();
  final commands = ReceivePort();
  toMain.send(commands.sendPort);

  sherpa_onnx.OfflineTts? tts;
  EnglishG2p? english;
  SynthModelConfig? loaded;

  void ensureLoaded(SynthModelConfig c) {
    if (tts != null && english != null && !c.requiresReloadFrom(loaded)) {
      return;
    }
    tts?.free();
    tts = null;
    english = null;
    // No lexicon: Kokoro only ever receives phonemes from EnglishG2p.
    tts = sherpa_onnx.OfflineTts(
      sherpa_onnx.OfflineTtsConfig(
        model: sherpa_onnx.OfflineTtsModelConfig(
          kokoro: sherpa_onnx.OfflineTtsKokoroModelConfig(
            model: c.modelPath,
            voices: c.voices,
            tokens: c.tokens,
          ),
          numThreads: c.numThreads,
          provider: c.provider,
          debug: false,
        ),
      ),
    );
    english = EnglishG2p.load(File(c.modelPath).parent.path);
    loaded = c;
  }

  commands.listen((message) {
    if (message is SpeechWorkerShutdown) {
      tts?.free();
      tts = null;
      english = null;
      message.reply.send(true);
      commands.close();
      return;
    }
    if (message is _PreloadRequest) {
      try {
        ensureLoaded(message.config);
        // Engine resident; no audio. Empty result signals "loaded".
        toMain.send(SynthResult(id: message.id));
      } catch (e) {
        if (tts == null || english == null) loaded = null;
        toMain.send(SynthResult(id: message.id, error: e.toString()));
      }
      return;
    }
    if (message is! _SynthRequest) return;

    try {
      ensureLoaded(message.config);
      final phonemes = english!.phonemize(message.text);
      final spelled = phonemes.spelled.length;
      if (phonemes.chunks.isEmpty) {
        // Nothing pronounceable: not an error, just no audio.
        toMain.send(SynthResult(id: message.id, spelled: spelled));
        return;
      }
      final audio = tts!.generateWithConfig(
        text: '',
        config: sherpa_onnx.OfflineTtsGenerationConfig(
          sid: message.speakerId,
          speed: message.speed,
          phonemeCodepoints: [
            for (final chunk in phonemes.chunks) chunk.runes.toList(),
          ],
        ),
      );
      toMain.send(
        SynthResult(
          id: message.id,
          // Copy so the buffer is owned by the sent message (safe hand-off).
          samples: Float32List.fromList(audio.samples),
          sampleRate: audio.sampleRate,
          spelled: spelled,
        ),
      );
    } catch (e) {
      // A failed load leaves no resident engine; force reload next time.
      if (tts == null || english == null) loaded = null;
      toMain.send(SynthResult(id: message.id, error: e.toString()));
    }
  });
}
