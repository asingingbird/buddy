import 'dart:typed_data';

/// Pure-Dart PCM→WAV helpers (isolate/sandbox-safe — the native writeWave
/// failed under the macOS sandbox). Shared by the on-device sherpa TTS (Float32
/// samples) and cloud STT (already-16-bit PCM bytes buffered from the mic).

/// Encodes Float32 mono samples in [-1, 1] as a 16-bit PCM WAV byte buffer.
Uint8List encodeWavFromFloat32(Float32List samples, int sampleRate) {
  final n = samples.length;
  final pcm = Uint8List(n * 2);
  final view = pcm.buffer.asByteData();
  for (var i = 0; i < n; i++) {
    var s = samples[i];
    if (s > 1.0) s = 1.0;
    if (s < -1.0) s = -1.0;
    view.setInt16(i * 2, (s * 32767).round(), Endian.little);
  }
  return encodeWavFromPcm16(pcm, sampleRate);
}

/// Wraps already-encoded little-endian 16-bit mono PCM bytes in a WAV container.
Uint8List encodeWavFromPcm16(Uint8List pcm16, int sampleRate) {
  const bitsPerSample = 16;
  const numChannels = 1;
  final byteRate = sampleRate * numChannels * bitsPerSample ~/ 8;
  final blockAlign = numChannels * bitsPerSample ~/ 8;
  final dataSize = pcm16.length;
  final buffer = BytesBuilder();

  void writeStr(String s) => buffer.add(s.codeUnits);
  void writeU32(int v) => buffer.add(
    Uint8List(4)..buffer.asByteData().setUint32(0, v, Endian.little),
  );
  void writeU16(int v) => buffer.add(
    Uint8List(2)..buffer.asByteData().setUint16(0, v, Endian.little),
  );

  // RIFF header
  writeStr('RIFF');
  writeU32(36 + dataSize);
  writeStr('WAVE');
  // fmt chunk
  writeStr('fmt ');
  writeU32(16);
  writeU16(1); // PCM
  writeU16(numChannels);
  writeU32(sampleRate);
  writeU32(byteRate);
  writeU16(blockAlign);
  writeU16(bitsPerSample);
  // data chunk
  writeStr('data');
  writeU32(dataSize);
  buffer.add(pcm16);
  return buffer.toBytes();
}
