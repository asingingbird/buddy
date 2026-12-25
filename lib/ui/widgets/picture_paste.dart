import 'dart:async';

import 'package:file_selector/file_selector.dart' show XFile;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:image/image.dart' as image;

import '../../core/log.dart';
import '../../domain/image/image.dart';
import '../../features/chat/chat_attachment_policy.dart' show pixelsOnly;
import '../../l10n/app_localizations.dart';
import '../../services/notification/report.dart';
import '../clipboard_image.dart';
import '../file_type_groups.dart';
import 'file_drop_target.dart';

/// Ctrl+V (⌘V on macOS) on a computer pastes the clipboard's picture into an
/// input that takes pictures, which takes it as it takes a dropped file
/// (owner, 2026-11-23). Only inputs that take pictures wrap themselves in
/// one: a text-only input (Scribe, a city search, Dictionary) keeps its
/// ordinary paste, and so does every text field inside a
/// [PicturePaste.region] (a search box, a card's text). A
/// [PicturePaste.field]'s right-click menu pastes the picture too
/// ([picturePasteMenu]).
///
/// Picture files copied in a file manager paste as those files, as a drop
/// of them does, and the clipboard's own picture is then never read: after
/// a Finder copy it is the file's icon (device check 996, 2026-11-28). A
/// field whose input's drop takes every kind of file ([onFiles]) pastes
/// every copied file so (owner, 2026-11-29, PASTE-TXT B).
class PicturePaste extends StatefulWidget {
  /// A page, or the part of one, that takes pictures: the OCR tool,
  /// Translate's list. It pastes while focus is on it or on nothing in
  /// particular, as after a click outside a text field hands focus back to
  /// the page; a text field inside keeps its own paste.
  const PicturePaste.region({
    super.key,
    required this.onPictures,
    this.onNoPicture,
    this.enabled = true,
    required this.child,
  }) : field = false,
       onFiles = null;

  /// A text field that takes pictures too: Chat's composer, Translate's
  /// blank card. Text on the clipboard pastes as text, as it always did; a
  /// clipboard with only a picture adds the picture, with the key or with
  /// Paste in the field's right-click menu. Copied picture files paste as
  /// pictures, not as the names a file manager puts beside them as text;
  /// with [onFiles], every copied file does.
  const PicturePaste.field({
    super.key,
    required this.onPictures,
    this.onFiles,
    this.enabled = true,
    required this.child,
  }) : field = true,
       onNoPicture = null;

  /// Takes the pasted pictures as dropped files, in order: the copied
  /// picture files, each as it is on disk, or the clipboard's one picture,
  /// named `pasted.png` (or after its format).
  final Future<void> Function(List<XFile> pictures) onPictures;

  /// Takes every file and folder copied in a file manager, by path and in
  /// order, as the input's drop takes them, with its own checks and
  /// messages: a field whose drop takes every kind of file (Chat's and the
  /// Workshop's message boxes; owner, 2026-11-29, PASTE-TXT B). Copied
  /// files then paste as files with the key and the menu's Paste, never as
  /// the names beside them as text, pictures among them too, and none is
  /// left out here. Null where the drop takes only pictures (Draw's prompt,
  /// Translate's blank card): other copied files paste as before.
  final Future<void> Function(List<String> paths)? onFiles;

  /// Told when the key finds no picture on the clipboard, nor any copied
  /// file (those that are no pictures raise a warning of their own). A
  /// region only: in a field the key then pastes nothing, as it always did.
  final VoidCallback? onNoPicture;

  /// False while the input takes no picture (no model chosen, Draw's
  /// references full): the key then does what it does without this widget.
  final bool enabled;

  /// Whether this wraps a text field ([PicturePaste.field]).
  final bool field;

  final Widget child;

  @override
  State<PicturePaste> createState() => _PicturePasteState();
}

class _PastePictureIntent extends Intent {
  const _PastePictureIntent();
}

