import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart';

import '../data/repos/settings_repo.dart';
import '../domain/image/image.dart';
import '../l10n/app_localizations.dart';

import 'file_picking.dart' show deletePhotoCopies;
import 'file_type_groups.dart';
import 'widgets/open_location.dart';

/// One picked image, with recognized media types determined from its bytes.
class PickedImage {
  const PickedImage({required this.bytes, required this.mime});
  final Uint8List bytes;
  final String mime;
}

/// Picks images from the user's PHOTO LIBRARY where one exists, and from the
/// file system elsewhere.
///
/// On iOS/Android `file_selector` opens the Files app, which is the wrong place
/// to look for a photo — the pictures live in the gallery. `image_picker` opens
/// the photo library there, and on desktop it has no gallery concept, so those
/// platforms keep using `file_selector`, opening in the folder the last open
/// dialog picked from ([chooseOpenFiles], with [settings]). image_picker's
/// copies are deleted once read ([deletePhotoCopies]).
///
/// With [limit], at most that many: the photo library's picker is asked for
/// no more, and of more chosen (a file chooser, or a picker that can't
/// count) the first [limit] are read and [onOverLimit] is told.
Future<List<PickedImage>> pickImages(
  AppLocalizations l10n, {
  required SettingsRepo? settings,
  bool multiple = true,
  int? limit,
  void Function()? onOverLimit,
}) async {
  List<XFile> within(List<XFile> chosen) {
    if (limit == null || chosen.length <= limit) return chosen;
    onOverLimit?.call();
    return chosen.sublist(0, limit);
  }

  if (_hasPhotoLibrary) {
    final picker = ImagePicker();
    final picked = multiple
        ? await picker.pickMultiImage(maxWidth: 4096, limit: limit)
        : [
            ?await picker.pickImage(
              source: ImageSource.gallery,
              maxWidth: 4096,
            ),
          ];
    try {
      return [for (final x in within(picked)) await readPickedImage(x)];
    } finally {
      await deletePhotoCopies(picked);
    }
  }

  final files = await chooseImageFiles(
    l10n,
    settings: settings,
    multiple: multiple,
  );
  return [for (final f in within(files)) await readPickedImage(f)];
}

/// The pictures chosen in a computer's file dialog, which opens in the
/// folder the last open dialog picked from ([chooseOpenFiles], with
/// [settings]), not yet read: for a caller that shows them coming while it
/// reads them, as Draw's Photo does (owner, 2026-12-01, BD-CHAT-62 B).
Future<List<XFile>> chooseImageFiles(
  AppLocalizations l10n, {
  required SettingsRepo? settings,
  bool multiple = true,
}) => chooseOpenFiles(
  settings: settings,
  acceptedTypeGroups: [
    FileTypeGroups.labeled(FileTypeGroups.images, l10n.fileFilterImages),
  ],
  multiple: multiple,
);

Future<PickedImage> readPickedImage(XFile file) async {
  final bytes = await file.readAsBytes();
  // Android may resize PNG/WebP to JPEG without changing the original name.
  return PickedImage(
    bytes: bytes,
    mime: drawReferenceMime(bytes) ?? mimeForFileName(file.name),
  );
}

/// True on the platforms with a system photo library.
bool get _hasPhotoLibrary =>
    defaultTargetPlatform == TargetPlatform.iOS ||
    defaultTargetPlatform == TargetPlatform.android;

/// Image mime type from a file name, defaulting to JPEG (what a camera or a
/// gallery export usually hands back).
String mimeForFileName(String name) {
  final n = name.toLowerCase();
  if (n.endsWith('.png')) return 'image/png';
  if (n.endsWith('.gif')) return 'image/gif';
  if (n.endsWith('.webp')) return 'image/webp';
  return 'image/jpeg';
}
