// Nothing in Buddy calls this file since the owner's answer of 2026-11-27,
// "let's just send the original attachment, do not remove anything": every
// attachment goes to a model as the user chose it. It and its tests stay
// for the owner to remove.

import 'dart:typed_data';

import 'pdf_metadata.dart';
import 'photo_metadata.dart';
import 'video_metadata.dart';

/// The message of the error a turn or a drawing fails with when a file it
/// carries can't be read to remove its hidden details, so it isn't sent.
const attachmentDetailsUnreadable = 'attachment:hidden-details';

/// What goes to a model of [bytes], a file of [mime]: a picture, video or PDF
/// without the details hidden in it ([withoutPictureDetails],
/// [withoutVideoDetails], [withoutPdfDetails]), a text file as it is (owner,
/// 2026-11-26, DATA-59 "Photo and video details" A and "PDF details" A).
/// Every file Chat, the Workshop, a Chat summary, OCR Vision and Draw send
/// passes here, in LlmService and ImageService.
///
/// Throws a [FormatException] for a picture or video it can't read, which is
/// then not sent; a PDF it can't read goes as it is.
Uint8List withoutHiddenDetails(Uint8List bytes, String mime) {
  final type = mime.split(';').first.trim().toLowerCase();
  if (type.startsWith('image/')) return withoutPictureDetails(bytes);
  if (type.startsWith('video/')) return withoutVideoDetails(bytes);
  if (type == 'application/pdf') {
    // A picture saved with a PDF's name is still a picture.
    return uploadImageMime(bytes, '').isEmpty
        ? withoutPdfDetails(bytes)
        : withoutPictureDetails(bytes);
  }
  return bytes;
}