/// A [PicturePaste.field]'s own key, a type of its own: Flutter's shortcuts
/// find the nearest action for an intent's type whether it is enabled or
/// not, so a field sharing the region's intent would hide the region's
/// action while focus is on the field's read-only text or a button, and the
/// key would paste nothing there (APP-29).
class _PasteFieldPictureIntent extends _PastePictureIntent {
  const _PasteFieldPictureIntent();
}

class _PastePictureAction extends Action<_PastePictureIntent> {
  _PastePictureAction(this._owner);

  final _PicturePasteState _owner;

  @override
  bool isEnabled(_PastePictureIntent intent) => _owner._takesFocusedKey();

  @override
  Object? invoke(_PastePictureIntent intent) {
    unawaited(_owner._paste());
    return null;
  }
}

class _PicturePasteState extends State<PicturePaste> {
  late final _action = _PastePictureAction(this);

  /// Whether this input is on screen and takes input: its route is the top
  /// one, with no dialog, drawer or menu over it, and its branch is not
  /// paused. Read at build, as a key handler may not look it up.
  var _shown = false;

  /// One press pastes one picture: a held key's repeats paste nothing more
  /// (APP-29), as the page-level paste around a region takes key downs only.
  static SingleActivator get _activator => SingleActivator(
    LogicalKeyboardKey.keyV,
    control: defaultTargetPlatform != TargetPlatform.macOS,
    meta: defaultTargetPlatform == TargetPlatform.macOS,
    includeRepeats: false,
  );

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKeyAroundRegion);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKeyAroundRegion);
    super.dispose();
  }

  /// The text field focus is on, when it takes typing (a read-only text,
  /// such as the OCR tool's result, is not one): the context its paste is
  /// invoked from.
  static BuildContext? _focusedField() {
    final node = FocusManager.instance.primaryFocus;
    final context = node?.context;
    if (context == null) return null;
    final field = context.findAncestorStateOfType<EditableTextState>();
    if (field == null ||
        field.widget.focusNode != node ||
        field.widget.readOnly) {
      return null;
    }
    return context;
  }

  /// The key reached this input through focus: a field pastes while its
  /// text field is focused, a region while anything but a text field in it
  /// is.
  bool _takesFocusedKey() {
    if (!mounted || !pastesPictures || !widget.enabled) return false;
    final field = _focusedField() != null;
    return widget.field ? field : !field;
  }

  /// A region also pastes when focus is on the page around it rather than
  /// in it: a click outside a text field (or the region's read-only text)
  /// hands focus back to the page's scope, where the key never passes
  /// through the region.
  bool _onKeyAroundRegion(KeyEvent event) {
    if (widget.field || !_shown || !widget.enabled || !pastesPictures) {
      return false;
    }
    if (event is! KeyDownEvent ||
        !_activator.accepts(event, HardwareKeyboard.instance)) {
      return false;
    }
    final primary = FocusManager.instance.primaryFocus;
    final around = Focus.maybeOf(context, scopeOk: true);
    final onPage =
        primary == null ||
        (around != null &&
            (primary == around || around.ancestors.contains(primary)));
    if (!onPage) return false;
    unawaited(_paste());
    return true;
  }

  /// Pastes as the key does: files copied in a file manager first (every
  /// one with [PicturePaste.onFiles], else the pictures among them); then,
  /// in a [PicturePaste.field], text on the clipboard goes into the text
  /// field [field] (the focused one when not given) as text; otherwise the
  /// clipboard's picture is taken. [pasted] is what the right-click menu
  /// has read already.
  Future<void> _paste({BuildContext? field, _Pasted? pasted}) async {
    field ??= _focusedField();
    var clipboard = pasted ?? await _readFiles();
    if (!mounted) return;
    final onFiles = widget.onFiles;
    if (onFiles != null && clipboard != null && clipboard.files) {
      final paths = clipboard.paths;
      await _handOver(() => onFiles(paths));
      return;
    }
    final copiedPictures =
        clipboard != null && clipboard.files && clipboard.pictures.isNotEmpty;
    if (widget.field && field != null && !copiedPictures) {
      ClipboardData? text;
      try {
        text = await Clipboard.getData(Clipboard.kTextPlain);
      } on PlatformException catch (error) {
        AppLog.warn('paste', 'no clipboard text: ${error.code}');
      }
      if (text?.text?.isNotEmpty ?? false) {
        if (field.mounted) {
          Actions.maybeInvoke(
            field,
            const PasteTextIntent(SelectionChangedCause.keyboard),
          );
        }
        return;
      }
    }
    // Copied files that are no pictures paste no picture, nor the
    // clipboard's, which is their icon.
    clipboard ??= _Pasted(pictures: [?await _readPicture()]);
    if (!mounted) return;
    // Left out as an images-only drop leaves them out, with one warning;
    // a field with no picture to paste stays quiet, as it always did.
    if (clipboard.leftOut && (clipboard.pictures.isNotEmpty || !widget.field)) {
      Report.info(
        'paste',
        AppLocalizations.of(context).clipboardPicturesOnly,
        context: context,
        warning: true,
      );
    }
    if (clipboard.pictures.isEmpty) {
      if (!widget.field && !clipboard.files) widget.onNoPicture?.call();
      return;
    }
    final pictures = clipboard.pictures;
    await _handOver(() => widget.onPictures(pictures));
  }

  /// Hands the paste to the input; an error the input lets through is
  /// reported, never thrown at the key.
  static Future<void> _handOver(Future<void> Function() take) async {
    try {
      await take();
    } catch (error, stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'buddy',
          context: ErrorDescription('while pasting'),
        ),
      );
    }
  }

  /// The files copied in a file manager, or null when the clipboard holds
  /// none: the picture files among them, judged by name as a drop is
  /// ([FileTypeGroups.images]) and each read later as it is on disk, as a
  /// dropped or picked file is. With files there, the clipboard's own
  /// picture is never read: Finder puts the copied file's icon there for
  /// every kind of file, and Explorer and Linux file managers put none. A
  /// folder or other file is left out; a folder named like a picture fails
  /// as it is read, as a picked one would.
  static Future<_Pasted?> _readFiles() async {
    var paths = const <String>[];
    try {
      paths = await readClipboardFiles();
    } catch (error) {
      AppLog.warn('paste', 'no clipboard files: ${error.runtimeType}');
    }
    if (paths.isEmpty) return null;
    final pictures = [
      for (final path in paths)
        if (FileTypeGroups.acceptsName(FileTypeGroups.images, path))
          XFile(path),
    ];
    return _Pasted.copied(
      paths: paths,
      pictures: pictures,
      leftOut: pictures.length < paths.length,
    );
  }

  /// The copied files ([_readFiles]), else the clipboard's picture, as the
  /// right-click menu offers them. With [image] false, the picture is not
  /// read: a clipboard with text pastes it as text.
  static Future<_Pasted> _readClipboard({required bool image}) async =>
      await _readFiles() ??
      (image ? _Pasted(pictures: [?await _readPicture()]) : const _Pasted());

  static Future<XFile?> _readPicture() async {
    Uint8List? bytes;
    try {
      bytes = await readClipboardImage();
    } catch (error) {
      AppLog.warn('paste', 'no clipboard picture: ${error.runtimeType}');
    }
    if (bytes == null || bytes.isEmpty) return null;
    // Linux and macOS hand over a PNG; Windows an uncompressed BMP, which
    // Draw refuses and a vision model can't read (APP-28). Every input
    // takes PNG, JPEG or WebP, so any other picture becomes a PNG first.
    if (drawReferenceMime(bytes) == null) {
      try {
        bytes = await compute(pastedPictureAsPng, bytes);
      } catch (error) {
        AppLog.warn('paste', 'clipboard picture unread: ${error.runtimeType}');
        return null;
      }
    }
    final mime = drawReferenceMime(bytes) ?? 'image/png';
    final extension = switch (mime) {
      'image/jpeg' => 'jpg',
      'image/webp' => 'webp',
      _ => 'png',
    };
    // A native XFile takes its name from the path; no file is behind it.
    final name = 'pasted.$extension';
    return XFile.fromData(
      bytes,
      name: name,
      path: name,
      mimeType: mime,
      length: bytes.length,
    );
  }

  @override
  Widget build(BuildContext context) {
    _shown = offersFileDrops(context);
    final intent = widget.field
        ? const _PasteFieldPictureIntent()
        : const _PastePictureIntent();
    return Shortcuts(
      shortcuts: {_activator: intent},
      child: Actions(
        actions: {intent.runtimeType: _action},
        child: widget.field
            ? _PicturePasteScope(owner: this, child: widget.child)
            : widget.child,
      ),
    );
  }
}

