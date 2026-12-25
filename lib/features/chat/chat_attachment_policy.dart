import 'dart:typed_data';

import 'package:image/image.dart' as image;

import '../../data/attachments/image_dimensions.dart';
import '../../domain/entities/provider.dart' show ModelCapabilities;
import '../../domain/llm/llm.dart';

const chatImageBytesLimit = 10 * 1024 * 1024;
const chatDocumentBytesLimit = 20 * 1024 * 1024;

bool chatAttachmentAllowed(String mime, int bytes, {required bool video}) {
  if (mime.startsWith('image/')) return bytes <= chatImageBytesLimit;
  if (mime.startsWith('video/')) return video && bytes <= chatImageBytesLimit;
  return (mime == 'application/pdf' ||
          mime.startsWith('text/') ||
          mime == 'application/json') &&
      bytes <= chatDocumentBytesLimit;
}

/// Whether a file of [mime] is a text file (.txt, .md, .csv, .json), which
/// LlmService sends as plain text, so every model reads it: document support
/// means PDFs and video.
bool chatTextAttachment(String mime) {
  final type = mime.split(';').first.trim().toLowerCase();
  return type.startsWith('text/') || type == 'application/json';
}

/// Whether an earlier turn's attachment of [mime] (`image/…` for photos) goes
/// to a model with [caps]: text files go to every model, photos need vision,
/// other files need document support, and video also needs video. Unknown
/// capabilities keep it.
bool chatModelReadsAttachment(ModelCapabilities? caps, String mime) {
  if (caps == null || chatTextAttachment(mime)) return true;
  if (mime.startsWith('image/')) return caps.vision;
  return caps.documents && (!mime.startsWith('video/') || caps.video);
}

/// Model-facing text for an earlier user turn whose only content was
/// attachments left out of the request, so the turn keeps its place and the
/// history still alternates user and assistant turns.
const chatOmittedAttachmentsText = '[Attachments omitted]';

bool rejectsLlmAttachment(LlmError error) =>
    error.httpStatus == 413 ||
    (error.kind == LlmErrorKind.badRequest &&
        RegExp(
          r'attachment|image|document|pdf|video|payload|413',
          caseSensitive: false,
        ).hasMatch(error.message));

/// The longest side of a photo Chat, the Workshop and Draw on a phone send
/// as it is, and of a picture Buddy makes again for them
/// ([normalizeChatImage], [readChatImage]) or marks up
/// ([annotatedChatImage]).
const chatImageMaxSide = 2048;

/// The longest side a picture may have to go to every vision provider as it
/// is: 8000 px, the largest every provider documents taking (Anthropic's
/// limit). OCR fits its pictures to it ([fitVisionImage]).
const visionImageMaxSide = 8000;

/// The most bytes a picture takes to go to every vision provider as it is:
/// 5 MiB with base64's expansion, the documented limits [fitVisionImage]
/// fits OCR's pictures to.
const visionImageBytesLimit = 5 * 1024 * 1024 * 3 ~/ 4;

/// The photo Chat and the Workshop store and send (and Draw on a phone,
/// through [readChatImage]), from [bytes], the file the user chose: that
/// file as it is, with every detail it holds, when every model takes it, a
/// JPEG, PNG or WebP at most [chatImageMaxSide] px on its longer side and
/// [visionImageBytesLimit] bytes (owner, 2026-11-27: "let's just send the
/// original attachment, do not remove anything, keep it original", and
/// PHOTO-DETAILS-UNREAD B: as it is only up to 2048 px and 3.75 MB again,
/// reversing PHOTO-ASIS-SIZE B's 8000 px, as a model is given a photo's
/// pixels, not its details). Any other picture, a camera's photo of about
/// 4000 x 3000 px among them, is made a JPEG of at most [chatImageMaxSide]
/// px that carries nothing copied from the original but its colour
/// profile: its pixels, turned upright ([pixelsOnly]; owner, 2026-11-27:
/// "we should not copy anything to that photo. the rule is we should not
/// edit the attachment, just add what's handed to us"). Throws a
/// [FormatException] for bytes that are no picture the image package reads,
/// or one it knows but can't decode ([_firstFrame]).
Uint8List normalizeChatImage(Uint8List bytes) {
  final decoded = _firstFrame(bytes);
  if (decoded == null) throw const FormatException('Unsupported image');
  final format = image.findFormatForData(bytes);
  if (bytes.length <= visionImageBytesLimit &&
      decoded.width <= chatImageMaxSide &&
      decoded.height <= chatImageMaxSide &&
      (format == image.ImageFormat.jpg ||
          format == image.ImageFormat.png ||
          format == image.ImageFormat.webp)) {
    return bytes;
  }
  return _remade(decoded);
}

