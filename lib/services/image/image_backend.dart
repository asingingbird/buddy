import 'package:dio/dio.dart';

import '../../domain/image/image.dart';
import '../../domain/llm/llm.dart';

/// Bound image uploads by payload size, not the short text-request deadline.
/// Allow 60 seconds of setup plus a conservative 32 KiB/s for originals and
/// their base64 expansion. Connect/receive deadlines and Stop remain separate.
Duration imageUploadTimeout(ImageRequest request) {
  var bytes = request.effectivePrompt.length * 4 + 1024;
  for (final reference in request.references) {
    bytes += (reference.bytes.length * 4 + 2) ~/ 3;
  }
  bytes += ((request.mask?.length ?? 0) * 4 + 2) ~/ 3;
  return Duration(seconds: 60 + (bytes + 32767) ~/ 32768);
}

/// A vendor-specific image generation/editing backend. Lives in `services/`
/// (the only layer allowed HTTP + keys), mirroring how `APIClient` backs chat.
///
/// One backend per [ProviderKind] that can produce images. The request already
/// carries the resolved [ImageRequest.endpoint] / [ImageRequest.paramStyle]
/// (from the model's config), so the backend only executes — it does not infer
/// transport from the model id. Anthropic has no image endpoints → no backend.
abstract interface class ImageBackend {
  ProviderKind get kind;

  /// Generates (or edits, when [ImageRequest.references] is non-empty) one
  /// image. Emits progress/result/error then a terminal [ImageGenDone].
  /// Produces a SINGLE candidate — [ImageService] fans out for `n` unless the
  /// model's config marks the endpoint as supporting native `n`.
  Stream<ImageGenEvent> generate(
    ImageRequest req,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  });
}