/// [bytes], a picture in a format the inputs don't take (Windows' clipboard
/// BMP), as a PNG of its pixels only, nothing of the original copied into it
/// but a colour profile for those pixels, which none of the image package's
/// decoders for these formats reads ([pixelsOnly]; owner, 2026-11-27,
/// COLOUR-PROFILE B). Throws a [FormatException] for bytes that are no
/// picture.
@visibleForTesting
Uint8List pastedPictureAsPng(Uint8List bytes) {
  final picture = image.decodeImage(bytes);
  if (picture == null) throw const FormatException('Unsupported image');
  return image.encodePng(pixelsOnly(picture));
}

/// Lets a text field find the [PicturePaste.field] it is in: its right-click
/// menu is built in the overlay, away from the field, and looks this up from
/// the field when it opens. A region puts none in place: a text field in one
/// (a search box, a card's text) keeps its menu.
class _PicturePasteScope extends InheritedWidget {
  const _PicturePasteScope({required this.owner, required super.child});

  final _PicturePasteState owner;

  // Read when a menu opens, never depended on.
  @override
  bool updateShouldNotify(_PicturePasteScope oldWidget) => false;
}

/// What a paste takes from the clipboard ([_PicturePasteState._readFiles]).
@immutable
class _Pasted {
  /// The clipboard's own picture, if it holds one.
  const _Pasted({this.pictures = const []})
    : paths = const [],
      files = false,
      leftOut = false;

