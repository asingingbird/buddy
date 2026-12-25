import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

/// Splits a continuous 16 kHz mono PCM16 mic stream into utterance-sized chunks
/// at pauses in speech, so a BATCH cloud recognizer can transcribe as the user
/// talks instead of only after they stop.
///
/// Without this, a batch recognizer would upload only when capture ends, with
/// no feedback while the user talks. Batch adapters retain up to ten minutes.
/// Cutting at natural gaps makes it feel real-time while keeping each request
/// large enough to transcribe well.
///
/// Speech/silence is decided by frame energy (RMS) against an ADAPTIVE noise
/// floor rather than a fixed threshold: absolute levels vary hugely across mics
/// and rooms, so a hard-coded cutoff either never triggers or triggers
/// constantly. The floor tracks the quietest recent frames, and speech must
/// exceed it by a margin.
///
/// Deliberately not the bundled Silero VAD: that would need an onnx session per
/// dictation, and the decision here is only "is there a gap", which energy
/// answers well enough. The precise model stays where it earns its cost — the
/// on-device recognizer's own endpointing.
class VadChunker {
  VadChunker({
    this.sampleRate = 16000,
    this.frameMs = 20,
    this.silenceToCut = const Duration(milliseconds: 700),
    this.minChunk = const Duration(seconds: 2),
    this.maxChunk = const Duration(seconds: 30),
    this.leadIn = const Duration(milliseconds: 500),
    this.onActivity,
  });

  final int sampleRate;
  final int frameMs;
  final void Function(bool speaking)? onActivity;
  final _activityCarry = BytesBuilder();
  double _activityFloor = 500;
  bool _activitySpeaking = false;

  void observe(Uint8List data) {
    _activityCarry.add(data);
    final buffer = _activityCarry.takeBytes();
    var offset = 0;
    while (buffer.length - offset >= _bytesPerFrame) {
      final energy = _rms(
        Uint8List.sublistView(buffer, offset, offset + _bytesPerFrame),
      );
      offset += _bytesPerFrame;
      _activityFloor = energy < _activityFloor
          ? _activityFloor * 0.9 + energy * 0.1
          : _activityFloor * 0.995 + energy * 0.005;
      final speaking = energy > _activityFloor * 2.5 + 120;
      if (speaking != _activitySpeaking) {
        _activitySpeaking = speaking;
        onActivity?.call(speaking);
      }
    }
    if (offset < buffer.length) {
      _activityCarry.add(Uint8List.sublistView(buffer, offset));
    }
  }

  /// How long speech must stay below the floor before the chunk is cut. Long
  /// enough not to fire between words, short enough to feel responsive.
  final Duration silenceToCut;

  /// A gap is only honoured once the chunk holds at least this much audio. Each
  /// chunk is a separate paid request AND short clips transcribe worse (less
  /// context), so a hesitant speaker shouldn't produce a burst of tiny uploads.
  final Duration minChunk;

  /// Hard ceiling — cut even mid-speech so one long monologue can't grow into a
  /// single unbounded upload.
  final Duration maxChunk;

  /// Audio kept from before the first speech of a chunk, so a soft onset the
  /// energy test misses is still uploaded. Older silence is dropped: a chunk
  /// is cut only after speech (CALL-36 line 4).
  final Duration leadIn;

  int get _bytesPerFrame => (sampleRate * frameMs ~/ 1000) * 2;
  int get _minChunkBytes => _durationToBytes(minChunk);
  int get _maxChunkBytes => _durationToBytes(maxChunk);
  int get _leadInBytes => _durationToBytes(leadIn);
  int get _silenceFramesToCut => silenceToCut.inMilliseconds ~/ frameMs;

  int _durationToBytes(Duration d) =>
      (sampleRate * d.inMilliseconds ~/ 1000) * 2;

  /// Emits each chunk's PCM as soon as its trailing pause is detected, then any
  /// remaining audio when [pcm] closes (the user stopped talking).
  ///
  /// Every chunk holds speech: silence before it is dropped but for [leadIn],
  /// so a quiet stretch of any length is neither uploaded nor emitted.
  ///
  /// Chunks contain ONLY their own audio — nothing is ever re-emitted, so the
  /// caller never re-uploads audio it has already transcribed.
  Stream<Uint8List> chunk(Stream<Uint8List> pcm) async* {
    final pending = BytesBuilder();
    final carry = BytesBuilder(); // partial frame across chunk boundaries
    var silentFrames = 0;
    var sawSpeech = false;
    // Adaptive floor, seeded high so the first frames don't all read as speech.
    var noiseFloor = 500.0;

    await for (final data in pcm) {
      carry.add(data);
      var buffer = carry.takeBytes();
      var offset = 0;
      while (buffer.length - offset >= _bytesPerFrame) {
        final frame = Uint8List.sublistView(
          buffer,
          offset,
          offset + _bytesPerFrame,
        );
        offset += _bytesPerFrame;
        pending.add(frame);

        final energy = _rms(frame);
        // Track the floor downward quickly and upward slowly, so it settles on
        // room noise rather than drifting up into speech.
        noiseFloor = energy < noiseFloor
            ? noiseFloor * 0.9 + energy * 0.1
            : noiseFloor * 0.995 + energy * 0.005;
        final isSpeech = energy > noiseFloor * 2.5 + 120;

        if (isSpeech) {
          sawSpeech = true;
          silentFrames = 0;
        } else if (sawSpeech) {
          silentFrames++;
        } else if (pending.length >= 2 * _leadInBytes) {
          // No speech yet: keep only the lead-in. Silence is never uploaded
          // (a paid request, and Whisper can invent a line from it), and a
          // quiet learner's minute doesn't fill the caller's audio cap.
          final silence = pending.takeBytes();
          pending.add(
            Uint8List.sublistView(silence, silence.length - _leadInBytes),
          );
        }

        final long = sawSpeech && pending.length >= _maxChunkBytes;
        final gap =
            sawSpeech &&
            silentFrames >= _silenceFramesToCut &&
            pending.length >= _minChunkBytes;
        if (gap || long) {
          yield pending.takeBytes();
          silentFrames = 0;
          sawSpeech = false;
        }
      }
      if (offset < buffer.length) {
        carry.add(Uint8List.sublistView(buffer, offset));
      }
    }
    // Flush the tail: whatever was captured after the last cut.
    final tail = pending.takeBytes();
    if (tail.isNotEmpty && sawSpeech) yield tail;
  }

  /// Root-mean-square amplitude of a little-endian PCM16 frame.
  @visibleForTesting
  static double rms(Uint8List frame) => _rms(frame);

  static double _rms(Uint8List frame) {
    final view = ByteData.sublistView(frame);
    var sum = 0.0;
    final samples = frame.length ~/ 2;
    if (samples == 0) return 0;
    for (var i = 0; i < samples; i++) {
      final s = view.getInt16(i * 2, Endian.little);
      sum += s * s;
    }
    // The exact root: a fixed-step Newton's method read loud speech as up to
    // 3.5 times its level (SPEECH-38 line 5).
    return math.sqrt(sum / samples);
  }
}
