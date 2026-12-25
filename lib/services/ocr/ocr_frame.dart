import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:image/image.dart' as img;

import 'ocr_flatten.dart';

/// What the OCR worker reads: encoded bytes it decodes itself, or a frame the
/// platform codec already decoded.
sealed class OcrImageInput {
  const OcrImageInput();
}

/// Encoded image bytes, decoded in the worker by [decodeOcrImage]'s pure-Dart
/// path: for tools without Flutter, and whenever no frame could be made.
final class OcrEncodedImage extends OcrImageInput {
  const OcrEncodedImage(this.bytes);

  final Uint8List bytes;
}

/// A picture decoded by the platform codec: upright exactly as Flutter shows
/// it, as straight (not premultiplied) RGBA. The pure-Dart decoder took about
/// 0.55 s for a 12 MP photo (design §4.1); the codec is native.
///
/// [rgba] crosses to the worker without a copy and can be read once.
final class OcrFrame extends OcrImageInput {
  OcrFrame({
    required this.width,
    required this.height,
    required this.rgba,
    this.decodeMs = 0,
  });

  final int width;
  final int height;
  final TransferableTypedData rgba;

  /// How long decoding took, for the document's timings.
  final int decodeMs;

  /// The frame as an image for the engine, its transparency laid over a
  /// background ([ocrFlattened]); reads [rgba], so once only.
  img.Image toImage() => ocrFlattened(
    img.Image.fromBytes(
      width: width,
      height: height,
      bytes: rgba.materialize(),
      numChannels: 4,
    ),
  );
}

typedef OcrFrameDecoder = Future<OcrFrame?> Function(Uint8List bytes);

/// Frames above this many pixels (64 MB of RGBA) stay with the worker's own
/// decoder, which never holds the picture twice over on the UI isolate.
const kOcrFrameMaxPixels = 16 * 1024 * 1024;

/// Decodes [bytes] with the platform codec, or null when the codec cannot read
/// them or the picture has more than [maxPixels] pixels.
Future<OcrFrame?> decodeOcrFrame(
  Uint8List bytes, {
  int maxPixels = kOcrFrameMaxPixels,
}) async {
  final clock = Stopwatch()..start();
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? image;
  try {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    try {
      descriptor = await ui.ImageDescriptor.encoded(buffer);
    } finally {
      buffer.dispose();
    }
    if (descriptor.width * descriptor.height > maxPixels) return null;
    codec = await descriptor.instantiateCodec();
    image = (await codec.getNextFrame()).image;
    final data = await image.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    );
    if (data == null) return null;
    return OcrFrame(
      width: image.width,
      height: image.height,
      rgba: TransferableTypedData.fromList([
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      ]),
      decodeMs: clock.elapsedMilliseconds,
    );
  } catch (_) {
    return null;
  } finally {
    image?.dispose();
    codec?.dispose();
    descriptor?.dispose();
  }
}