/// [bytes] decoded as far as a picture Buddy keeps or makes again needs: a
/// still picture whole, and an animation (a GIF, an animated PNG or WebP)
/// as its first frame on its canvas, as decoding it whole draws that frame,
/// without decoding the frames after it, which a JPEG leaves out (a GIF of
/// 250 frames took 250 MB more; CHAT-57 line 3). Only a GIF or animated
/// PNG whose first frame leaves part of its canvas bare, which their
/// encoders seldom write, is still decoded whole. Null for bytes that are
/// no picture the image package reads, and for one it knows but can't
/// decode, which its decoders throw an [image.ImageException] for (a PNG
/// with a bad checksum, a CMYK JPEG without its Adobe segment, one over
/// their 2^28-pixel budget): every decode failure is a picture Buddy can't
/// read (owner, 2026-11-28, CHAT-57.1 A), which a phone is asked to make a
/// JPEG of ([readChatImage]) and Chat and the Workshop on a computer refuse
/// with the attachment warning, adding the rest of the pick. A GIF's colour
/// profile, which the image package's GIF decoder skips, is read by
/// [_gifColourProfile], so a GIF Buddy makes again keeps it as a JPEG, PNG
/// or WebP does (COLOUR-PROFILE B).
image.Image? _firstFrame(Uint8List bytes) {
  final decoder = image.findDecoderForData(bytes);
  if (decoder == null) return null;
  final image.Image? decoded;
  try {
    final mayAnimate =
        decoder is image.GifDecoder ||
        decoder is image.PngDecoder ||
        decoder is image.WebPDecoder;
    decoded =
        (mayAnimate ? _firstOfAnimation(decoder, bytes) : null) ??
        decoder.decode(bytes);
  } on image.ImageException {
    return null;
  }
  if (decoder is image.GifDecoder) {
    decoded?.iccProfile ??= _gifColourProfile(bytes);
  }
  return decoded;
}

/// The first frame of [bytes], a GIF, PNG or WebP [decoder] takes, when
/// they are an animation and that frame alone gives what decoding them
/// whole gives as its first; null otherwise, or when the frame can't be
/// read, for the whole decode to read them or say what is wrong with them.
image.Image? _firstOfAnimation(image.Decoder decoder, Uint8List bytes) {
  final image.DecodeInfo? info;
  try {
    info = decoder.startDecode(bytes);
  } on Object {
    return null;
  }
  if (info == null || info.numFrames < 2) return null;
  final frame = decoder.decode(bytes, frame: 0);
  if (frame == null) return null;
  if (decoder is image.WebPDecoder) {
    // The whole decode draws it on a canvas of the file's size, carrying
    // the file's EXIF and colour profile (image 4.13.1 webp_decoder.dart).
    final webp = decoder.info!;
    final at = webp.frames.first;
    final image.ExifData? exif;
    try {
      exif = webp.exif.isEmpty
          ? null
          : image.ExifData.fromInputBuffer(
              image.InputBuffer(webp.exif.codeUnits),
            );
    } on Object {
      // An EXIF chunk the image package can't read (one cut short): its
      // whole decode reads it too, and says what is wrong (CHAT-65 line 1).
      return null;
    }
    final canvas = image.Image(
      width: webp.width,
      height: webp.height,
      numChannels: frame.numChannels,
      format: frame.format,
      exif: exif,
      iccp: webp.iccp == null
          ? null
          : image.IccProfile(
              'ICC_PROFILE',
              image.IccProfileCompression.none,
              webp.iccp!,
            ),
    );
    return image.compositeImage(
      canvas,
      frame,
      dstX: at.x,
      dstY: at.y,
      blend: at.blendFrame ? image.BlendMode.alpha : image.BlendMode.direct,
    );
  }
  // A GIF's or an animated PNG's first frame that fills the canvas is what
  // the whole decode gives as its first.
  return frame.width == info.width && frame.height == info.height
      ? frame
      : null;
}

