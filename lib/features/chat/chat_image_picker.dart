import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as image;
import 'package:image_picker/image_picker.dart';

import '../../core/picture_details.dart';
import '../../data/attachments/image_dimensions.dart';
import 'chat_attachment_policy.dart';

/// The photos Chat, the Workshop and Draw take on a phone: the originals,
/// with every detail they hold, not a copy the picker makes of at most
/// 2048 px (owner, 2026-11-27, ORIG-PICKER C; Draw's references,
/// DRAW-PHONE-ORIG A); [readChatImage] then keeps or makes each as on a
/// computer. Any number of them, or one when [multiple] is false (Draw's
/// Add again). On Android image_picker hands over a copy of the photo's own
/// file when asked for no size or quality. On iPhone and iPad it makes a
/// JPEG or PNG of every photo, so the runner's own picker hands over copies
/// of the files ([_originals]), and says how many it couldn't load
/// ([PickedPhotos.notLoaded]). The caller hands the files to
/// `deletePhotoCopies` (lib/ui/file_picking.dart) once it has read them
/// (DATA-64 line 6). There the runner also says how many were picked as
/// soon as its sheet closes, before it copies them ([onPicked]), so the
/// message box can show them coming and Send wait for them (owner,
/// 2026-11-30, CHAT-62 A). Android's picker says nothing until it has
/// copied every photo picked, so there [onPicked] is told of one as the
/// picker opens: the box shows one tile for them, seen once the picker
/// closes, until the caller has the photos, one tile each, or none (owner,
/// 2026-12-01, BD-CHAT-62 B).
Future<PickedPhotos> pickChatImages({
  bool multiple = true,
  void Function(int count)? onPicked,
}) async {
  if (defaultTargetPlatform != TargetPlatform.iOS) {
    if (defaultTargetPlatform == TargetPlatform.android) onPicked?.call(1);
    final picker = ImagePicker();
    return PickedPhotos(
      multiple
          ? await picker.pickMultiImage()
          : [?await picker.pickImage(source: ImageSource.gallery)],
    );
  }
  _originals.setMethodCallHandler((call) async {
    if (call.method == 'picked' && call.arguments is int) {
      onPicked?.call(call.arguments as int);
    }
  });
  final Map<String, Object?>? answer;
  try {
    answer = await _originals.invokeMapMethod<String, Object?>(
      'pick',
      multiple ? null : const {'limit': 1},
    );
  } finally {
    _originals.setMethodCallHandler(null);
  }
  final paths = answer?['paths'] as List<Object?>? ?? const [];
  return PickedPhotos([
    for (final path in paths.whereType<String>()) XFile(path),
  ], notLoaded: answer?['notLoaded'] as int? ?? 0);
}

/// The photos [pickChatImages] hands over, and how many more were picked
/// but couldn't be loaded: on iPhone and iPad an iCloud-only photo with no
/// network, or a copy that failed. Chat, the Workshop and Draw add the
/// others and then say how many (owner, 2026-11-30, CHAT-65.6 A). Android's
/// image_picker reports such a failure as an error instead.
class PickedPhotos {
  const PickedPhotos(this.files, {this.notLoaded = 0});

  final List<XFile> files;
  final int notLoaded;
}

/// The photo picker on iPhone and iPad (`ChatPhotoOriginals` in
/// ios/Runner/AppDelegate.swift): `paths`, those of copies of the photos
/// picked, as the library holds them (HEIC, JPEG, PNG and the rest), at
/// most `limit` of them when the call names one, and `notLoaded`, how many
/// picked photos it couldn't copy.
const _originals = MethodChannel('chat_photo_originals');

/// A photo taken for Chat, the Workshop or Draw, at the camera's own size
/// and quality (ORIG-PICKER C, DRAW-PHONE-ORIG A): the camera app's file on
/// Android; on iPhone and iPad, a JPEG of the shot with the camera's
/// details, as iOS hands over no file. Either is in image_picker's folder,
/// and the caller hands it to `deletePhotoCopies` once it has read it.
Future<XFile?> takeChatPhoto() =>
    ImagePicker().pickImage(source: ImageSource.camera);

/// The picture Chat, the Workshop and Draw store for [file], a phone's photo:
/// [normalizeChatImage]'s, when it is at most [chatImageBytesLimit] and a
/// picture Buddy reads, so a JPEG, PNG or WebP of at most [chatImageMaxSide]
/// px and [visionImageBytesLimit] bytes goes as it is, and a larger one, a
/// camera's photo among them, is made again by Buddy (owner, 2026-11-27,
/// PHOTO-DETAILS-UNREAD B). One over [chatImageBytesLimit], or one Buddy
/// can't read (a HEIC, as iPhones and some Android phones save, or one its
/// decoder knows but can't decode, such as a PNG with a bad checksum; owner,
/// 2026-11-28, CHAT-57.1 A), is made a JPEG of at most [chatImageMaxSide] px
/// on the device, which reads it, and goes as the device made it: Buddy
/// copies nothing of the original into it
/// (owner, 2026-11-27: "when a photo Buddy can't read itself and turned
/// into Buddy's own 2048 px JPEG by the phone, we should not copy anything
/// to that photo. the rule is we should not edit the attachment, just add
/// what's handed to us"). So is a RAW photo, a DNG or another RAW file
/// built as a TIFF, of any size ("a RAW photo goes as the phone's JPEG with
/// nothing copied", PRORAW-DETAILS B): the image package's TIFF decoder
/// never reaches the photo in it, and would send its small preview or its
/// sensor's raw data (CHAT-57 line 13). Buddy makes such a file again only
/// when the device can't read it, as it did before. A computer has no such
/// decoder ([_deviceJpeg]), so there a picture Chat's or the Workshop's
/// **File** hands back (typed past the dialog's filter) is read by Buddy
/// when it can be, and a HEIC or one over [chatImageBytesLimit] is a
/// [FormatException], the attachment warning (owner, 2026-11-28, REG-315.2
/// C). On a phone Buddy decodes at most [chatPhoneDecodePixels] itself: a
/// picture declaring more is made a JPEG on the device as one over
/// [chatImageBytesLimit] is ([chatDecodePixelLimit]). Throws a
/// [FormatException] for a picture neither reads.
Future<Uint8List> readChatImage(XFile file) async {
  var deviceAsked = false;
  if (await file.length() <= chatImageBytesLimit) {
    final bytes = await file.readAsBytes();
    if (file.path.isNotEmpty && _builtAsTiff(bytes)) {
      deviceAsked = true;
      final made = await _deviceJpeg(file.path);
      if (made != null) return made;
    }
    try {
      return await compute(_normalizeWithin, (
        bytes,
        chatDecodePixelLimit(bytes),
      ));
    } on FormatException {
      if (file.path.isEmpty || deviceAsked) rethrow;
    }
  }
  final made = await _deviceJpeg(file.path);
  if (made == null) throw const FormatException('Unsupported image');
  return made;
}

