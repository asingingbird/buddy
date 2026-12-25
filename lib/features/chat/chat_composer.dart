import 'package:file_selector/file_selector.dart' show XTypeGroup;
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart' show RenderEditable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/attachments/attachment_image.dart';
import '../../data/attachments/attachment_store_provider.dart';
import '../../domain/entities/provider.dart' show ModelCapabilities;
import '../../l10n/app_localizations.dart';
import '../../services/notification/report.dart';
import '../../services/settings/ui_font_size_provider.dart';
import '../../ui/app_icons.dart';
import '../../ui/file_type_groups.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/composer_shell.dart';
import '../../ui/widgets/file_chip.dart';
import '../../ui/widgets/file_drop_target.dart';
import '../../ui/widgets/growing_input_field.dart';
import '../../ui/widgets/image_viewer_button.dart';
import '../../ui/widgets/keyboard_fold.dart';
import '../../ui/widgets/primary_action_button.dart';
import '../../ui/widgets/stop_controls.dart';
import '../draw/annotation_editor.dart';
import '../draw/image_viewer_page.dart';
import '../voice/mic_button.dart';
import 'chat_attachment_policy.dart'
    show annotatedChatImage, chatAttachmentAllowed, chatTextAttachment;
import 'chat_controller.dart' show DocAttachment;

// The message composer and attachment widgets shared by Chat and the
// Workshop, so both have the same input: text, photo, camera, file, and voice
// dictation. Moved here from chat_screen.dart unchanged apart from being
// public.

/// The MIME type of a picked document, from its file name.
String docMimeForName(String name) {
  final n = name.toLowerCase();
  if (n.endsWith('.pdf')) return 'application/pdf';
  if (n.endsWith('.txt') || n.endsWith('.md')) return 'text/plain';
  if (n.endsWith('.csv')) return 'text/csv';
  if (n.endsWith('.json')) return 'application/json';
  if (n.endsWith('.mp4')) return 'video/mp4';
  if (n.endsWith('.mov')) return 'video/quicktime';
  if (n.endsWith('.webm')) return 'video/webm';
  return 'application/octet-stream';
}

/// What a composer stages a picked or dropped file as: a text file (.txt, .md,
/// .csv, .json) goes to every model as text, and a video is staged as a
/// document that also needs video support.
enum ChatAttachmentKind { photo, text, document, video }

/// The kind a file of [mime] from the documents group is staged as.
ChatAttachmentKind chatDocumentKindOf(String mime) => mime.startsWith('video/')
    ? ChatAttachmentKind.video
    : chatTextAttachment(mime)
    ? ChatAttachmentKind.text
    : ChatAttachmentKind.document;

/// The kind of a dropped file from its [name]; null for a type no composer
/// takes, such as a program.
ChatAttachmentKind? chatAttachmentKindOf(String name) =>
    FileTypeGroups.acceptsName(FileTypeGroups.images, name)
    ? ChatAttachmentKind.photo
    : FileTypeGroups.acceptsName(FileTypeGroups.documents, name)
    ? chatDocumentKindOf(docMimeForName(name))
    : null;

/// What Chat's and the Workshop's **File** lists: documents, text and video,
/// and on Android pictures too ([FileTypeGroups.androidFilePictures]), so a
/// photo picked there keeps the location Android's photo picker removes
/// when it goes as it is, within 2048 px and 3.75 MB (owner, 2026-11-27,
/// ANDROID-LOC B; a larger one is remade without it, PHOTO-DETAILS-UNREAD
/// B).
XTypeGroup chatFileTypes() {
  if (defaultTargetPlatform != TargetPlatform.android) {
    return FileTypeGroups.documents;
  }
  const documents = FileTypeGroups.documents;
  const pictures = FileTypeGroups.androidFilePictures;
  return XTypeGroup(
    extensions: [...?documents.extensions, ...?pictures.extensions],
    mimeTypes: [...?documents.mimeTypes, ...?pictures.mimeTypes],
    uniformTypeIdentifiers: [
      ...?documents.uniformTypeIdentifiers,
      ...?pictures.uniformTypeIdentifiers,
    ],
  );
}