  /// Files copied in a file manager.
  const _Pasted.copied({
    required this.paths,
    required this.pictures,
    required this.leftOut,
  }) : files = true;

  /// Every file and folder copied in a file manager, in order: what a
  /// [PicturePaste.onFiles] takes.
  final List<String> paths;

  /// The pictures to paste, in order.
  final List<XFile> pictures;

  /// Whether the clipboard holds files copied in a file manager, so its
  /// own picture, their icon, is not read.
  final bool files;

  /// Whether some copied files are no pictures the inputs take (another
  /// kind of file, a folder) and are left out.
  final bool leftOut;
}

/// The right-click (or long-press) menu of [field], a text field inside a
/// [PicturePaste.field] on a computer, drawn by [build] with [items]: when
/// the items offer no Paste (the clipboard holds no text), the menu reads
/// the clipboard as it opens and, when it holds a picture, offers Paste,
/// which pastes as Ctrl+V does there (owner, 2026-11-23). Picture files
/// copied in a file manager are offered the same way, in place of the
/// field's own Paste of their names, and so is every copied file in a field
/// that takes them all ([PicturePaste.onFiles]).
///
/// Null for every other text field: one outside a [PicturePaste.field] or
/// inside a [PicturePaste.region], read-only text, a field turned off
/// (`enabled: false`), and every field on a phone, which keep their menus.
Widget? picturePasteMenu(
  EditableTextState field,
  List<ContextMenuButtonItem> items,
  Widget Function(BuildContext context, List<ContextMenuButtonItem> items)
  build,
) {
  if (!pastesPictures || field.widget.readOnly) return null;
  final owner = field.context
      .getInheritedWidgetOfExactType<_PicturePasteScope>()
      ?.owner;
  if (owner == null || !owner.widget.enabled) return null;
  return _PictureMenu(owner: owner, field: field, items: items, build: build);
}

