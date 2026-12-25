import 'dart:typed_data';

/// Wraps 16 kHz mono 16-bit LE PCM samples in a minimal WAV header.
Uint8List wavFromPcm16(Uint8List pcm, {int sampleRate = 16000}) {
  final byteRate = sampleRate * 2;
  final dataSize = pcm.length;
  final fileSize = 36 + dataSize;
  final b = BytesBuilder(copy: false);
  b.add(const [0x52, 0x49, 0x46, 0x46]); // "RIFF"
  b.add([
    fileSize & 0xFF,
    (fileSize >> 8) & 0xFF,
    (fileSize >> 16) & 0xFF,
    (fileSize >> 24) & 0xFF,
  ]);
  b.add(const [0x57, 0x41, 0x56, 0x45]); // "WAVE"
  b.add(const [0x66, 0x6D, 0x74, 0x20]); // "fmt "
  b.add(const [16, 0, 0, 0]); // chunk size: 16
  b.add(const [1, 0]); // audio format: 1 (PCM)
  b.add(const [1, 0]); // num channels: 1 (mono)
  b.add([
    sampleRate & 0xFF,
    (sampleRate >> 8) & 0xFF,
    (sampleRate >> 16) & 0xFF,
    (sampleRate >> 24) & 0xFF,
  ]);
  b.add([
    byteRate & 0xFF,
    (byteRate >> 8) & 0xFF,
    (byteRate >> 16) & 0xFF,
    (byteRate >> 24) & 0xFF,
  ]);
  b.add(const [2, 0]); // block align: 2
  b.add(const [16, 0]); // bits per sample: 16
  b.add(const [0x64, 0x61, 0x74, 0x61]); // "data"
  b.add([
    dataSize & 0xFF,
    (dataSize >> 8) & 0xFF,
    (dataSize >> 16) & 0xFF,
    (dataSize >> 24) & 0xFF,
  ]);
  b.add(pcm);
  return b.toBytes();
}