/// Whether [name], a file picked with **File**, is a picture, which is
/// added as a photo ([chatFileTypes]).
bool chatFileIsPicture(String name) =>
    FileTypeGroups.acceptsName(FileTypeGroups.androidFilePictures, name);

/// The capability-first check Chat and the Workshop run on a
/// photo, file or video before its size or contents: a photo needs image
/// (vision) support, a text file goes to any model, a PDF needs document
/// support, and a video needs both document and video support. Returns the
/// one catalog message that names the missing capability and the remedy, or
/// null when the model with [caps] takes [kind]. Unknown capabilities refuse
/// all but text files, as the + menu greys Photo.
String? chatAttachmentRefusal(
  AppLocalizations l10n,
  ModelCapabilities? caps,
  ChatAttachmentKind kind,
) => switch (kind) {
  ChatAttachmentKind.photo =>
    caps?.vision ?? false ? null : l10n.chatNoVisionSupportRemedy,
  ChatAttachmentKind.text => null,
  ChatAttachmentKind.document =>
    caps?.documents ?? false ? null : l10n.chatNoDocumentSupportRemedy,
  ChatAttachmentKind.video =>
    !(caps?.documents ?? false)
        ? l10n.chatNoDocumentSupportRemedy
        : caps!.video
        ? null
        : l10n.chatNoVideoSupportRemedy,
};

class ChatInputBar extends ConsumerStatefulWidget {
  const ChatInputBar({
    super.key,
    required this.controller,
    this.focusNode,
    required this.sending,
    required this.canSend,
    required this.onSend,
    required this.onStop,
    required this.onAttach,
    required this.pendingImages,
    required this.onRemoveImage,
    required this.onReplaceImage,
    required this.canAttach,
    required this.onAttachDoc,
    required this.pendingDocs,
    required this.onRemoveDoc,
    required this.canAttachDoc,
    required this.onCamera,
    this.hintText,
    this.drop,
    this.foldFootGap = false,
    this.extraAttachOptions = const [],
    this.extraAttachments = const [],
    this.readingImages = 0,
  });

  final TextEditingController controller;
  final FocusNode? focusNode;
  final bool sending;
  final bool canSend;
  final VoidCallback onSend;
  final VoidCallback onStop;
  final VoidCallback onAttach;
  final VoidCallback onCamera;
  final List<String> pendingImages;
  final void Function(String fileId) onRemoveImage;
  final void Function(String oldId, String newId) onReplaceImage;
  final bool canAttach;
  final VoidCallback onAttachDoc;
  final List<DocAttachment> pendingDocs;
  final void Function(String fileId) onRemoveDoc;

  /// Whether File is offered: whenever a model is chosen, since a text file
  /// goes to every model as text; a PDF or video the model can't take is
  /// refused when picked.
  final bool canAttachDoc;

  /// The composer's hint; Chat's when null.
  final String? hintText;

  /// Files dropped from the OS onto the composer box; none when null.
  final FileDropHandler? drop;

  /// Whether the gap under the box ([KeyboardFold.footGap]) is folded, and
  /// the hint kept to one line: by the screen's keyboard fold only, as its
  /// last stage.
  final bool foldFootGap;

  /// More tiles after File in the + panel, such as the Workshop's Attach a
  /// chat; the panel closes before each one's tap runs.
  final List<ComposerAttachmentOption> extraAttachOptions;

  /// More chips after the documents' among the box's attachments, such as
  /// the Workshop's attached chat or Draw session. Like a document, one is
  /// something to send: Send is on with it alone (owner, 2026-11-18,
  /// AGT-45.5 A).
  final List<Widget> extraAttachments;

  /// Photos still being read for the box: a tile with a ring shows for each
  /// after [pendingImages], and Send waits until they are added or refused
  /// (owner, 2026-11-30, CHAT-62 A).
  final int readingImages;

  @override
  ConsumerState<ChatInputBar> createState() => _ChatInputBarState();
}

class _ChatInputBarState extends ConsumerState<ChatInputBar> {
  bool _attachOpen = false;

  /// Holds the mic's Pause/Language/Stop control row while recording (null when
  /// idle); shown in a panel above the input row with the attachment-style
  /// expand animation.
  final ValueNotifier<Widget?> _recordControls = ValueNotifier(null);

