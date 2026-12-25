import 'dart:typed_data';

import '../../l10n/app_localizations.dart';
import '../llm/llm_enums.dart';
import '../llm/llm_error.dart';

/// Quality tier for a generation. Maps per-backend: OpenAI `quality`
/// (low/medium/high/auto); gemini-style backends ignore it (no quality knob).
enum ImageQuality { auto, low, medium, high }

/// UI sentinel for "let the model decide" in the aspect-ratio / resolution
/// pickers. Selecting it clears the value (null), so no `imageConfig` is sent —
/// the model uses its default (1:1/1K for fresh generation) or follows the
/// reference image's dimensions for edits.
const String kAutoImageOption = 'Auto';

String? drawReferenceMime(Uint8List bytes) {
  if (bytes.length >= 8 &&
      bytes[0] == 137 &&
      bytes[1] == 80 &&
      bytes[2] == 78 &&
      bytes[3] == 71) {
    return 'image/png';
  }
  if (bytes.length >= 3 &&
      bytes[0] == 255 &&
      bytes[1] == 216 &&
      bytes[2] == 255) {
    return 'image/jpeg';
  }
  if (bytes.length >= 12 &&
      String.fromCharCodes(bytes.take(4)) == 'RIFF' &&
      String.fromCharCodes(bytes.sublist(8, 12)) == 'WEBP') {
    return 'image/webp';
  }
  return null;
}

final _imageMimePattern = RegExp(r'^image/[a-z0-9][a-z0-9!#$&^_.+-]*$');

/// Byte signatures win over metadata. A declared type preserves billed output
/// in formats the reference sniffer does not know, but must not disguise
/// malformed PNG/JPEG/WebP bytes as one of those recognized formats.
String? generatedImageMime(Uint8List bytes, Object? declaredMime) {
  final detected = drawReferenceMime(bytes);
  if (detected != null) return detected;
  if (bytes.isEmpty || declaredMime is! String) return null;
  final semicolon = declaredMime.indexOf(';');
  final mime =
      (semicolon < 0 ? declaredMime : declaredMime.substring(0, semicolon))
          .trim()
          .toLowerCase();
  if (!_imageMimePattern.hasMatch(mime) ||
      const {
        'image/png',
        'image/jpeg',
        'image/jpg',
        'image/webp',
      }.contains(mime)) {
    return null;
  }
  return mime;
}

/// A reference image fed into an edit/compose request (0..maxReferences).
///
/// When the user annotates a reference, [bytes] is the flattened
/// annotation-over-image copy actually sent, while [originalBytes] keeps the
/// pre-annotation pixels so the markup can be re-opened and adjusted later.
class ReferenceImage {
  const ReferenceImage({
    required this.bytes,
    required this.mime,
    this.originalBytes,
    this.encoded,
  });

  final Uint8List bytes;
  final String mime;
  final Uint8List? originalBytes;
  final String? encoded;
}

/// One image generation/edit request. Backend-agnostic: [ImageService] resolves
/// it to a concrete backend and (where the backend lacks native `n`) fans out
/// [n] parallel calls. [size] is a backend-validated token — a concrete pixel
/// string (`1024x1024`) for OpenAI, or null when the backend uses
/// [aspectRatio] + [imageSize] (gemini-style) instead.
class ImageRequest {
  const ImageRequest({
    required this.modelRef,
    required this.prompt,
    this.agentInstruction = '',
    this.endpoint = ImageEndpoint.chat,
    this.paramStyle = ImageParamStyle.imageConfig,
    this.size,
    this.aspectRatio,
    this.imageSize,
    this.n = 1,
    this.quality = ImageQuality.auto,
    this.references = const [],
    this.mask,
    this.raw,
    this.missingReferences = const [],
    this.maskMissing = false,
  });

  /// `providerId/modelId` — resolved by [ImageService], same shape as chat.
  final String modelRef;
  final String prompt;
  final String agentInstruction;
  String get effectivePrompt =>
      agentInstruction.isEmpty ? prompt : '$agentInstruction\n\n$prompt';

  /// Which HTTP surface to use — resolved from the model's config caps by
  /// [ImageService], so the backend never has to guess from the model id.
  final ImageEndpoint endpoint;

