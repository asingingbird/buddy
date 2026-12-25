import 'dart:convert';
import 'dart:typed_data';

/// Decoded image bytes + mime extracted from a chat-completions response.
class DecodedImage {
  const DecodedImage(this.bytes, this.mime);
  final Uint8List bytes;
  final String mime;
}

/// Extracts every image from an OpenAI-compatible assistant `message`, covering
/// the inline shapes OpenAI-compatible gateways emit for image models:
///   - `message.images[]`: `{image_url:{url}}` | `{url}` | `{b64_json}` | `{data}`
///   - `message.content[]`: an `{type:'image_url', image_url:{url}}` part
/// URLs may be `data:<mime>;base64,<…>` or bare base64. Empty when no image is
/// present (the caller then treats any text as the result).
Iterable<DecodedImage> decodeImagesFromMessage(
  Map<String, dynamic>? message,
) sync* {
  if (message == null) return;

  final images = message['images'];
  if (images is List) {
    for (final img in images) {
      if (img is Map) {
        final url =
            (img['image_url'] is Map ? img['image_url']['url'] : null) ??
            img['url'] ??
            img['b64_json'] ??
            img['data'];
        final decoded = _decodeUrlOrB64(
          url,
          img['media_type'] ?? img['mime_type'],
        );
        if (decoded != null) yield decoded;
      }
    }
  }

  final content = message['content'];
  if (content is List) {
    for (final part in content) {
      if (part is Map && part['type'] == 'image_url') {
        final iu = part['image_url'];
        final url = iu is Map ? iu['url'] : null;
        final decoded = _decodeUrlOrB64(
          url,
          part['media_type'] ?? part['mime_type'],
        );
        if (decoded != null) yield decoded;
      }
    }
  }
}

DecodedImage? _decodeUrlOrB64(dynamic value, Object? declaredMime) {
  if (value is! String || value.isEmpty) return null;
  // Skip remote http(s) URLs — backends we target return inline base64/data.
  if (value.startsWith('http://') || value.startsWith('https://')) return null;

  var mime = declaredMime is String ? declaredMime : 'image/png';
  var b64 = value;
  if (value.startsWith('data:')) {
    final comma = value.indexOf(',');
    if (comma < 0) return null;
    final header = value.substring(5, comma); // e.g. image/png;base64
    final semi = header.indexOf(';');
    if (semi > 0) mime = header.substring(0, semi);
    b64 = value.substring(comma + 1);
  }
  try {
    return DecodedImage(base64Decode(b64), mime);
  } catch (_) {
    return null;
  }
}