  /// Drives the composer field's internal scroll so voice dictation can keep the
  /// caret visible as words stream in.
  final ScrollController _inputScrollCtl = ScrollController();

  /// Key on the composer's TextField, so its own render object can be asked
  /// where the caret is.
  final GlobalKey _inputFieldKey = GlobalKey();

  /// Scrolls the composer so the caret stays visible while speech streams in.
  ///
  /// A programmatic controller write does NOT reveal the caret the way typing
  /// does, so this does it explicitly. It asks the field's RenderEditable for the
  /// caret rect rather than re-measuring with a TextPainter: a painter has to be
  /// given the text width and style, and guessing either (the composer row is
  /// wider than the text area, and the style comes from the theme) put the caret
  /// on the wrong line — dictation stopped following once the text wrapped past
  /// the visible line count.
  void _revealComposerCaret() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_inputScrollCtl.hasClients) return;
      final sel = widget.controller.selection;
      if (!sel.isValid) return;
      final editable = _findRenderEditable(_inputFieldKey.currentContext);
      if (editable == null) return;

      final offset = sel.baseOffset.clamp(0, widget.controller.text.length);
      final pos = _inputScrollCtl.position;

      // Caret at the very end (the common dictation case): jump to the bottom
      // WITHOUT consulting the caret rect. RenderEditable still reports the
      // PREVIOUS layout in this frame, so on the transition that adds a line the
      // rect looks already-visible and the scroll was skipped — leaving the
      // newest words one line below the fold.
      if (offset >= widget.controller.text.length) {
        if ((pos.maxScrollExtent - pos.pixels).abs() > 0.5) {
          _inputScrollCtl.jumpTo(pos.maxScrollExtent);
        }
        return;
      }

      final caret = editable.getLocalRectForCaret(TextPosition(offset: offset));
      // Caret coordinates are already in the scrollable's content space, so the
      // visible window is [pixels, pixels + viewportDimension].
      final top = caret.top;
      final bottom = caret.bottom;
      final viewTop = pos.pixels;
      final viewBottom = viewTop + pos.viewportDimension;

      double? target;
      if (bottom > viewBottom) {
        target = bottom - pos.viewportDimension;
      } else if (top < viewTop) {
        target = top;
      }
      if (target == null) return; // already visible
      final clamped = target.clamp(pos.minScrollExtent, pos.maxScrollExtent);
      if ((clamped - pos.pixels).abs() > 0.5) _inputScrollCtl.jumpTo(clamped);
    });
  }

  /// The RenderEditable inside the composer's TextField subtree.
  RenderEditable? _findRenderEditable(BuildContext? ctx) {
    final root = ctx?.findRenderObject();
    if (root == null) return null;
    RenderEditable? found;
    void walk(RenderObject o) {
      if (found != null) return;
      if (o is RenderEditable) {
        found = o;
        return;
      }
      o.visitChildren(walk);
    }

    walk(root);
    return found;
  }

  @override
  void initState() {
    super.initState();
    // Rebuild when the input text changes so the send button greys/ungreys.
    widget.controller.addListener(_onTextChanged);
  }

  @override
  @override
  void dispose() {
    _recordControls.dispose();
    _inputScrollCtl.dispose();
    widget.controller.removeListener(_onTextChanged);
    super.dispose();
  }

  void _onTextChanged() => setState(() {});
  void _toggleAttach() {
    setState(() {
      _attachOpen = !_attachOpen;
    });
  }

  void _closeAttach() {
    if (_attachOpen) {
      setState(() {
        _attachOpen = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final isMobile =
        defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android;

    Widget? attachmentsWidget;
    final chips =
        widget.pendingDocs.isNotEmpty || widget.extraAttachments.isNotEmpty;
    final images = widget.pendingImages.length + widget.readingImages;
    if (images > 0 || chips) {
      attachmentsWidget = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (images > 0)
            SizedBox(
              // The thumbnails hold their buttons' overhang, so they sit
              // 24 px apart with no separator (REG-238).
              height: PendingAttachmentThumb.height + 2 * AppSpacing.sm,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                clipBehavior: Clip.none,
                // No left padding: the photos start at the file chips' edge
                // (CHAT-33.2); the right one keeps the last photo off the
                // edge when the row scrolls.
                padding: const EdgeInsets.only(
                  right: AppSpacing.sm,
                  top: AppSpacing.sm,
                  bottom: AppSpacing.sm,
                ),
                itemCount: images,
                itemBuilder: (context, i) => i < widget.pendingImages.length
                    ? PendingAttachmentThumb(
                        key: ValueKey(widget.pendingImages[i]),
                        fileId: widget.pendingImages[i],
                        number: i + 1,
                        onRemove: () =>
                            widget.onRemoveImage(widget.pendingImages[i]),
                        onReplace: widget.onReplaceImage,
                      )
                    : PendingAttachmentProgress(number: i + 1),
              ),
            ),
          if (images > 0 && chips) const SizedBox(height: AppSpacing.sm),
          if (chips)
            Wrap(
              spacing: AppSpacing.xs,
              runSpacing: AppSpacing.xs,
              children: [
                for (final d in widget.pendingDocs)
                  Chip(
                    avatar: const Icon(AppIcons.attachFile, size: 16),
                    label: Text(
                      d.name.isEmpty ? l10n.chatAttachmentUnnamed : d.name,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onDeleted: () => widget.onRemoveDoc(d.fileId),
                    deleteButtonTooltipMessage: l10n.removeNamed(
                      d.name.isEmpty ? l10n.chatAttachmentUnnamed : d.name,
                    ),
                    backgroundColor: theme.colorScheme.surface,
                    side: BorderSide(color: theme.colorScheme.outlineVariant),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.sm),
                    ),
                  ),
                ...widget.extraAttachments,
              ],
            ),
        ],
      );
    }

    // A reply in progress leaves attaching open, so the next message can be
    // prepared while reading it; only the model's capabilities grey options.
    final bool anyEnabled =
        widget.canAttach ||
        widget.canAttachDoc ||
        widget.extraAttachOptions.any((o) => o.enabled);

    // Auto-close if nothing can be attached.
    if (!anyEnabled && _attachOpen) {
      _attachOpen = false;
    }

    final List<ComposerAttachmentOption> panelOptions = [];
    // Photo is always shown; greyed out when the model lacks vision support.
    panelOptions.add(
      ComposerAttachmentOption(
        icon: AppIcons.attachPhoto,
        label: l10n.chatAttachPhoto,
        enabled: widget.canAttach,
        disabledHint: l10n.chatNoVisionSupport,
        onTap: () {
          _closeAttach();
          widget.onAttach();
        },
      ),
    );
    if (isMobile) {
      panelOptions.add(
        ComposerAttachmentOption(
          icon: AppIcons.attachCamera,
          label: l10n.chatAttachCamera,
          enabled: widget.canAttach,
          disabledHint: l10n.chatNoVisionSupport,
          onTap: () {
            _closeAttach();
            widget.onCamera();
          },
        ),
      );
    }
    // File takes text files for any model; PDFs and video are checked on pick.
    panelOptions.add(
      ComposerAttachmentOption(
        icon: AppIcons.attachFile,
        label: l10n.chatAttachFile,
        enabled: widget.canAttachDoc,
        onTap: () {
          _closeAttach();
          widget.onAttachDoc();
        },
      ),
    );
    for (final option in widget.extraAttachOptions) {
      panelOptions.add(
        ComposerAttachmentOption(
          icon: option.icon,
          label: option.label,
          enabled: option.enabled,
          disabledHint: option.disabledHint,
          onTap: () {
            _closeAttach();
            option.onTap();
          },
        ),
      );
    }

    final iconColor = anyEnabled
        ? context.appSecondaryText
        : context.appSecondaryText.withValues(alpha: 0.4);

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          AppSpacing.sm,
          0,
          AppSpacing.sm,
          widget.foldFootGap ? 0 : KeyboardFold.footGap,
        ),
        child: ComposerShell(
          drop: widget.drop,
          panel: ValueListenableBuilder<Widget?>(
            valueListenable: _recordControls,
            builder: (context, controls, _) {
              // Recording controls take the panel while dictating; otherwise the
              // attachment panel. Same expand + fade animation for both.
              final showRecording = controls != null;
              final showAttach = _attachOpen && !showRecording;
              return AnimatedSize(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOutCubic,
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOut,
                  opacity: (showRecording || showAttach) ? 1.0 : 0.0,
                  child: showRecording
                      ? Padding(
                          padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: controls,
                          ),
                        )
                      : showAttach
                      ? ComposerAttachmentPanel(options: panelOptions)
                      : const SizedBox(width: double.infinity, height: 0),
                ),
              );
            },
          ),
          attachments: attachmentsWidget,
          leadingActions: [
            IconButton(
              icon: AnimatedRotation(
                turns: _attachOpen ? 0.125 : 0.0, // 45 degrees to make an X
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOut,
                child: Icon(AppIcons.addAttachment, color: iconColor),
              ),
              onPressed: anyEnabled ? _toggleAttach : null,
              tooltip: _attachOpen
                  ? l10n.chatCloseAttachmentMenu
                  : l10n.chatAddAttachment,
            ),
            MicButton(
              controller: widget.controller,
              enabled: widget.canSend && !widget.sending,
              controlsNotifier: _recordControls,
              onRevealCaret: _revealComposerCaret,
            ),
          ],
          textField: GrowingInputField(
            key: _inputFieldKey,
            controller: widget.controller,
            scrollController: _inputScrollCtl,
            focusNode: widget.focusNode,
            enabled: true,
            flat: true,
            fontSize: ref.watch(uiTextSizeProvider),
            hintText: widget.hintText ?? l10n.chatComposerHint,
            oneLineHint: widget.foldFootGap,
            onSubmitted:
                widget.canSend && !widget.sending && widget.readingImages == 0
                ? (_) {
                    _closeAttach();
                    widget.onSend();
                  }
                : null,
          ),
          actions: [
            StopFocusHandoff(
              child: widget.sending
                  ? CircleStopButton(
                      onStop: widget.onStop,
                      diameter: kPrimaryActionSize,
                    )
                  : Builder(
                      builder: (context) {
                        // Enabled when a model is set AND there's something to send
                        // (text or an attachment). Empty input greys the button.
                        final hasContent =
                            widget.controller.text.trim().isNotEmpty ||
                            widget.pendingImages.isNotEmpty ||
                            widget.pendingDocs.isNotEmpty ||
                            widget.extraAttachments.isNotEmpty;
                        // A photo still being read holds it, so the
                        // message can't go without it (CHAT-62 A).
                        final canSend =
                            widget.canSend &&
                            hasContent &&
                            widget.readingImages == 0;
                        return IconButton.filled(
                          onPressed: canSend
                              ? () {
                                  _closeAttach();
                                  widget.onSend();
                                }
                              : null,
                          tooltip: l10n.actionSend,
                          icon: const Icon(AppIcons.send),
                          style: IconButton.styleFrom(
                            minimumSize: const Size.square(kPrimaryActionSize),
                            backgroundColor: canSend
                                ? context.appAccent
                                : context.appSurface,
                            foregroundColor: canSend
                                ? Theme.of(context).colorScheme.onPrimary
                                : context.appSecondaryText,
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A photo still being read for a message box: a tile of a thumbnail's
/// [size] with a ring turning in it, where the photo shows once it is
/// added, and the thumbnail's room around it for its buttons; named for a
/// screen reader by its [number], its place in the row. Send waits for it
/// (owner, 2026-11-30, CHAT-62 A).
class PendingAttachmentProgress extends StatelessWidget {
  const PendingAttachmentProgress({
    super.key,
    required this.number,
    this.size = PendingAttachmentThumb.imageSize,
  });

  final int number;
  final double size;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(
        top: PendingAttachmentThumb.buttonOverhang,
        right: PendingAttachmentThumb.buttonOverhang,
        bottom: PendingAttachmentThumb.buttonOverhang,
      ),
      child: Semantics(
        label: AppLocalizations.of(context).addingImageNumbered(number),
        child: ExcludeSemantics(
          child: Container(
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            child: const SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(strokeWidth: 3),
            ),
          ),
        ),
      ),
    );
  }
}

/// An attached image rendered inline inside a message bubble.
///
/// Drawn from its attachment ([AttachmentImage]): the image cache keeps the
/// decoded thumbnail under the attachment's id and size, not a copy of its
/// file, and a chat opened again reuses it without reading the file
/// (CHAT-52). The file is read for the viewer when it opens.
class MessageImage extends ConsumerWidget {
  const MessageImage({super.key, required this.fileId});
  final String fileId;

  Future<void> _open(BuildContext context, WidgetRef ref) async {
    final store = ref.read(attachmentStoreProvider);
    final bytes = await store.bytesOf(fileId);
    final attachment = await store.metadata(fileId);
    if (bytes == null || attachment == null || !context.mounted) return;
    await ImageViewerPage.show(context, bytes, mimeType: attachment.mime);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Fixed footprint so the item's height never changes as the image loads —
    // placeholder and loaded image occupy the exact same box.
    final placeholder = ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.sm),
      child: SizedBox(
        width: 200,
        height: 200,
        child: Image(
          // Its shorter side at the box's 200 px × DPR: the box crops it.
          image: AttachmentImage.cover(
            ref.read(attachmentStoreProvider),
            fileId,
            (200 * MediaQuery.devicePixelRatioOf(context)).round(),
          ),
          excludeFromSemantics: true,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => placeholder,
          // Tap, or Enter or Space, opens it full-screen, the same viewer
          // Draw uses. Only once it shows — there's nothing to open before.
          frameBuilder: (context, child, frame, _) => frame == null
              ? placeholder
              : ImageViewerButton(
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  onOpen: () => _open(context, ref),
                  child: child,
                ),
        ),
      ),
    );
  }
}

/// A sent message's pictures and files, as Chat and the Workshop
/// show them (AGT-40.3, AGT-40.4): the pictures in a row that wraps, then the
/// files as small chips in another, 4 px apart. The last row is 4 px above
/// what follows, and ends the bubble's content with no gap when [followed] is
/// false (owner, 2026-11-14, CHAT-36.1 A), so a prompt of only pictures or
/// files has its bubble's padding above and below it.
class MessageAttachments extends StatelessWidget {
  const MessageAttachments({
    super.key,
    required this.imageFileIds,
    required this.docFiles,
    required this.followed,
  });

  final List<String> imageFileIds;
  final List<DocAttachment> docFiles;

  /// Whether anything is drawn under the attachments in the bubble.
  final bool followed;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (imageFileIds.isNotEmpty)
          Padding(
            padding: EdgeInsets.only(
              bottom: docFiles.isNotEmpty || followed ? AppSpacing.xs : 0,
            ),
            child: Wrap(
              spacing: AppSpacing.xs,
              runSpacing: AppSpacing.xs,
              children: [
                for (final fileId in imageFileIds) MessageImage(fileId: fileId),
              ],
            ),
          ),
        if (docFiles.isNotEmpty)
          Padding(
            padding: EdgeInsets.only(bottom: followed ? AppSpacing.xs : 0),
            child: FileChips([for (final d in docFiles) d.name]),
          ),
      ],
    );
  }
}

