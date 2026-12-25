import 'dart:typed_data';

/// A picture as Windows hands it to Buddy's clipboard reader (pasteboard's
/// CreateBMPFile): a BITMAPFILEHEADER, a 40-byte BITMAPINFOHEADER, 32 bits
/// per pixel, BI_RGB, bottom-up rows, the fourth byte of each pixel 0 (GDI
/// writes no alpha). White, with a black bar across its middle.
Uint8List windowsClipboardBmp(int width, int height) {
  final stride = ((width * 32 + 31) & ~31) ~/ 8;
  final imageSize = stride * height;
  final b = BytesBuilder();
  void u16(int v) => b.add([v & 0xff, (v >> 8) & 0xff]);
  void u32(int v) =>
      b.add([v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff, (v >> 24) & 0xff]);
  // BITMAPFILEHEADER
  u16(0x4d42);
  u32(14 + 40 + imageSize);
  u16(0);
  u16(0);
  u32(14 + 40);
  // BITMAPINFOHEADER
  u32(40);
  u32(width);
  u32(height);
  u16(1);
  u16(32);
  u32(0);
  u32(imageSize);
  u32(0);
  u32(0);
  u32(0);
  u32(0);
  final pixels = Uint8List(imageSize);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final i = y * stride + x * 4;
      final ink =
          y > height * 0.4 &&
          y < height * 0.6 &&
          x > width * 0.2 &&
          x < width * 0.8;
      final v = ink ? 0 : 255;
      pixels[i] = v;
      pixels[i + 1] = v;
      pixels[i + 2] = v;
    }
  }
  b.add(pixels);
  return b.toBytes();
}

/// Whether [bytes] start as a PNG does.
bool isPng(List<int> bytes) =>
    bytes.length >= 8 &&
    bytes[0] == 0x89 &&
    bytes[1] == 0x50 &&
    bytes[2] == 0x4e &&
    bytes[3] == 0x47;