/// The most pixels Buddy decodes itself of a picture a phone hands over:
/// 108 million (12,000 x 9,000), above every phone camera mode whose photos
/// fit in [chatImageBytesLimit], so every real photo is made as before. A
/// small file declaring a huge size made Buddy decode all of it, up to the
/// image package's 268 million pixels, 1 to 2 GB (owner, 2026-11-30,
/// CHAT-65.2 A).
const chatPhoneDecodePixels = 108000000;

/// The most pixels Buddy may decode of [bytes] in [readChatImage]: on a
/// phone [chatPhoneDecodePixels], half that for a PNG of 16 bits a channel,
/// which takes twice the memory; 0, no limit beyond the image package's
/// own, on a computer, which has no decoder of its own to hand a larger
/// one to.
@visibleForTesting
int chatDecodePixelLimit(Uint8List bytes) {
  if (defaultTargetPlatform != TargetPlatform.android &&
      defaultTargetPlatform != TargetPlatform.iOS) {
    return 0;
  }
  return _sixteenBitPng(bytes)
      ? chatPhoneDecodePixels ~/ 2
      : chatPhoneDecodePixels;
}

/// Whether [bytes] are a PNG of 16 bits a channel: its IHDR chunk, first
/// after the signature, holds the bit depth after the width and height.
bool _sixteenBitPng(Uint8List bytes) =>
    bytes.length > 24 &&
    bytes[0] == 0x89 &&
    bytes[1] == 0x50 &&
    bytes[2] == 0x4e &&
    bytes[3] == 0x47 &&
    String.fromCharCodes(bytes, 12, 16) == 'IHDR' &&
    bytes[24] == 16;

/// [normalizeChatImage] of input.$1 with its decoders allowed input.$2
/// pixels when that is above 0: a picture declaring more is a
/// [FormatException] before any of it is decoded, as its header is read
/// first. Run in its own isolate ([compute]), whose decoders alone take the
/// limit.
Uint8List _normalizeWithin((Uint8List, int) input) {
  final (bytes, maxPixels) = input;
  final before = image.Decoder.defaultMaxPixels;
  if (maxPixels > 0) image.Decoder.defaultMaxPixels = maxPixels;
  try {
    return normalizeChatImage(bytes);
  } finally {
    image.Decoder.defaultMaxPixels = before;
  }
}

/// Whether [bytes] begin as a TIFF does, as a DNG and most other RAW files
/// do.
bool _builtAsTiff(Uint8List bytes) =>
    bytes.length >= 4 &&
    ((bytes[0] == 0x49 &&
            bytes[1] == 0x49 &&
            bytes[2] == 0x2a &&
            bytes[3] == 0) ||
        (bytes[0] == 0x4d &&
            bytes[1] == 0x4d &&
            bytes[2] == 0 &&
            bytes[3] == 0x2a));

/// The device's JPEG of at most [chatImageMaxSide] px of the picture at
/// [path] (`chat_image_thumbnail`), or null when the device can't read it
/// or has no decoder to ask: only the iPhone and Android runners answer the
/// channel, so on a computer it is missing (REG-315.2 C).
Future<Uint8List?> _deviceJpeg(String path) async {
  try {
    return await const MethodChannel(
      'chat_image_thumbnail',
    ).invokeMethod<Uint8List>('decode', {
      'path': path,
      'maxDimension': chatImageMaxSide,
      'quality': 90,
    });
  } on PlatformException {
    return null;
  } on MissingPluginException {
    return null;
  }
}

/// Nothing in Buddy calls this since the owner's answer of 2026-11-27 ("when
/// a photo Buddy can't read itself and turned into Buddy's own 2048 px JPEG
/// by the phone, we should not copy anything to that photo"); it stays, with
/// its tests, for the owner to remove.
///
/// input.$1, a JPEG made on the device of the picture at input.$2, with that
/// picture's details ([pictureDetailSegments]), read without reading the
/// picture whole; as it is when the file can't be opened.
@visibleForTesting
Uint8List withDetailsOfFile((Uint8List, String) input) {
  final (jpeg, path) = input;
  final size = imageDimensions(jpeg);
  if (size == null) return jpeg;
  RandomAccessFile? file;
  try {
    file = File(path).openSync();
    return withPictureDetails(
      jpeg,
      pictureDetailSegments(
        PictureBytes.file(file),
        width: size.width,
        height: size.height,
      ),
    );
  } on FileSystemException {
    return jpeg;
  } finally {
    file?.closeSync();
  }
}