  /// How to express size/shape params — resolved from the model's config caps.
  final ImageParamStyle paramStyle;

  /// Concrete pixel size token (e.g. `1024x1024`, `auto`) — OpenAI Images.
  final String? size;

  /// Aspect ratio token (e.g. `1:1`, `16:9`) — gemini-style `imageConfig`.
  final String? aspectRatio;

  /// Resolution tier (`1K`/`2K`/`4K`) — gemini-style `imageConfig`.
  final String? imageSize;

  /// Candidate count (1/2/4). Native where the backend supports it, else the
  /// service fans out [n] parallel single-image calls.
  final int n;

  final ImageQuality quality;

  /// 0..[ImageCapabilities.maxReferences] reference images (edit/compose).
  final List<ReferenceImage> references;

  /// OpenAI-only alpha-channel inpainting mask (PNG). Ignored by other backends.
  final Uint8List? mask;

  /// Escape hatch for backend-specific knobs merged into the request body.
  final Map<String, dynamic>? raw;

  /// A request read back from a stored drawing: the places, in the order
  /// the edit was given its pictures, of the reference images whose files
  /// are gone. [references] holds the others. Sent as it is, the edit would
  /// go without them (DRAW-39).
  final List<int> missingReferences;

  /// A request read back from a stored drawing whose mask file is gone.
  final bool maskMissing;

  /// Whether a picture this stored edit was given is gone, so it can't be
  /// sent again as it was.
  bool get lostPictures => missingReferences.isNotEmpty || maskMissing;

  /// [references] in the order the edit was given them, with null in the
  /// place of each one whose file is gone ([missingReferences]): what its
  /// card shows, the missing tile in each lost place, and what a shared
  /// page keeps (DRAW-39, DRAW-45.2).
  List<ReferenceImage?> get referencePlaces {
    final places = <ReferenceImage?>[];
    var next = 0;
    final total = references.length + missingReferences.length;
    for (var place = 0; place < total; place++) {
      places.add(
        missingReferences.contains(place) || next >= references.length
            ? null
            : references[next++],
      );
    }
    return places;
  }

  ImageRequest copyWith({
    String? modelRef,
    String? prompt,
    String? agentInstruction,
    ImageEndpoint? endpoint,
    ImageParamStyle? paramStyle,
    String? size,
    String? aspectRatio,
    String? imageSize,
    int? n,
    ImageQuality? quality,
    List<ReferenceImage>? references,
    Uint8List? mask,
    Map<String, dynamic>? raw,
    List<int>? missingReferences,
    bool? maskMissing,
  }) => ImageRequest(
    modelRef: modelRef ?? this.modelRef,
    prompt: prompt ?? this.prompt,
    agentInstruction: agentInstruction ?? this.agentInstruction,
    endpoint: endpoint ?? this.endpoint,
    paramStyle: paramStyle ?? this.paramStyle,
    size: size ?? this.size,
    aspectRatio: aspectRatio ?? this.aspectRatio,
    imageSize: imageSize ?? this.imageSize,
    n: n ?? this.n,
    quality: quality ?? this.quality,
    references: references ?? this.references,
    mask: mask ?? this.mask,
    raw: raw ?? this.raw,
    missingReferences: missingReferences ?? this.missingReferences,
    maskMissing: maskMissing ?? this.maskMissing,
  );
}

/// A produced image (generation or edit result).
class GeneratedImage {
  const GeneratedImage({required this.bytes, required this.mime});
  final Uint8List bytes;
  final String mime;
}

/// Streamed lifecycle of a generation. A backend emits zero or more
/// [ImageProgress], then one [ImageResult] per candidate (with its [index]),
/// and finally exactly one terminal event ([ImageGenDone] or [ImageGenError]).
sealed class ImageGenEvent {
  const ImageGenEvent();
}

class ImageProgress extends ImageGenEvent {
  const ImageProgress({this.index, this.fraction});

  /// Which candidate this progress is for (null = whole request).
  final int? index;

  /// 0..1 if the backend reports it (OpenAI partial_images), else null.
  final double? fraction;
}