class _PictureMenu extends StatefulWidget {
  const _PictureMenu({
    required this.owner,
    required this.field,
    required this.items,
    required this.build,
  });

  final _PicturePasteState owner;
  final EditableTextState field;
  final List<ContextMenuButtonItem> items;
  final Widget Function(BuildContext, List<ContextMenuButtonItem>) build;

  @override
  State<_PictureMenu> createState() => _PictureMenuState();
}

class _PictureMenuState extends State<_PictureMenu> {
  /// How long the menu waits for the clipboard's copied files and picture
  /// before it opens without them. Reading a picture takes a moment (Linux
  /// decodes it and encodes it again as PNG); one read later still adds
  /// Paste.
  static const _wait = Duration(milliseconds: 500);

  /// What the clipboard held when the menu opened: copied files, or its
  /// picture.
  _Pasted? _pasted;

  /// Whether the menu is still reading the clipboard and draws nothing yet,
  /// as Flutter's own menu does until it knows whether Paste belongs in it:
  /// drawn at once, it would grow a Paste a moment later.
  var _reading = false;

  Timer? _waiting;

  /// Whether [items] offer the field's own Paste: the clipboard holds
  /// text, which pastes as text, so the menu is the field's own unless the
  /// text is the names of copied picture files.
  static bool _offersText(List<ContextMenuButtonItem> items) =>
      items.any((item) => item.kind == ContextMenuButtonKind.paste);

  @override
  void initState() {
    super.initState();
    _reading = true;
    _waiting = Timer(_wait, () {
      if (mounted) setState(() => _reading = false);
    });
    unawaited(_read());
  }

  /// With text on the clipboard, only copied files are read: its picture
  /// is not, as the text pastes as text.
  Future<void> _read() async {
    final pasted = await _PicturePasteState._readClipboard(
      image: !_offersText(widget.items),
    );
    _waiting?.cancel();
    if (!mounted) return;
    setState(() {
      _pasted = pasted;
      _reading = false;
    });
  }

  @override
  void dispose() {
    _waiting?.cancel();
    super.dispose();
  }

  void _paste(_Pasted pasted) {
    final owner = widget.owner;
    final field = widget.field;
    if (!field.mounted) return;
    // Hiding the menu disposes this state.
    field.hideToolbar();
    // The input may have stopped taking pictures since the menu opened; the
    // open menu is not drawn again for that.
    if (!owner.mounted || !owner.widget.enabled) return;
    unawaited(
      owner._paste(field: field.widget.focusNode.context, pasted: pasted),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_reading) return const SizedBox.shrink();
    var items = widget.items;
    final pasted = _pasted;
    final takesFiles = widget.owner.widget.onFiles != null;
    if (pasted != null &&
        (pasted.pictures.isNotEmpty || (takesFiles && pasted.files))) {
      final paste = ContextMenuButtonItem(
        kind: ContextMenuButtonKind.paste,
        onPressed: () => _paste(pasted),
      );
      final own = items.indexWhere(
        (item) => item.kind == ContextMenuButtonKind.paste,
      );
      if (own < 0) {
        // Where the field's own Paste goes: after Cut and Copy.
        final at = items.indexWhere(
          (item) =>
              item.kind != ContextMenuButtonKind.cut &&
              item.kind != ContextMenuButtonKind.copy,
        );
        items = [...items]..insert(at < 0 ? items.length : at, paste);
      } else if (pasted.files) {
        // Copied files paste as files, not as their names. Text copied
        // over a picture while the menu is open pastes as text, as the
        // field's own Paste.
        items = [...items]..[own] = paste;
      }
    }
    return widget.build(context, items);
  }
}