/// The marked-up photo the annotation editor gives back (a PNG at the
/// photo's size, upright), [edited], stored as a JPEG of at most
/// [chatImageMaxSide] px, as CHAT-54 line 1 chose, carrying nothing of the
/// photo it marks up (owner, 2026-11-27, as [normalizeChatImage]), not
/// even its colour profile: Flutter turns the photo's colours into sRGB as
/// it decodes it (Impeller) or draws it (Skia), so the editor's pixels are
/// sRGB, which a picture with no profile is read as, and its PNG holds
/// none.
Uint8List annotatedChatImage(Uint8List edited) {
  final decoded = image.decodeImage(edited);
  if (decoded == null) throw const FormatException('Unsupported image');
  return _remade(decoded);
}

/// [decoded] as a JPEG of at most [chatImageMaxSide] px, its pixels and
/// their colour profile only ([pixelsOnly]), its transparency laid on
/// white (UNC-33).
Uint8List _remade(image.Image decoded) {
  final upright = pixelsOnly(decoded);
  final resized =
      upright.width > chatImageMaxSide || upright.height > chatImageMaxSide
      ? _shrunk(
          upright,
          width: upright.width >= upright.height ? chatImageMaxSide : null,
          height: upright.height > upright.width ? chatImageMaxSide : null,
        )
      : upright;
  return _jpeg(resized, quality: 90);
}

/// [picture] made [width] or [height] px wide or high, the other side in
/// proportion (or both as given), by averaging each block of its pixels, as
/// OCR's areaResize does: the image package's resize takes the nearest
/// pixel unless told otherwise, keeping one column and row of every few
/// and dropping the rest, so thin strokes vanished and text came out
/// broken (CHAT-61). It averages only pixels of 8 bits or more that aren't
/// a palette's (it takes a palette's nearest pixel, and a 1-bit pixel can't
/// hold an average), so any other picture is averaged as 8-bit pixels. A
/// transparent picture's colours count as much as they show, so the colour
/// hidden where it is transparent doesn't darken its edges.
image.Image _shrunk(image.Image picture, {int? width, int? height}) {
  final source = picture.hasPalette || picture.format != image.Format.uint8
      ? picture.convert(
          format: image.Format.uint8,
          numChannels: picture.numChannels,
        )
      : picture;
  image.Image average(image.Image from) => image.copyResize(
    from,
    width: width,
    height: height,
    interpolation: image.Interpolation.average,
  );
  if (!source.hasAlpha || source.frames.every(_opaque)) return average(source);
  final weighted = source.clone();
  for (final frame in weighted.frames) {
    _weighByAlpha(frame);
  }
  final shrunk = average(weighted);
  for (final frame in shrunk.frames) {
    _weighByAlpha(frame, undo: true);
  }
  return shrunk;
}

/// Whether every pixel of [frame], 8-bit with alpha, is opaque.
bool _opaque(image.Image frame) {
  final bytes = (frame.data! as image.ImageDataUint8).data;
  final channels = frame.numChannels;
  for (var i = channels - 1; i < bytes.length; i += channels) {
    if (bytes[i] != 255) return false;
  }
  return true;
}

/// [frame], 8-bit with alpha, its colours weighted by their alpha
/// (premultiplied), or with [undo] weighted back.
void _weighByAlpha(image.Image frame, {bool undo = false}) {
  final bytes = (frame.data! as image.ImageDataUint8).data;
  final channels = frame.numChannels;
  for (var i = channels - 1; i < bytes.length; i += channels) {
    final alpha = bytes[i];
    if (alpha == 255) continue;
    for (var c = i - channels + 1; c < i; c++) {
      if (!undo) {
        bytes[c] = (bytes[c] * alpha + 127) ~/ 255;
      } else if (alpha == 0) {
        bytes[c] = 0;
      } else {
        final colour = (bytes[c] * 255 + alpha ~/ 2) ~/ alpha;
        bytes[c] = colour > 255 ? 255 : colour;
      }
    }
  }
}

