import 'dart:typed_data';

import 'package:buddy/services/speech/cloud/pcm_wav.dart';
import 'package:buddy/services/speech/cloud/wav_sanitize.dart';
import 'package:flutter_test/flutter_test.dart';

/// Little-endian 16-bit PCM that never looks like a chunk id.
Uint8List _pcm(int samples) {
  final pcm = Uint8List(samples * 2);
  final view = ByteData.sublistView(pcm);
  for (var i = 0; i < samples; i++) {
    view.setInt16(i * 2, (i * 37 % 2000) - 1000, Endian.little);
  }
  return pcm;
}

/// A RIFF chunk: fourcc, little-endian size, payload, pad byte when odd.
Uint8List _chunk(String id, int payloadLength) {
  final out = BytesBuilder()
    ..add(id.codeUnits)
    ..add(
      Uint8List(4)
        ..buffer.asByteData().setUint32(0, payloadLength, Endian.little),
    )
    ..add(List<int>.generate(payloadLength, (i) => (i * 7 + 3) & 0xff));
  if (payloadLength.isOdd) out.addByte(0);
  return out.toBytes();
}

int _u32(Uint8List bytes, int offset) =>
    ByteData.sublistView(bytes).getUint32(offset, Endian.little);

/// [wav] with [extra] appended and the RIFF size (and, when [countInData],
/// the data size) grown to cover it.
Uint8List _append(Uint8List wav, Uint8List extra, {required bool countInData}) {
  final out = Uint8List.fromList([...wav, ...extra]);
  final view = ByteData.sublistView(out)
    ..setUint32(4, out.length - 8, Endian.little);
  if (countInData) {
    view.setUint32(40, _u32(wav, 40) + extra.length, Endian.little);
  }
  return out;
}

