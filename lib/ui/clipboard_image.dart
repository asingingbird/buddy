import 'package:flutter/foundation.dart';
import 'package:pasteboard/pasteboard.dart';

/// The picture on the system clipboard as encoded bytes, or null when it
/// holds none: a PNG on Linux and macOS, an uncompressed BMP on Windows,
/// which [PicturePaste] makes a PNG. Tests replace it.
Future<Uint8List?> Function() readClipboardImage = () => Pasteboard.image;

/// The paths of the files on the system clipboard, empty when it holds
/// none: what a file manager's Copy puts there (a file URL from Finder,
/// a file list from Explorer, a URI list on Linux, read through the
/// Flatpak's FileTransfer portal where the source offers it). A paste
/// reads them before [readClipboardImage], whose picture is then only the
/// copied file's icon on macOS (device check 996, 2026-11-28). Tests
/// replace it.
Future<List<String>> Function() readClipboardFiles = Pasteboard.files;

/// Whether a picture can be pasted with a key on this platform: desktop
/// only, where Ctrl+V (⌘V on macOS) pastes outside a text field.
bool get pastesPictures => switch (defaultTargetPlatform) {
  TargetPlatform.linux ||
  TargetPlatform.windows ||
  TargetPlatform.macOS => true,
  _ => false,
};

/// How the paste key is written on this platform: ⌘V on macOS, Ctrl+V
/// elsewhere.
String get pasteShortcutLabel =>
    defaultTargetPlatform == TargetPlatform.macOS ? '⌘V' : 'Ctrl+V';
