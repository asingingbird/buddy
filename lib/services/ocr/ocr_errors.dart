/// A picture neither decoder could read (review 2026-11-23): before, it came
/// back as a picture with no text, "No text found", and Translate kept that
/// as the picture's OCR for Retry.
class OcrUnreadableImageException implements Exception {
  const OcrUnreadableImageException();

  @override
  String toString() => 'OcrUnreadableImageException: the image cannot be read';
}

/// On-device OCR could not start for a request: no model files to load, or
/// a host that cannot run them (review 2026-11-23). It too came back as a
/// picture with no text.
class OcrUnavailableException implements Exception {
  const OcrUnavailableException();

  @override
  String toString() => 'OcrUnavailableException: on-device OCR cannot run';
}