void main() {
  final pcm = _pcm(2400);
  final clean = encodeWavFromPcm16(pcm, 24000);

  test('a valid WAV is returned unchanged', () {
    expect(identical(sanitizeWavBytes(clean), clean), isTrue);
  });

  test('bytes that are not RIFF/WAVE are returned unchanged', () {
    final bytes = Uint8List.fromList([1, 2, 3, 4]);
    expect(identical(sanitizeWavBytes(bytes), bytes), isTrue);
  });

  test('a trailing LIST chunk after a correctly sized data chunk stays', () {
    final withList = _append(clean, _chunk('LIST', 26), countInData: false);
    expect(identical(sanitizeWavBytes(withList), withList), isTrue);
  });

  test('a C2PA chunk counted in the data size is cut off exactly', () {
    // The coordinator's proxy shape: valid header + PCM + C2PA, with the data
    // chunk's size covering the C2PA bytes too (an odd size, so padded).
    final broken = _append(clean, _chunk('C2PA', 7655), countInData: true);
    final fixed = sanitizeWavBytes(broken);
    expect(fixed, clean);
    expect(_u32(fixed, 4), fixed.length - 8);
    expect(_u32(fixed, 40), pcm.length);
  });

  test('a run of chunks counted in the data size is cut at the first', () {
    final extra = Uint8List.fromList([
      ..._chunk('LIST', 26),
      ..._chunk('C2PA', 100),
    ]);
    final fixed = sanitizeWavBytes(_append(clean, extra, countInData: true));
    expect(fixed, clean);
  });

  test('chunks after the cut data survive the repair', () {
    final inData = _append(clean, _chunk('C2PA', 64), countInData: true);
    final trailing = _chunk('LIST', 10);
    final fixed = sanitizeWavBytes(
      _append(inData, trailing, countInData: false),
    );
    expect(fixed, _append(clean, trailing, countInData: false));
  });

  test('a complete WAV wrapped as the data of another is unwrapped', () {
    // The observed LiteLLM shape: Gemini's own WAV (audio, then a C2PA chunk
    // after a correctly sized data chunk) wrapped whole as "PCM" in a second
    // header, so a player renders the inner header and C2PA as noise.
    final inner = _append(clean, _chunk('C2PA', 7655), countInData: false);
    final wrapped = encodeWavFromPcm16(inner, 24000);
    final fixed = sanitizeWavBytes(wrapped);
    expect(fixed, inner);
    expect(_u32(fixed, 40), pcm.length);
  });

  test('a data size that runs past the end of the file is clamped', () {
    final overrun = Uint8List.fromList(clean);
    ByteData.sublistView(
      overrun,
    ).setUint32(40, pcm.length + 5000, Endian.little);
    final fixed = sanitizeWavBytes(overrun);
    expect(fixed, clean);
  });

  test('a clamped data size keeps whole sample frames', () {
    final overrun = Uint8List.fromList([...clean, 0x11]);
    ByteData.sublistView(overrun)
      ..setUint32(4, overrun.length - 8, Endian.little)
      ..setUint32(40, 0xffffffff, Endian.little);
    final fixed = sanitizeWavBytes(overrun);
    expect(_u32(fixed, 40), pcm.length);
    expect(fixed.sublist(44, 44 + pcm.length), pcm);
  });

  test('crafted fake metadata chains are rejected in bounded time', () {
    // Crafted data: back-to-back zero-size JUNK chunks that stop 6 bytes
    // short of the end, so no chain tiles — the walk-every-chain search took
    // 40 s for 10 s of such data on the main isolate.
    for (final seconds in [20, 60]) {
      final data = Uint8List(24000 * 2 * seconds);
      for (var o = 0; o + 8 <= data.length - 6; o += 8) {
        data.setRange(o, o + 4, 'JUNK'.codeUnits);
      }
      data.fillRange(data.length - 6, data.length, 1);
      final wav = encodeWavFromPcm16(data, 24000);
      final watch = Stopwatch()..start();
      final out = sanitizeWavBytes(wav);
      watch.stop();
      expect(identical(out, wav), isTrue);
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
    }
  });

  test('a chain of metadata chunks counted in a long data chunk is cut', () {
    final long = _pcm(24000 * 30);
    final extra = Uint8List.fromList([
      for (var i = 0; i < 500; i++) ..._chunk('JUNK', 0),
      ..._chunk('C2PA', 7655),
    ]);
    final wav = encodeWavFromPcm16(long, 24000);
    final watch = Stopwatch()..start();
    final fixed = sanitizeWavBytes(_append(wav, extra, countInData: true));
    watch.stop();
    expect(fixed, wav);
    expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
  });

  test('PCM ending in a perfect fake chunk of an unknown id is kept', () {
    // Valid file: correct sizes; its samples happen to read "abcd" + a size
    // that runs exactly to the end of the data. Only metadata ids are cut.
    final samples = Uint8List(20000);
    samples.setRange(1000, 1004, 'abcd'.codeUnits);
    ByteData.sublistView(samples).setUint32(1004, 20000 - 1008, Endian.little);
    final wav = encodeWavFromPcm16(samples, 24000);
    expect(identical(sanitizeWavBytes(wav), wav), isTrue);
  });

  test('WAVs nested past the limit are left unchanged', () {
    final inner = _append(clean, _chunk('C2PA', 7655), countInData: false);
    final twice = encodeWavFromPcm16(encodeWavFromPcm16(inner, 24000), 24000);
    expect(sanitizeWavBytes(twice), inner);
    final thrice = encodeWavFromPcm16(twice, 24000);
    expect(identical(sanitizeWavBytes(thrice), thrice), isTrue);
    // Left nested, but a size past the end of a cut-short file is still
    // clamped: no returned file claims bytes it does not have.
    final truncated = Uint8List.sublistView(thrice, 0, thrice.length - 10);
    final clamped = sanitizeWavBytes(truncated);
    expect(_u32(clamped, 40), truncated.length - 44);
    expect(clamped.sublist(44), truncated.sublist(44));
  });

  test('isRiffWave recognises only RIFF....WAVE headers', () {
    expect(isRiffWave(clean), isTrue);
    expect(isRiffWave(pcm), isFalse);
    expect(isRiffWave(Uint8List.fromList('RIFF'.codeUnits)), isFalse);
  });
}
