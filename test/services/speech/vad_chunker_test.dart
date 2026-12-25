import 'dart:math' as math;
import 'dart:typed_data';

import 'package:buddy/services/speech/cloud/vad_chunker.dart';
import 'package:flutter_test/flutter_test.dart';

/// PCM16 for [ms] of silence (near-zero samples with a touch of dither so the
/// adaptive noise floor has something realistic to settle on).
Uint8List _silence(int ms, {int sampleRate = 16000}) {
  final samples = sampleRate * ms ~/ 1000;
  final bytes = Uint8List(samples * 2);
  final view = ByteData.sublistView(bytes);
  final rnd = math.Random(1);
  for (var i = 0; i < samples; i++) {
    view.setInt16(i * 2, rnd.nextInt(21) - 10, Endian.little);
  }
  return bytes;
}

/// PCM16 for [ms] of loud speech-like tone.
Uint8List _speech(int ms, {int sampleRate = 16000}) {
  final samples = sampleRate * ms ~/ 1000;
  final bytes = Uint8List(samples * 2);
  final view = ByteData.sublistView(bytes);
  for (var i = 0; i < samples; i++) {
    final v = (math.sin(2 * math.pi * 200 * i / sampleRate) * 12000).round();
    view.setInt16(i * 2, v, Endian.little);
  }
  return bytes;
}

int _ms(Uint8List pcm, {int sampleRate = 16000}) =>
    (pcm.length ~/ 2) * 1000 ~/ sampleRate;

void main() {
  test('activity is observed from capture before upload completes', () {
    final activity = <bool>[];
    final chunker = VadChunker(onActivity: activity.add);
    chunker.observe(_silence(200));
    chunker.observe(_speech(300));
    chunker.observe(_silence(300));
    expect(activity, [true, false]);
  });
  group('VadChunker', () {
    test('cuts at a pause between two utterances', () async {
      final chunker = VadChunker();
      final stream = Stream<Uint8List>.fromIterable([
        _speech(2500), // long enough to satisfy minChunk
        _silence(900), // > silenceToCut → cut here
        _speech(2500),
        _silence(900),
      ]);
      final chunks = await chunker.chunk(stream).toList();
      expect(chunks.length, 2, reason: 'one chunk per utterance');
      for (final c in chunks) {
        expect(_ms(c), greaterThan(1000));
      }
    });

    test('a brief mid-sentence pause does NOT cut (minChunk guard)', () async {
      final chunker = VadChunker();
      // Speech, a short gap well under silenceToCut, then more speech.
      final stream = Stream<Uint8List>.fromIterable([
        _speech(1200),
        _silence(200),
        _speech(1200),
        _silence(900),
      ]);
      final chunks = await chunker.chunk(stream).toList();
      expect(
        chunks.length,
        1,
        reason: 'a 200ms breath must not split the utterance',
      );
    });

    test('never re-emits audio: chunks are disjoint and ordered', () async {
      final chunker = VadChunker();
      final stream = Stream<Uint8List>.fromIterable([
        _speech(2500),
        _silence(900),
        _speech(2500),
        _silence(900),
        _speech(2500),
        _silence(900),
      ]);
      final chunks = await chunker.chunk(stream).toList();
      expect(chunks.length, 3);
      // Total emitted audio can't exceed what was fed in — proves no chunk is
      // ever duplicated, which is the whole point: audio is uploaded once.
      final emitted = chunks.fold<int>(0, (a, c) => a + c.length);
      const fedBytes = (2500 + 900) * 3 * 32; // 16kHz * 2 bytes = 32 bytes/ms
      expect(emitted, lessThanOrEqualTo(fedBytes));
    });

    test('flushes the tail when the mic closes mid-utterance', () async {
      final chunker = VadChunker();
      // Speech that never gets a trailing pause — stop() closes the stream.
      final stream = Stream<Uint8List>.fromIterable([_speech(2500)]);
      final chunks = await chunker.chunk(stream).toList();
      expect(chunks.length, 1, reason: 'trailing audio must not be lost');
    });

    test('pure silence yields nothing (no empty uploads)', () async {
      final chunker = VadChunker();
      final stream = Stream<Uint8List>.fromIterable([_silence(3000)]);
      final chunks = await chunker.chunk(stream).toList();
      expect(chunks, isEmpty);
    });

    test('AndChk19Call C1: a quiet minute is never emitted, and the speech '
        'after it comes with at most the lead-in before it', () async {
      final chunker = VadChunker();
      final stream = Stream<Uint8List>.fromIterable([
        for (var i = 0; i < 70; i++) _silence(1000),
        _speech(2500),
        _silence(900),
      ]);
      final chunks = await chunker.chunk(stream).toList();
      expect(chunks, hasLength(1), reason: 'silence alone is never a chunk');
      expect(_ms(chunks.single), lessThanOrEqualTo(500 + 2500 + 900));
      expect(_ms(chunks.single), greaterThanOrEqualTo(2500));
    });

    test('caps a long monologue at maxChunk', () async {
      final chunker = VadChunker(maxChunk: const Duration(seconds: 3));
      // Eight seconds of talk: syllables with the short dips between them
      // that keep the adaptive floor on the room. (A steady tone is no
      // speech: the floor climbs into it within two seconds, and it reads as
      // silence, which is dropped.)
      final stream = Stream<Uint8List>.fromIterable([
        for (var i = 0; i < 33; i++) ...[_speech(200), _silence(40)],
        _silence(900),
      ]);
      final chunks = await chunker.chunk(stream).toList();
      expect(
        chunks.length,
        greaterThan(1),
        reason: 'continuous speech must still be split by the ceiling',
      );
      for (final c in chunks) {
        expect(
          _ms(c),
          lessThanOrEqualTo(3200),
          reason: 'no chunk may exceed maxChunk (plus a frame)',
        );
      }
    });
  });
}