/// A small thumbnail of a pending attachment with a remove (×) badge.
///
/// Its × and pencil discs are centred on the picture's top-right and
/// bottom-right corners with their 48 px targets hanging outside it, as on
/// Draw's reference pictures (REG-238); the thumbnail holds room for that
/// overhang ([buttonOverhang] above, right and below).
///
/// Drawn from its attachment ([AttachmentImage]), as a sent picture is: the
/// image cache keeps the thumbnail under the attachment's id and size, not a
/// copy of its file, and the box built again reuses it (CHAT-52). The file
/// is read for the annotation editor when Annotate is pressed.
class PendingAttachmentThumb extends ConsumerWidget {
  const PendingAttachmentThumb({
    super.key,
    required this.fileId,
    required this.number,
    required this.onRemove,
    this.onReplace,
  });

  /// Room around the picture for its corner buttons' targets: half a 48 px
  /// target, so a disc centred on a corner keeps its whole target.
  static const double buttonOverhang = kMinInteractiveDimension / 2;

  /// The picture's side.
  static const double imageSize = 56;

  /// The whole thumbnail's height, the overhang included.
  static const double height = imageSize + 2 * buttonOverhang;

  final String fileId;

  /// The thumbnail's place in its row, counting from 1: the remove button
  /// names the image by it, as the images have no names.
  final int number;
  final VoidCallback onRemove;

