import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../data/repos/settings_repo.dart';
import '../services/incoming/incoming_file_service.dart' show deleteInboxCopy;
import 'file_type_groups.dart';
import 'widgets/open_location.dart';

/// The Android runner's inbox channel, which also picks files.
@visibleForTesting
const filePickerChannel = MethodChannel('incoming_file');

/// Picks files of [group], labelled [label] in the picker, for Chat's, the
/// Workshop's File, Agents → Import and the skill editor's
/// import: several when [multiple], otherwise at most one; none when the user
/// cancels.
///
/// On Android, file_selector reads each picked file whole into memory and
/// sends Dart all its bytes, so a file of a few dozen MiB, or several smaller
/// ones picked together, ended Buddy before the caller could refuse them
/// (PLAT-23). The runner opens the same document picker and streams each file
/// into its inbox instead, as Back up & restore's picker does. A file larger
/// than [limit], the most the caller takes, is not copied: it comes back with
/// its size and no bytes, so the caller refuses it by its length as before.
/// Other platforms pick with file_selector, a computer's dialog opening in
/// the folder the last open dialog picked from ([chooseOpenFiles], with
/// [settings]). Throws a [PlatformException] when Android can't read a
/// picked file.
/// The caller hands what it picked to [deletePickedCopies] once it has read
/// it.
Future<List<XFile>> pickFiles(
  XTypeGroup group,
  String label, {
  required SettingsRepo? settings,
  bool multiple = true,
  int? limit,
}) async {
  if (defaultTargetPlatform == TargetPlatform.android) {
    final List<Map<Object?, Object?>> picked;
    try {
      picked =
          await filePickerChannel
              .invokeListMethod<Map<Object?, Object?>>('pickFiles', {
                'mimeTypes': group.mimeTypes ?? const <String>[],
                'extensions': group.extensions ?? const <String>[],
                'multiple': multiple,
                'limit': limit,
              }) ??
          const [];
    } on PlatformException catch (error) {
      // A second tap while the picker opens: the first pick goes on.
      if (error.code == 'busy') return const [];
      rethrow;
    }
    return [for (final file in picked) _pickedFile(file)];
  }
  return chooseOpenFiles(
    settings: settings,
    acceptedTypeGroups: [FileTypeGroups.labeled(group, label)],
    multiple: multiple,
  );
}

/// Deletes the inbox copies [pickFiles] made of [files] on Android, once the
/// caller has read them: they are the user's documents, and nothing reads them
/// again, so none outlives its pick (REG-249 line 5). One that can't be
/// deleted goes at the next process start, with the rest of `incoming/picked`.
Future<void> deletePickedCopies(Iterable<XFile> files) async {
  if (defaultTargetPlatform != TargetPlatform.android) return;
  for (final file in files) {
    if (file is _UncopiedFile) continue;
    try {
      await deleteInboxCopy(file.path);
    } on FileSystemException {
      // Left for the next process start's sweep.
    }
  }
}

/// Deletes the copies a phone's photo pickers and camera made of [files] once
/// the caller has read them, as [deletePickedCopies] does for File's: each is
/// a photo the user picked or took, the original with its location since
/// ORIG-PICKER C, and nothing reads it again, so none outlives its pick
/// (DATA-64 line 6). On iPhone and iPad they are in the app's tmp/ folder,
/// the runner's `chat_photo_*` (Chat's, the Workshop's and Draw's Photo) and
/// image_picker's `image_picker_*` (the camera, OCR and Translate); on
/// Android image_picker's are in the cache folder, a camera's shot or a
/// smaller copy in it and a library's photo in a folder of its own pick,
/// which goes with it. Only such a file is deleted: any other path, and every
/// file on a computer, where the pickers hand over the user's own files, is
/// left alone. A copy image_picker keeps beside the smaller one it hands over
/// (OCR's and Translate's at most 4096 px on Android) is left to Android's
/// own trimming of the cache folder.
Future<void> deletePhotoCopies(Iterable<XFile?> files) async {
  final ios = defaultTargetPlatform == TargetPlatform.iOS;
  if (!ios && defaultTargetPlatform != TargetPlatform.android) return;
  final paths = [
    for (final file in files)
      if (file != null && file.path.isNotEmpty) file.path,
  ];
  if (paths.isEmpty) return;
  final String folder;
  try {
    folder = await (ios ? Directory.systemTemp : await getTemporaryDirectory())
        .resolveSymbolicLinks();
  } on Object {
    // No folder to tell a copy by, so nothing is deleted: a pick is never
    // undone by its cleanup.
    return;
  }
  for (final path in paths) {
    try {
      final copy = await File(path).resolveSymbolicLinks();
      final parent = p.dirname(copy);
      if (ios) {
        if (p.equals(parent, folder) &&
            _iosPhotoCopy.hasMatch(p.basename(copy))) {
          await File(copy).delete();
        }
      } else if (p.equals(parent, folder)) {
        await File(copy).delete();
      } else if (p.equals(p.dirname(parent), folder) &&
          _pickFolder.hasMatch(p.basename(parent))) {
        await File(copy).delete();
        await Directory(parent).delete();
      }
    } on FileSystemException {
      // Gone already, or not empty: the system clears its folder in time.
    }
  }
}

/// The names the iPhone runner's photo picker and image_picker give their
/// copies in tmp/.
final _iosPhotoCopy = RegExp(r'^(?:chat_photo_|image_picker_)');

/// The folder image_picker makes on Android for one library photo's copy: a
/// random UUID.
final _pickFolder = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  caseSensitive: false,
);

XFile _pickedFile(Map<Object?, Object?> file) {
  final name = file['name'] as String? ?? '';
  final path = file['path'] as String?;
  // The copy keeps the picked file's name when it can name a file.
  if (path != null) return XFile(path);
  return _UncopiedFile(name, file['size']! as int);
}

/// A picked file over the caller's limit, which the runner didn't copy: it has
/// a name and a size, and no bytes to read.
class _UncopiedFile extends XFile {
  _UncopiedFile(super.name, this._size);

  final int _size;

  @override
  Future<int> length() async => _size;

  @override
  Future<Uint8List> readAsBytes() async => throw _notCopied();

  @override
  Future<String> readAsString({Encoding encoding = utf8}) async =>
      throw _notCopied();

  @override
  Stream<Uint8List> openRead([int? start, int? end]) =>
      Stream.error(_notCopied());

  FileSystemException _notCopied() =>
      FileSystemException('Larger than its picker takes; not copied', name);
}