class ImageResult extends ImageGenEvent {
  const ImageResult(this.image, this.index, {this.text = ''});
  final GeneratedImage image;

  /// 0-based candidate index within this request (0..n-1).
  final int index;

  /// Any text the model returned alongside the image (gemini-style models may
  /// narrate). Empty when there is none.
  final String text;
}

class ImageGenError extends ImageGenEvent {
  const ImageGenError(this.error, {this.index});
  final LlmError error;

  /// Which candidate failed (null = whole request).
  final int? index;
}

class ImageGenDone extends ImageGenEvent {
  const ImageGenDone();
}

/// What sizes/qualities/limits a backend+model accepts. The UI offers ONLY
/// these values (no free-typed sizes the API would 400 on). A backend returns
/// EITHER concrete [sizes] (OpenAI) OR [aspectRatios] + [imageSizes]
/// (gemini-style) depending on which knobs the model exposes.
class ImageCapabilities {
  const ImageCapabilities({
    this.sizes = const [],
    this.aspectRatios = const [],
    this.imageSizes = const [],
    this.qualities = const [],
    this.maxReferences = 0,
    this.supportsMask = false,
    this.nativeMultiN = false,
    this.supportsEdit = false,
  });

  /// Concrete pixel sizes (OpenAI), e.g. `['1024x1024','1536x1024','auto']`.
  final List<String> sizes;

  /// Aspect-ratio tokens (gemini-style), e.g. `['1:1','16:9','9:16']`.
  final List<String> aspectRatios;

  /// Resolution tiers (gemini-style), e.g. `['1K','2K','4K']`.
  final List<String> imageSizes;

  final List<ImageQuality> qualities;

  /// Max reference images this backend accepts (<= 4 by product policy).
  final int maxReferences;

  /// OpenAI true (alpha-mask inpainting), others false.
  final bool supportsMask;

  /// True when the backend has a native multi-candidate `n` param; otherwise
  /// the service fans out parallel calls.
  final bool nativeMultiN;

  /// Whether this backend+model supports image editing (refs/compose), not just
  /// from-scratch generation.
  final bool supportsEdit;

  bool get usesAspectRatio => aspectRatios.isNotEmpty;
}

/// True for the [kAutoImageOption] sentinel and for a model's own `auto`
/// value (OpenAI lists `auto` among its sizes).
bool isAutoImageOption(String value) => value.toLowerCase() == 'auto';

/// [values] as a picker lists them: Auto first, then the rest in order. The
/// model's own `auto` value is the Auto entry when it has one; otherwise the
/// [kAutoImageOption] sentinel is added. Never both.
List<String> autoFirstImageOptions(List<String> values) => [
  values.firstWhere(isAutoImageOption, orElse: () => kAutoImageOption),
  ...values.where((v) => !isAutoImageOption(v)),
];

/// The entry of [options] (from [autoFirstImageOptions]) that shows [value]
/// as selected: no value and either Auto spelling select the one Auto entry.
String selectedImageOption(String? value, List<String> options) =>
    value == null || isAutoImageOption(value) ? options.first : value;

/// The label to SHOW for an image option value.
///
/// [kAutoImageOption] is a sentinel: it is compared against and persisted, so
/// the value itself must stay 'Auto' in every language. Only its rendering is
/// localized, as is a model's own `auto` value; concrete values like '16:9'
/// or '1024x1024' pass through.
String displayImageOption(AppLocalizations l10n, String value) =>
    isAutoImageOption(value) ? l10n.levelAuto : value;

/// The label to SHOW for an [ImageQuality] tier.
///
/// The Draw picker used to render `quality.name` — the identifier that IS the
/// value sent to the backend (`"quality": "medium"`) and the one persisted with
/// each drawing — so a Chinese screen offered "auto / low / medium / high" while
/// every other level control beside it was translated. Keyed on the enum, the
/// stored value is untouched.
String imageQualityLabel(AppLocalizations l10n, ImageQuality quality) =>
    switch (quality) {
      ImageQuality.auto => l10n.levelAuto,
      ImageQuality.low => l10n.levelLow,
      ImageQuality.medium => l10n.levelMed,
      ImageQuality.high => l10n.levelHigh,
    };
