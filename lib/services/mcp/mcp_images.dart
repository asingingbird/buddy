import 'dart:convert';
import 'dart:typed_data';

import '../../data/attachments/image_dimensions.dart';
import '../../domain/llm/llm.dart';

/// Maximum decoded image size; PNG decoding allocates full-size RGBA.
const mcpMaxImagePixels = 4096 * 4096;

/// Checks the header without decoding an untrusted image.
bool mcpImageFits(Uint8List bytes) => mcpImageSizeFits(imageDimensions(bytes));

/// Check sides first so their product cannot overflow.
bool mcpImageSizeFits(ImageSize? size) =>
    size != null &&
    size.width > 0 &&
    size.height > 0 &&
    size.width <= mcpMaxImagePixels &&
    size.height <= mcpMaxImagePixels &&
    size.width * size.height <= mcpMaxImagePixels;

/// Whether the tool card can show this base64 picture.
bool mcpImageShown(String data) {
  if (data.length > ToolStep.maxImageChars) return false;
  try {
    return mcpImageFits(base64Decode(data));
  } on FormatException {
    return false;
  }
}