/// [picture] as a JPEG. The image package's encoder reads each pixel's red,
/// green and blue, and lays transparency on white only for a picture of
/// three or four channels: a grey picture's green and blue read 0, so it
/// came out red, and its transparency showed the grey hidden under it
/// (CHAT-60). So a grey one is made colour pixels first, its transparency
/// kept for the encoder to lay on white. The image package writes every
/// JPEG in colour (YCbCr), so a colour profile for grey pixels, which a
/// greyscale PNG may hold, describes none of it and is left out.
Uint8List _jpeg(image.Image picture, {required int quality}) {
  final colour = picture.numChannels < 3
      ? picture.convert(
          numChannels: picture.numChannels == 2 ? 4 : 3,
          noAnimation: true,
        )
      : picture;
  final profile = colour.iccProfile;
  if (profile != null && _colourSpaceOf(profile) != _rgb) {
    colour.iccProfile = null;
  }
  return Uint8List.fromList(image.encodeJpg(colour, quality: quality));
}

/// [decoded], a picture Buddy makes again to send, as its pixels and their
/// colour profile only: turned upright by its EXIF orientation, so it shows
/// the right way up, and with nothing else of its original's details in any
/// frame, so an encoder writes none: no EXIF (place, time, camera, the
/// orientation tag) or text (owner, 2026-11-27: "we should not copy
/// anything to that photo. the rule is we should not edit the attachment,
/// just add what's handed to us"), and no background colour, an animated
/// WebP's, which the JPEG encoder would lay transparency on in place of
/// white (CHAT-57 line 2). The image package's decoders read XMP,
/// IPTC, comments and C2PA into none of these, so they never reach an
/// encoder. The original's colour profile (ICC) stays, so a Display P3 or
/// Adobe RGB photo looks as it does (owner, 2026-11-27, COLOUR-PROFILE B,
/// the colour profile only): the image package decodes without converting
/// colours, so the pixels are still the profile's. Only a profile for such
/// pixels stays, RGB for a colour picture and grey for a greyscale one; one
/// for other pixels (CMYK, which the image package turns into RGB) or no
/// profile at all is left out. [decoded] itself is changed when it needs no
/// turn.
image.Image pixelsOnly(image.Image decoded) {
  final orientation = decoded.hasExif
      ? decoded.exif.imageIfd.orientation
      : null;
  final upright = orientation == null || orientation == 1
      ? decoded
      : image.bakeOrientation(decoded);
  for (final frame in upright.frames) {
    final profile = frame.iccProfile;
    final pixels = frame.hasPalette || frame.numChannels >= 3 ? _rgb : _grey;
    frame
      ..exif = image.ExifData()
      ..iccProfile = profile != null && _colourSpaceOf(profile) == pixels
          ? profile
          : null
      ..textData = null
      ..backgroundColor = null;
  }
  return upright;
}

/// The colour spaces an ICC profile's header names for RGB and grey pixels.
const _rgb = 'RGB ', _grey = 'GRAY';

/// The colour space [profile]'s header names (`RGB `, `GRAY`, `CMYK` and
/// the rest), or null when it is no ICC profile.
String? _colourSpaceOf(image.IccProfile profile) {
  final Uint8List data;
  try {
    data = profile.decompressed();
  } on Object {
    return null;
  }
  if (data.length < 128 || String.fromCharCodes(data, 36, 40) != 'acsp') {
    return null;
  }
  return String.fromCharCodes(data, 16, 20);
}