  /// Called after annotating: saves the marked-up photo and swaps this
  /// pending image's fileId for the new one.
  final void Function(String oldId, String newId)? onReplace;

  Future<void> _annotate(BuildContext context, WidgetRef ref) async {
    final store = ref.read(attachmentStoreProvider);
    final bytes = await store.bytesOf(fileId);
    if (bytes == null || !context.mounted) return;
    // Chat images only support flatten-annotate (no inpainting mask). A
    // full-screen dialog has no edge swipe, so a stroke from the screen's
    // edge draws rather than closing the editor (DRAW-43 A).
    final result = await Navigator.of(context).push<AnnotationResult>(
      MaterialPageRoute<AnnotationResult>(
        fullscreenDialog: true,
        builder: (_) => AnnotationEditor(imageBytes: bytes, allowMask: false),
      ),
    );
    if (result == null) return;
    // The editor gives a full-size PNG; the marked-up photo is stored as a
    // JPEG of at most 2048 px (CHAT-54 line 1) that carries nothing of the
    // photo it marks up, such as where it was taken (owner, 2026-11-27: "we
    // should not copy anything to that photo").
    Uint8List? photo;
    try {
      photo = await compute(annotatedChatImage, result.bytes);
    } on FormatException {
      photo = null;
    }
    if (photo == null ||
        !chatAttachmentAllowed('image/jpeg', photo.length, video: false)) {
      if (context.mounted) {
        Report.info(
          'chat',
          AppLocalizations.of(context).chatAttachmentLimit,
          context: context,
          warning: true,
        );
      }
      return;
    }
    final newId = await store.save(bytes: photo, mime: 'image/jpeg');
    onReplace?.call(fileId, newId);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final placeholder = Container(
      width: imageSize,
      height: imageSize,
      color: theme.colorScheme.surfaceContainerHighest,
    );
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Padding(
          padding: const EdgeInsets.only(
            top: buttonOverhang,
            right: buttonOverhang,
            bottom: buttonOverhang,
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.sm),
            child: Image(
              // Its shorter side at the picture's 56 px × DPR: the square
              // crops it.
              image: AttachmentImage.cover(
                ref.read(attachmentStoreProvider),
                fileId,
                (imageSize * MediaQuery.devicePixelRatioOf(context)).round(),
              ),
              width: imageSize,
              height: imageSize,
              fit: BoxFit.cover,
              // Not read: the placeholder stays.
              errorBuilder: (_, _, _) => placeholder,
              frameBuilder: (_, child, frame, _) =>
                  frame == null ? placeholder : child,
            ),
          ),
        ),
        // Remove (×): its disc centred on the top-right corner.
        Positioned(
          top: 0,
          right: 0,
          child: IconButton(
            tooltip: l10n.removeImageNumbered(number),
            icon: const Icon(AppIcons.close, size: 16),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
            style: IconButton.styleFrom(
              backgroundColor: theme.colorScheme.surface,
              minimumSize: const Size(32, 32),
              tapTargetSize: MaterialTapTargetSize.padded,
              visualDensity: VisualDensity.standard,
            ),
            onPressed: onRemove,
          ),
        ),
        // Annotate (edit): its disc centred on the bottom-right corner.
        if (onReplace != null)
          Positioned(
            bottom: 0,
            right: 0,
            child: IconButton(
              icon: const Icon(AppIcons.annotate, size: 15),
              tooltip: l10n.annotateImageNumbered(number),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
              style: IconButton.styleFrom(
                backgroundColor: theme.colorScheme.surface,
                minimumSize: const Size(32, 32),
                tapTargetSize: MaterialTapTargetSize.padded,
                visualDensity: VisualDensity.standard,
              ),
              onPressed: () => _annotate(context, ref),
            ),
          ),
      ],
    );
  }
}