/// Keeps OCR's small-text detail unless the picture exceeds common Vision
/// provider limits: [visionImageMaxSide] px per side and 5 MiB including
/// base64 expansion.
/// A picture within them comes back as it is, metadata and all, and goes to
/// the model so (owner, 2026-11-27), except a GIF, which Gemini doesn't
/// take and OpenAI takes only still: it comes back as a PNG of its first
/// frame, the frame on-device OCR reads, fitted as a PNG is (owner,
/// 2026-11-28, TR-49.3 A); one the image package can't read goes as it
/// is, as any picture within them. One that is re-encoded, a JPEG (or a
/// PNG kept as PNG), is its pixels and their colour profile only, turned
/// upright ([pixelsOnly]): no EXIF, text or other chunk of the original
/// (owner, 2026-11-27, as [normalizeChatImage]; COLOUR-PROFILE B). Throws a
/// [FormatException] for one it must decode that is no picture the image
/// package reads or can decode ([_firstFrame]).
Uint8List fitVisionImage(Uint8List bytes) {
  const maxSide = visionImageMaxSide;
  const maxBytes = visionImageBytesLimit;
  final gif = _isGif(bytes);
  final size = imageDimensions(bytes);
  final within =
      bytes.length <= maxBytes &&
      size != null &&
      size.width <= maxSide &&
      size.height <= maxSide;
  if (within && !gif) return bytes;
  final image.Image? decoded;
  try {
    decoded = _firstFrame(bytes);
  } on Object {
    if (within) return bytes;
    rethrow;
  }
  if (decoded == null) {
    if (within) return bytes;
    throw const FormatException('Unsupported image');
  }
  var picture = pixelsOnly(decoded);
  final oversized = picture.width > maxSide || picture.height > maxSide;
  if (!gif && !oversized && bytes.length <= maxBytes) return bytes;
  if (oversized) {
    picture = _shrunk(
      picture,
      width: picture.width >= picture.height ? maxSide : null,
      height: picture.height > picture.width ? maxSide : null,
    );
  }
  final png =
      gif ||
      bytes.length >= 4 &&
          bytes[0] == 0x89 &&
          bytes[1] == 0x50 &&
          bytes[2] == 0x4e &&
          bytes[3] == 0x47;
  // A GIF decoded whole, as one whose first frame leaves part of its canvas
  // bare is, goes as that first frame alone, not an animated PNG.
  var fitted = png
      ? image.encodePng(picture, singleFrame: gif)
      : _jpeg(picture, quality: 90);
  for (final quality in const [85, 75]) {
    if (fitted.length <= maxBytes) break;
    fitted = _jpeg(picture, quality: quality);
  }
  while (fitted.length > maxBytes) {
    picture = _shrunk(
      picture,
      width: (picture.width * 0.8).floor().clamp(1, picture.width),
      height: (picture.height * 0.8).floor().clamp(1, picture.height),
    );
    fitted = _jpeg(picture, quality: 75);
  }
  return fitted;
}

/// Whether [bytes] are a GIF, by its signature.
bool _isGif(Uint8List bytes) =>
    bytes.length >= 6 &&
    bytes[0] == 0x47 &&
    bytes[1] == 0x49 &&
    bytes[2] == 0x46 &&
    bytes[3] == 0x38;

/// The colour profile a GIF holds in its ICCRGBG1012 application
/// extension, which the image package's decoder skips; null when it holds
/// none, or its blocks run past its end.
image.IccProfile? _gifColourProfile(Uint8List bytes) {
  if (bytes.length < 13) return null;
  // Past the data sub-blocks from [at] and their terminator; -1 when they
  // run past the end.
  int skip(int at) {
    while (at < bytes.length) {
      final size = bytes[at];
      if (size == 0) return at + 1;
      at += size + 1;
    }
    return -1;
  }

  final screen = bytes[10];
  var at = 13 + (screen & 0x80 != 0 ? 3 << ((screen & 7) + 1) : 0);
  while (at >= 0 && at < bytes.length) {
    switch (bytes[at]) {
      case 0x21 when at + 1 < bytes.length:
        const name = 'ICCRGBG1012';
        if (bytes[at + 1] == 0xff &&
            at + 3 + name.length <= bytes.length &&
            bytes[at + 2] == name.length &&
            String.fromCharCodes(bytes, at + 3, at + 3 + name.length) == name) {
          final profile = BytesBuilder(copy: false);
          var block = at + 3 + name.length;
          while (block < bytes.length && bytes[block] != 0) {
            final end = block + 1 + bytes[block];
            if (end > bytes.length) return null;
            profile.add(Uint8List.sublistView(bytes, block + 1, end));
            block = end;
          }
          if (block >= bytes.length || profile.isEmpty) return null;
          return image.IccProfile(
            'ICC Profile',
            image.IccProfileCompression.none,
            profile.takeBytes(),
          );
        }
        at = skip(at + 2);
      case 0x2c when at + 10 <= bytes.length:
        final local = bytes[at + 9];
        // The descriptor, its colour table and LZW's code size, then data.
        at = skip(
          at + 10 + (local & 0x80 != 0 ? 3 << ((local & 7) + 1) : 0) + 1,
        );
      default:
        // The trailer, or what no GIF holds.
        return null;
    }
  }
  return null;
}
