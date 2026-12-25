import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/photo_metadata.dart' show uploadImageMime;
import '../../data/attachments/attachment_store.dart';
import '../../data/attachments/attachment_store_provider.dart';
import '../../data/repos/repos_provider.dart';
import '../../domain/entities/provider.dart' as ent;
import '../../domain/llm/message.dart';
import '../../l10n/app_localizations.dart';
import '../../services/notification/notification_service.dart';
import '../../services/notification/report.dart';
import '../../services/settings/ui_font_size_provider.dart';
import '../../ui/app_icons.dart';
import '../../ui/file_picking.dart';
import '../../ui/file_type_groups.dart';
import '../../ui/lost_photos.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/actions_pager_footer.dart';
import '../../ui/widgets/app_markdown.dart';
import '../../ui/widgets/app_text_context_menu.dart';
import '../../ui/widgets/copy_button.dart';
import '../../ui/widgets/dismiss_keyboard.dart';
import '../../ui/widgets/error_presenter.dart' show ErrorContext;
import '../../ui/widgets/file_drop_target.dart';
import '../../ui/widgets/following_list_view.dart';
import '../../ui/widgets/history_drawer_page.dart';
import '../../ui/widgets/image_pick_error.dart';
import '../../ui/widgets/keyboard_fold.dart';
import '../../ui/widgets/message_bubble.dart';
import '../../ui/widgets/open_location.dart';
import '../../ui/widgets/quiet_notice.dart';
import '../../ui/widgets/reasoning_block.dart';
import '../../ui/widgets/searches_block.dart';
import '../../ui/widgets/settings_paths.dart';
import '../../ui/widgets/stop_controls.dart';
import '../../ui/widgets/text_search.dart';
import '../../ui/widgets/thinking_indicator.dart';
import '../../ui/widgets/tool_app_bar_title.dart';
import '../../ui/widgets/top_bar.dart';
import '../../ui/widgets/version_pager.dart';
import '../agents/agent_chat_extras.dart';
import '../models/model_display_name.dart';
import '../models/model_setup_button.dart';
import '../providers/providers_controller.dart';
import '../report/content_report.dart';
import '../sessions/history_drawer.dart';
import '../share/share_conversation.dart';
import '../share/share_page.dart';
import '../tools/tool_hub_return.dart';
import '../voice/read_aloud_button.dart';
import '../voice/voice_status_controller.dart';
import 'chat_attachment_policy.dart';
import 'chat_composer.dart';
import 'chat_controller.dart';
import 'chat_copy_text.dart';
import 'chat_image_picker.dart';
import 'chat_options_bar.dart';
import 'mcp_tool_widgets.dart';

class ChatScreen extends ConsumerStatefulWidget {
  const ChatScreen({super.key});

  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends ConsumerState<ChatScreen> {
  final _inputCtl = TextEditingController();
  final _inputFocus = FocusNode();
  final _listCtl = FollowingListController();

  /// The header's keyboard fold (see build), with the footer's key: the
  /// gap, notices and message box below the conversation keep their state
  /// (focus, a recording) as a short window moves them into the
  /// conversation's page, and as the conversation starts or clears.
  late final _fold = KeyboardFold(input: _inputFocus, onChanged: _refold);

  /// The empty page's Providers & models button, measured for the setup's
  /// fold of the model row (see build).
  final _setupKey = GlobalKey();

  // Pending image attachments (fileIds saved to AttachmentStore) to send with
  // the next message.
  final _pendingImages = <String>[];
  // Pending document attachments (pdf/text/video/...) for the next message.
  final _pendingDocs = <DocAttachment>[];

  /// The attachment store, kept from its first use (every photo in the box
  /// was saved through it), so a marked-up copy saved after the screen
  /// closed is still discarded ([_replacePendingImage]).
  AttachmentStore? _store;
  AttachmentStore get _attachments {
    final AttachmentStore store = _store ?? ref.read(attachmentStoreProvider);
    return _store = store;
  }

  @override
  void initState() {
    super.initState();
    _listCtl.searchBarHeight.addListener(_refold);
    listenForLostPhotos(
      ref,
      tool: LostPhotoTool.chat,
      mounted: () => mounted,
      use: _addLostPhotos,
    );
  }

  /// Where the camera's or photo picker's photos go: this chat's message
  /// box, noted on Android while the picker is open (PLAT-41 A).
  LostPhotoPlace _photoPlace() {
    final chat = ref.read(chatControllerProvider);
    return LostPhotoPlace(
      LostPhotoTool.chat,
      session: ref.read(chatControllerProvider.notifier).currentSessionId,
      empty: chat.messages.isEmpty,
      incognito: chat.incognito,
    );
  }

  /// Photos the camera or photo picker handed back after Android ended Buddy
  /// on their way to a chat's message box (owner, 2026-11-30, PLAT-41 A):
  /// a saved chat opens again and takes them, a new chat with nothing sent
  /// is a new chat again; as a pick adds them, once the chat has its model.
  /// A chat that is gone says so.
  Future<void> _addLostPhotos(LostPhotos photos) async {
    final place = photos.place;
    final ctl = ref.read(chatControllerProvider.notifier);
    final session = place.session;
    final saved =
        session != null &&
        await ref.read(sessionRepoProvider).sessionById(session) != null;
    if (!mounted) return;
    if (saved) {
      if (ctl.currentSessionId != session) await ctl.openSession(session);
    } else if (place.empty && !place.incognito) {
      if (ref.read(chatControllerProvider).messages.isNotEmpty) {
        ctl.newSession();
      }
    } else {
      reportLostPhotosNotAdded(
        ref.read(notificationServiceProvider.notifier),
        AppLocalizations.of(context),
      );
      return;
    }
    await _untilModel();
    if (!mounted) return;
    await _addImages(photos.files, photoLibrary: true);
  }

  /// Waits, a few seconds at most, for the model list and the chat's model:
  /// at launch the model row picks one once the list is read.
  Future<void> _untilModel() async {
    try {
      await ref.read(providersControllerProvider.future);
    } on Object {
      // The photo is refused as a pick is, with the remedy.
    }
    for (var wait = 0; wait < 50; wait++) {
      if (!mounted || ref.read(chatControllerProvider).modelRef != null) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  @override
  void dispose() {
    _listCtl.searchBarHeight.removeListener(_refold);
    _listCtl.dispose();
    _fold.dispose();
    _inputCtl.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  void _refold() {
    if (mounted) setState(() {});
  }

  /// How many photos are being read for the box: each shows as a tile with
  /// a ring until it is added or refused, and Send waits for them (owner,
  /// 2026-11-30, CHAT-62 A).
  int _readingPhotos = 0;

  void _reading(int change) {
    if (!mounted || change == 0) return;
    setState(() => _readingPhotos = math.max(0, _readingPhotos + change));
  }

  void _send() {
    final text = _inputCtl.text;
    if (_readingPhotos > 0) return;
    if (text.trim().isEmpty && _pendingImages.isEmpty && _pendingDocs.isEmpty) {
      return;
    }
    final images = List<String>.from(_pendingImages);
    _inputCtl.clear();
    setState(() => _pendingImages.clear());
    // Sending is an explicit "show me the latest" action: re-arm auto-follow
    // so the new turn + its streamed response stay pinned to the bottom.
    _listCtl.armAutoFollow();
    ref
        .read(chatControllerProvider.notifier)
        .send(
          text,
          imageFileIds: images,
          docFiles: List<DocAttachment>.from(_pendingDocs),
        );
    setState(() => _pendingDocs.clear());
  }

  Future<void> _pickDocument() async {
    var files = const <XFile>[];
    var coming = 0;
    try {
      files = await pickFiles(
        chatFileTypes(),
        AppLocalizations.of(context).fileFilterDocuments,
        settings: ref.read(settingsRepoProvider),
        limit: chatDocumentBytesLimit,
      );
      // A picture, which File lists on Android, is added as a photo is, its
      // details kept when it goes as it is (owner, 2026-11-27, ANDROID-LOC B;
      // a remade one has none, PHOTO-DETAILS-UNREAD B); each shows as a
      // tile until it is added (CHAT-62 A).
      coming = files.where((f) => chatFileIsPicture(f.name)).length;
      _reading(coming);
      for (final file in files) {
        if (!mounted) return;
        if (chatFileIsPicture(file.name)) {
          coming--;
          await _addImages([file], photoLibrary: true, counted: true);
        } else {
          await _addDocuments([file]);
        }
      }
    } catch (error, stack) {
      _attachmentError(error, stack);
    } finally {
      _reading(-coming);
      await deletePickedCopies(files);
    }
  }

  Future<void> _addDocuments(List<XFile> files) async {
    final store = _attachments;
    for (final f in files) {
      if (!mounted) return;
      final mime = docMimeForName(f.name);
      if (!_takes(chatDocumentKindOf(mime))) continue;
      if (!chatAttachmentAllowed(
        mime,
        await f.length(),
        video: _selectedModelCaps()?.video ?? false,
      )) {
        _unsupportedAttachment();
        continue;
      }
      final id = await store.save(bytes: await f.readAsBytes(), mime: mime);
      if (!mounted) {
        await store.discardIfUnreferenced(id);
        return;
      }
      setState(() => _pendingDocs.add(DocAttachment(id, mime, f.name)));
    }
  }

  // A staged attachment has no reference yet, so a GLOBAL orphan sweep would
  // also delete the OTHER staged files. Only the one removed is discarded.
  Future<void> _removePendingDoc(String fileId) async {
    setState(() => _pendingDocs.removeWhere((d) => d.fileId == fileId));
    await _attachments.discardIfUnreferenced(fileId);
  }

  Future<void> _takePhoto() async {
    XFile? photo;
    try {
      photo = await pickingPhotosFor(
        ref.read(settingsRepoProvider),
        _photoPlace,
        takeChatPhoto,
      );
      if (!mounted || photo == null) return;
      await _addImages([photo], photoLibrary: true);
    } catch (error, stack) {
      _attachmentError(error, stack);
    } finally {
      await deletePhotoCopies([photo]);
    }
  }

  Future<void> _pickImage() async {
    final l10n = AppLocalizations.of(context);
    final mobile =
        defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
    var photos = const <XFile>[];
    // The photos the picker says are coming, shown as tiles while it copies
    // them: on an iPhone how many, on Android one for them all (CHAT-62 A,
    // BD-CHAT-62 B).
    var announced = 0;
    try {
      if (mobile) {
        final picked = await pickingPhotosFor(
          ref.read(settingsRepoProvider),
          _photoPlace,
          () => pickChatImages(
            onPicked: (count) {
              announced += count;
              _reading(count);
            },
          ),
        );
        photos = picked.files;
        // The tiles stand for the photos handed over from here on.
        _reading(photos.length - announced);
        announced = 0;
        await _addImages(photos, photoLibrary: true, counted: true);
        _photosNotLoaded(picked.notLoaded);
      } else {
        await _addImages(
          await chooseOpenFiles(
            settings: ref.read(settingsRepoProvider),
            acceptedTypeGroups: [
              FileTypeGroups.labeled(
                FileTypeGroups.images,
                l10n.fileFilterImages,
              ),
            ],
          ),
        );
      }
    } catch (error, stack) {
      _attachmentError(error, stack);
    } finally {
      _reading(-announced);
      await deletePhotoCopies(photos);
    }
  }

  /// Adds [files] to the box as photos. Each shows as a tile with a ring
  /// until it is added or refused, and Send waits for it (owner,
  /// 2026-11-30, CHAT-62 A): counted here, or by the caller when
  /// [counted], which showed them from the moment it knew of them.
  Future<void> _addImages(
    List<XFile> files, {
    bool photoLibrary = false,
    bool counted = false,
  }) async {
    var coming = files.length;
    if (!counted) _reading(coming);
    try {
      if (!_takes(ChatAttachmentKind.photo)) return;
      final store = _attachments;
      for (final file in files) {
        if (!mounted) return;
        try {
          final Uint8List bytes;
          try {
            if (!photoLibrary && await file.length() > 32 * 1024 * 1024) {
              _unsupportedAttachment();
              continue;
            }
            bytes = photoLibrary
                ? await readChatImage(file)
                : await compute(normalizeChatImage, await file.readAsBytes());
          } on FormatException {
            _unsupportedAttachment();
            continue;
          }
          // The picture as chosen, or the JPEG made of it (owner, 2026-11-27).
          final mime = uploadImageMime(bytes, 'image/jpeg');
          if (!chatAttachmentAllowed(mime, bytes.length, video: false)) {
            _unsupportedAttachment();
            continue;
          }
          final id = await store.save(bytes: bytes, mime: mime);
          if (!mounted) {
            await store.discardIfUnreferenced(id);
            return;
          }
          setState(() => _pendingImages.add(id));
        } finally {
          coming--;
          _reading(-1);
        }
      }
    } finally {
      _reading(-coming);
    }
  }

  /// The shared capability-first check: reports the missing capability and
  /// its remedy, and is false, when the selected model can't take [kind].
  bool _takes(ChatAttachmentKind kind) {
    if (!mounted) return false;
    final refusal = chatAttachmentRefusal(
      AppLocalizations.of(context),
      _selectedModelCaps(),
      kind,
    );
    if (refusal == null) return true;
    Report.info('chat', refusal, widgetRef: ref, warning: true);
    return false;
  }

  void _unsupportedAttachment() {
    if (!mounted) return;
    Report.info(
      'chat',
      AppLocalizations.of(context).chatAttachmentLimit,
      widgetRef: ref,
      warning: true,
    );
  }

  /// Says how many picked photos couldn't be loaded, once the others are
  /// added (owner, 2026-11-30, CHAT-65.6 A).
  void _photosNotLoaded(int count) {
    if (!mounted || count == 0) return;
    Report.info(
      'chat',
      AppLocalizations.of(context).chatPhotosNotLoaded(count),
      widgetRef: ref,
      warning: true,
    );
  }

  void _attachmentError(Object error, StackTrace stack) {
    if (!mounted) return;
    if (error is FormatException) {
      _unsupportedAttachment();
    } else {
      reportImagePickError(
        context,
        ref,
        'chat',
        ErrorContext.chat,
        error,
        stack,
      );
    }
  }

  Future<void> _dropFiles(List<XFile> files) async {
    // The photos dropped or pasted show as tiles from the start (CHAT-62 A).
    var coming = files
        .where((f) => chatAttachmentKindOf(f.name) == ChatAttachmentKind.photo)
        .length;
    _reading(coming);
    try {
      for (final file in files) {
        if (!mounted) return;
        try {
          switch (chatAttachmentKindOf(file.name)) {
            case ChatAttachmentKind.photo:
              coming--;
              await _addImages([file], counted: true);
            case ChatAttachmentKind.text ||
                ChatAttachmentKind.document ||
                ChatAttachmentKind.video:
              await _addDocuments([file]);
            case null:
              _unsupportedAttachment();
          }
        } catch (error, stack) {
          _attachmentError(error, stack);
        }
      }
    } finally {
      _reading(-coming);
    }
  }

  Future<void> _removePendingImage(String fileId) async {
    setState(() => _pendingImages.remove(fileId));
    // Not yet referenced by a message; delete just this attachment.
    await _attachments.discardIfUnreferenced(fileId);
  }

  /// Swaps a pending image for its annotated version (preserving position).
  /// Swaps a pending photo for its marked-up copy, once that is saved. A
  /// photo removed or sent while the copy was made is no longer pending:
  /// the copy is discarded and the box left as it is (CHAT-56).
  Future<void> _replacePendingImage(String oldId, String newId) async {
    if (!mounted) {
      await _store?.discardIfUnreferenced(newId);
      return;
    }
    if (!_pendingImages.contains(oldId)) {
      await _attachments.discardIfUnreferenced(newId);
      return;
    }
    setState(() {
      _pendingImages[_pendingImages.indexOf(oldId)] = newId;
    });
    await _attachments.discardIfUnreferenced(oldId);
  }

  /// True if the currently-selected model declares vision capability.
  bool _selectedModelSupportsVision() => _selectedModelCaps()?.vision ?? false;

  ent.ModelCapabilities? _selectedModelCaps() {
    final modelRef = ref.read(chatControllerProvider).modelRef;
    if (modelRef == null) return null;
    final slash = modelRef.indexOf('/');
    if (slash < 0) return null;
    final modelId = modelRef.substring(slash + 1);
    final data = ref.read(providersControllerProvider).asData?.value;
    return data?.models.where((m) => m.id == modelId).firstOrNull?.caps;
  }

  /// Id of the assistant message we last observed STREAMING, so we only
  /// auto-read a message whose streaming→done transition we actually witnessed
  /// (not a pre-existing message loaded from history).
  String? _streamingAssistantId;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final state = ref.watch(chatControllerProvider);
    final ctl = ref.read(chatControllerProvider.notifier);
    final themeFontSize = ref.watch(uiTextSizeProvider);
    final hasOutline = state.messages.any((m) => m.role == Role.user);
    // The replies before the first prompt (a summary chat's first message),
    // which Retry has nothing to ask again for (CHAT-57.5 A).
    final unprompted = {
      for (final m in state.messages.takeWhile((m) => m.role != Role.user))
        m.id,
    };
    // A Chat page pushed over the Tools hub (Chat not on the bar, e.g. the
    // window is so short that everything overflowed) has a back button.
    final showBack = isPushedToolPage(context);

    // Auto-read: fire ONLY when a message we saw streaming transitions to done
    // (a freshly-generated response), never on history load.
    ref.listen(chatControllerProvider, (_, next) {
      final streaming = next.messages
          .where((m) => m.role == Role.assistant && m.streaming)
          .firstOrNull;
      if (streaming != null) {
        _streamingAssistantId = streaming.id;
        return;
      }
      final completed = next.messages
          .where((m) => m.id == _streamingAssistantId)
          .firstOrNull;
      _streamingAssistantId = null;
      if (completed != null &&
          !completed.incomplete &&
          completed.error == null &&
          completed.text.trim().isNotEmpty) {
        ref
            .read(voiceStatusProvider.notifier)
            .maybeAutoRead(completed.id, completed.text);
      }
    });

    // Send and Retry/Continue of the last reply follow the end. Rewriting an
    // earlier reply stays where the reader is; send() also arms directly.
    ref.listen(chatControllerProvider.select((s) => s.sending), (prev, now) {
      if (now != true || prev == true) return;
      final messages = ref.read(chatControllerProvider).messages;
      if (messages.isEmpty ||
          messages.last.streaming ||
          messages.last.role == Role.user) {
        _listCtl.armAutoFollow();
      }
    });

    // The selected agent was deleted elsewhere: the controller falls back to
    // no agent, and the chat says so once (design §7.7).
    ref.listen(chatControllerProvider.select((s) => s.agentDeletedAt), (
      prev,
      now,
    ) {
      if (now != null && now != prev) {
        Report.info('chat', l10n.agentDeletedNotice, widgetRef: ref);
      }
    });

    return LayoutBuilder(
      builder: (context, constraints) {
        // The shell's rail consumes window width; fit to this Chat panel.
        final isNarrow = constraints.maxWidth < 600;
        ToolHeaderBars header({required bool foldedModel}) => ToolHeaderBars(
          themeFontSize: themeFontSize,
          textScaler: MediaQuery.textScalerOf(context),
          configBar: _ChatCapabilityBar(compact: isNarrow),
          modelBar: const _ModelSwitcher(),
          inToolbar: true,
          foldedConfig: isNarrow,
          foldedModel: foldedModel,
          historyIndex: showBack ? 1 : 0,
          leadingActions: [
            if (showBack) const ToolBackButton(),
            Builder(
              builder: (context) => TopBarIconButton(
                tooltip: l10n.chatHistory,
                icon: const Icon(AppIcons.history),
                onPressed: () {
                  // Drop focus before the drawer's search can restore the keyboard.
                  _inputFocus.unfocus();
                  Scaffold.of(context).openDrawer();
                },
              ),
            ),
            TopBarIconButton(
              tooltip: l10n.chatNewChat,
              icon: const Icon(AppIcons.newChat),
              onPressed: ctl.newSession,
            ),
          ],
          secondaryLeading: TopBarIconButton(
            tooltip: state.incognito
                ? l10n.chatIncognitoOn
                : l10n.chatIncognito,
            icon: Icon(
              state.incognito ? AppIcons.incognitoActive : AppIcons.incognito,
            ),
            color: state.incognito
                ? Theme.of(context).colorScheme.primary
                : null,
            onPressed: () => ctl.setIncognito(!state.incognito),
          ),
          secondaryTrailing: const StopFocusHandoff(
            child: _VoiceStatusButton(),
          ),
          trailingActions: [
            FollowingListSearchButton(
              controller: _listCtl,
              enabled: state.messages.isNotEmpty,
            ),
            TopBarIconButton(
              tooltip: l10n.chatOutline,
              icon: const Icon(AppIcons.outline),
              // The empty outline is still reachable.
              color: hasOutline
                  ? null
                  : Theme.of(
                      context,
                    ).colorScheme.onSurfaceVariant.withValues(alpha: 0.4),
              onPressed: _listCtl.showOutline,
            ),
          ],
        );

        final room = threeConversationLines(context, themeFontSize);
        // With an on-screen keyboard up for the box or Search, in a window
        // too short for the whole header, three lines of the conversation
        // and the box, the model row folds (with Incognito and the voice
        // status), and the toolbar too where the page still can't show the
        // box's field whole, as on a 360 px phone on its side (coordinator,
        // 2026-11-10; [KeyboardFold], which Draw and the Workshop
        // share). The shell gives this panel the height above the
        // keyboard without its inset; a page pushed over the shell still
        // has it.
        final page =
            constraints.maxHeight -
            MediaQuery.viewInsetsOf(context).bottom -
            MediaQuery.paddingOf(context).top;
        // While Search is open in a window too short to show a line of the
        // conversation under its bar (a phone on its side), the model row
        // folds the same way, and the toolbar too if that still isn't enough;
        // both return when Search closes or the room comes back
        // (coordinator, 2026-11-11). With the keyboard up for Search, that
        // keeps the search field above it.
        final line = room / 3;
        final fullHeader = header(foldedModel: false).preferredSize.height;
        final foldedHeader = header(foldedModel: true).preferredSize.height;
        // Before the first message and without a model, the model row folds
        // too (with Incognito and the voice status, of no use until a model
        // is added) where the strip above the box can't show the setup's
        // Providers & models button whole, as on a 568×320 phone on its side
        // with gesture or three-button navigation, and the page stays one
        // page then, so the room the fold frees can't move the setup into
        // its own box, top first, the button below the box's foot, as at
        // 568×340 with three-button navigation; with a model nothing folds
        // for it (owner, 2026-11-12, REG-247.22).
        final foldForFieldOrSearch =
            _fold.foldsRows(
              context,
              page: page,
              header: fullHeader,
              room: room,
            ) ||
            _listCtl.searchLeavesNoLine(page - fullHeader, line);
        final foldForSetup =
            !foldForFieldOrSearch &&
            state.messages.isEmpty &&
            state.modelRef == null &&
            _fold.foldsRowsForSetup(
              page: page,
              header: fullHeader,
              setup: _setupKey,
            );
        final foldModel = foldForFieldOrSearch || foldForSetup;
        final keyboardFoldsToolbar = _fold.foldsToolbar(
          context,
          page: page,
          header: foldedHeader,
          rowsFolded: foldModel,
        );
        final foldToolbar =
            keyboardFoldsToolbar ||
            _listCtl.searchLeavesNoLine(page - foldedHeader, line);
        // Where even that leaves the field cut (568×320 at OS text ×2 and
        // Text size 20), the gap under the box folds last (coordinator,
        // 2026-11-11).
        final foldFootGap = _fold.foldsFootGap(
          context,
          page: page,
          toolbarFolded: keyboardFoldsToolbar,
        );
        final headerBars = header(foldedModel: foldModel);

        // Below the conversation, or at the foot of the one page it makes
        // with the conversation on a window too short for three lines of it.
        final footer = _fold.footer(
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: AppSpacing.sm),
              // The message box's 8 px sides and centred lines, so a note
              // that wraps keeps its edges and its shape (XC-50.5).
              if (state.incognito)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm,
                  ),
                  child: QuietNotice(
                    text: l10n.chatIncognitoBanner,
                    icon: AppIcons.incognitoActive,
                    textAlign: TextAlign.center,
                  ),
                ),
              if (state.summaryBatches != null)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm,
                  ),
                  child: QuietNotice(
                    text: l10n.chatSummaryProgress(state.summaryBatches!),
                    icon: AppIcons.keepContext,
                    textAlign: TextAlign.center,
                  ),
                ),
              ChatInputBar(
                controller: _inputCtl,
                focusNode: _inputFocus,
                sending: state.sending,
                canSend: state.modelRef != null,
                onSend: _send,
                onStop: ctl.stop,
                onAttach: _pickImage,
                onCamera: _takePhoto,
                pendingImages: _pendingImages,
                readingImages: _readingPhotos,
                onRemoveImage: _removePendingImage,
                onReplaceImage: _replacePendingImage,
                canAttach: _selectedModelSupportsVision(),
                onAttachDoc: _pickDocument,
                pendingDocs: _pendingDocs,
                onRemoveDoc: _removePendingDoc,
                canAttachDoc: state.modelRef != null,
                // Attaching stays open during a reply (the next message can
                // be prepared); without a model there is nothing to take it.
                drop: FileDropHandler(
                  hint: l10n.fileDropAttachmentsHint,
                  enabled: state.modelRef != null,
                  onFiles: _dropFiles,
                  onError: _attachmentError,
                ),
                foldFootGap: foldFootGap,
              ),
            ],
          ),
        );

        return Scaffold(
          drawer: const HistoryDrawer(),
          // On a pushed page the left edge swipes back, and where Android
          // takes the edge for its Back gesture Back wins; History opens
          // from its button there.
          drawerEnableOpenDragGesture:
              !showBack && historyDrawerEdgeDrag(context),
          appBar: AppBar(
            automaticallyImplyLeading: false,
            titleSpacing: 0,
            toolbarHeight: foldToolbar ? 0 : kToolbarHeight,
            // Kept, with its buttons' state, while folded, and laid out at
            // its own height there, out of sight.
            flexibleSpace: Visibility(
              visible: !foldToolbar,
              maintainState: true,
              child: OverflowBox(
                alignment: Alignment.topCenter,
                maxHeight: double.infinity,
                child: SafeArea(child: headerBars),
              ),
            ),
            bottom: foldToolbar
                ? const PreferredSize(
                    preferredSize: Size.zero,
                    child: SizedBox.shrink(),
                  )
                : headerBars.toolbarBottom,
          ),
          body: DismissKeyboard(
            child: Focus(
              focusNode: _fold.scope,
              child: state.messages.isEmpty
                  ? EmptyConversationPage(
                      footer: footer,
                      room: room,
                      onePage: foldForSetup,
                      placeholder: (minHeight) => _EmptyState(
                        setupKey: _setupKey,
                        minHeight: minHeight,
                      ),
                    )
                  : FollowingListView<ChatMessage>(
                      conversationId: ctl.currentSessionId,
                      controller: _listCtl,
                      items: state.messages,
                      idOf: (m) => m.id,
                      // Only user prompts are Outline landmarks.
                      outlineOf: (m) => m.role == Role.user ? m.text : null,
                      // What each bubble shows: a prompt as typed, a reply as
                      // markdown with its code blocks folded, and nothing of a
                      // reply the user hid.
                      // Citations join the key: they change what counts as
                      // text ([n] badges), and can arrive after the text.
                      searchSourceOf: (m) =>
                          '${m.role.name}:${m.hidden}:${m.citations.keys.join(',')}:${m.text}',
                      searchTextOf: (m) => m.role == Role.user
                          ? SearchText([m.text])
                          : m.hidden
                          ? const SearchText([])
                          : markdownSearchText(
                              m.text,
                              collapsibleCodeBlocks: true,
                              // The same numbers the bubble badges, so search
                              // never counts a badge as text (REG-01).
                              citationNumbers: m.citations.keys.toSet(),
                            ),
                      itemBuilder: (context, m, flash) => _MessageBubble(
                        message: m,
                        flash: flash,
                        retry: !unprompted.contains(m.id),
                      ),
                      // A prompt's bubble draws 8 px down its row, a reply
                      // (or the line of a hidden one) 16 (REG-312.6 A).
                      leadingMarginOf: (m) =>
                          m.role == Role.user ? AppSpacing.sm : AppSpacing.md,
                      footer: footer,
                      footerRoom: room,
                      closeInSearchBar: foldToolbar,
                    ),
            ),
          ),
        );
      },
    );
  }
}

class _EmptyState extends ConsumerWidget {
  const _EmptyState({required this.setupKey, this.minHeight});

  /// Keys the Providers & models button, which the screen measures.
  final GlobalKey setupKey;

  /// Null: it fills its box and scrolls its setup within it. Otherwise it is
  /// part of a page that scrolls: at least this tall, and as tall as it needs.
  final double? minHeight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final hasModel = ref.watch(chatControllerProvider).modelRef != null;
    final minHeight = this.minHeight;
    // In the one page the content sits at the placeholder's foot with no gap
    // below, so on a small phone on its side it shows in the strip above the
    // box rather than above the window (REG-247.22).
    final padding = EdgeInsets.fromLTRB(
      AppSpacing.xl,
      AppSpacing.xl,
      AppSpacing.xl,
      minHeight != null ? 0 : AppSpacing.xl,
    );
    final content = hasModel
        // The no-model message's padding and centred lines, so at large text
        // it keeps off the screen's edges (CHAT-32.4).
        ? Padding(
            padding: padding,
            child: Text(
              l10n.chatEmptyGreeting,
              textAlign: TextAlign.center,
              // Content, not chrome: it stands in for the conversation that
              // has not started yet, so it matches the replies that will
              // replace it and the composer below it rather than the app bar
              // above.
              style: theme.textTheme.bodyLarge?.copyWith(
                fontSize: ref.watch(uiTextSizeProvider),
              ),
            ),
          )
        : Padding(
            padding: padding,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  AppIcons.settingsProviders,
                  size: 32,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(height: AppSpacing.md),
                Text(
                  l10n.chatNoProviderTitle,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyLarge,
                ),
                const SizedBox(height: AppSpacing.xs),
                SettingsPathText(
                  l10n.chatNoProviderBody,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                ModelSetupButton(key: setupKey),
              ],
            ),
          );
    if (minHeight != null) {
      return ConstrainedBox(
        constraints: BoxConstraints(minHeight: minHeight),
        child: Align(alignment: Alignment.bottomCenter, child: content),
      );
    }
    if (hasModel) return Center(child: content);
    return LayoutBuilder(
      // Taller than its box (a phone on its side where the model row doesn't
      // fold), it shows its foot first, so Providers & models stays whole
      // above the message box, as in the one page; where it fits it stays
      // centred (REG-247.40).
      builder: (context, constraints) => SingleChildScrollView(
        reverse: true,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: Center(child: content),
        ),
      ),
    );
  }
}

/// Chat's model row ([ChatModelBar]) on the open chat's model.
class _ModelSwitcher extends ConsumerWidget {
  const _ModelSwitcher();

  @override
  Widget build(BuildContext context, WidgetRef ref) => ChatModelBar(
    modelRef: ref.watch(chatControllerProvider.select((s) => s.modelRef)),
    onSelected: ref.read(chatControllerProvider.notifier).setModel,
  );
}

/// Chat's option row ([ChatOptionsBar]) on the open chat's options.
class _ChatCapabilityBar extends ConsumerWidget {
  const _ChatCapabilityBar({this.compact = false});
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(chatControllerProvider);
    final ctl = ref.read(chatControllerProvider.notifier);
    // The picker's "Improve from this chat": for the agent on, once there is
    // a conversation, and never from an incognito one (design §7.3). The
    // Workshop opens over Chat.
    final improveAgent = ctl.activeAgent;
    return ChatOptionsBar(
      options: state.options,
      activeAgent: improveAgent,
      agentOverridden: ctl.agentOverridden,
      onAgent: ctl.setAgent,
      onSkill: ctl.setSkill,
      onResetSkills: ctl.resetSkills,
      onMcpServer: ctl.setMcpServer,
      onKeepContext: ctl.setKeepContext,
      onReasoningEffort: ctl.setReasoningEffort,
      onTemperature: ctl.setTemperature,
      onWebEnabled: ctl.setWebEnabled,
      onShowReasoning: ctl.setShowReasoning,
      onResetToAgent: ctl.resetToAgent,
      onImprove:
          improveAgent == null || state.messages.isEmpty || state.incognito
          ? null
          : () => openImproveFromChat(
              context,
              improveAgent,
              ref.read(chatControllerProvider).messages,
            ),
      compact: compact,
    );
  }
}

class _MessageBubble extends ConsumerStatefulWidget {
  const _MessageBubble({
    required this.message,
    this.flash = false,
    this.retry = true,
  });

  final ChatMessage message;
  final bool flash;

  /// False for a reply with no prompt before it (a chat continued from a
  /// summary starts with the summary): there is nothing to ask again, so it
  /// draws no Retry and its row keeps no room for one (owner, 2026-11-28,
  /// CHAT-57.5 A).
  final bool retry;

  @override
  ConsumerState<_MessageBubble> createState() => _MessageBubbleState();
}

class _MessageBubbleState extends ConsumerState<_MessageBubble>
    with AutomaticKeepAliveClientMixin {
  // Keep each bubble alive once built so its measured height is cached for the
  // lazy ListView. Otherwise scrolling a tall item (table / code block) into
  // view recomputes maxScrollExtent mid-scroll, which makes the scrollbar thumb
  // visibly jerk (offset stays smooth, but thumb pos = offset/maxExtent leaps).
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    super.build(context); // required by AutomaticKeepAliveClientMixin
    final message = widget.message;
    final flash = widget.flash;
    final theme = Theme.of(context);
    final isUser = message.role == Role.user;
    if (!isUser && message.hidden && !message.streaming) {
      return HiddenContentLine(
        content: ReportedContent.reply,
        onShow: () => ref
            .read(chatControllerProvider.notifier)
            .setHidden(message.id, false),
      );
    }

    // Message body (markdown for assistant, selectable text for user).
    final showReasoning =
        message.reasoning.isNotEmpty &&
        ref.watch(chatControllerProvider.select((s) => s.showReasoning));
    // The meta tabs (web search / thinking) track the message CONTENT font size
    // (what the body renders at) minus 2, so they scale together.
    final contentFontSize = ref.watch(uiTextSizeProvider);
    final metaFontSize = (contentFontSize - 2).clamp(9.0, contentFontSize);
    // What the bubble draws under its attachments; the attachments keep
    // their 4 px gap only when there is some (CHAT-36.1).
    final belowAttachments = <Widget>[
      if (message.text.isNotEmpty)
        isUser
            ? SelectableText.rich(
                searchMarkedSpan(context, message.text),
                style: TextStyle(fontSize: ref.watch(uiTextSizeProvider)),
                contextMenuBuilder: appTextContextMenu,
              )
            : AppMarkdown(
                data: message.text,
                fontSize: ref.watch(uiTextSizeProvider),
                citations: message.citations,
                collapsibleCodeBlocks: true,
              ),
      // Keep the waiting animation playing the WHOLE time the reply is still
      // being produced but no answer text has arrived yet — through thinking,
      // reasoning, and web searches. (Shown whenever streaming with no text,
      // regardless of any reasoning/searches blocks above.)
      // The reply waits on the user to allow an MCP tool call (§6.2): the
      // card says so in place of the waiting animation.
      if (message.pendingApproval != null)
        McpApprovalCard(
          key: ObjectKey(message.pendingApproval),
          pending: message.pendingApproval!,
          fontSize: contentFontSize,
        )
      else if (message.text.isEmpty && message.streaming)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: AppSpacing.sm),
          child: Center(child: ThinkingIndicator()),
        ),
      if (message.retrying)
        Padding(
          padding: const EdgeInsets.only(top: AppSpacing.xs),
          child: Semantics(
            liveRegion: true,
            child: Text(l10n.chatRetrying, style: theme.textTheme.labelMedium),
          ),
        ),
      if (message.error != null)
        Padding(
          padding: const EdgeInsets.only(top: AppSpacing.xs),
          child: SelectableText(
            presentChatError(l10n, message.error!),
            style: TextStyle(
              color: theme.colorScheme.error,
              fontSize: ref.watch(uiTextSizeProvider),
            ),
            contextMenuBuilder: appTextContextMenu,
          ),
        ),
      // A reply cut off without an error: the user stopped it, or the app
      // or the OS did (background time ran out, a crash, a stream that
      // ended early). A reply that failed says so in its error instead.
      if (message.incomplete && message.error == null)
        Padding(
          padding: const EdgeInsets.only(top: AppSpacing.xs),
          child: Text(
            l10n.chatStopped,
            // The app's secondary ink, 4.5:1 on the page in both themes;
            // `outline` was 4.48:1 in light (XC-45.3).
            style: theme.textTheme.labelSmall?.copyWith(
              color: context.appSecondaryText,
            ),
          ),
        ),
      if (message.modelRef != null && !isUser)
        Padding(
          padding: const EdgeInsets.only(top: AppSpacing.xs),
          child: Text(
            ref.watch(modelDisplayNameProvider(message.modelRef)) ??
                (ref.watch(providersControllerProvider).hasValue
                    ? l10n.removedModel
                    : l10n.commonLoading),
            style: theme.textTheme.labelSmall?.copyWith(
              color: context.appSecondaryText,
            ),
          ),
        ),
    ];
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Collapsible meta blocks (web searches, tool calls, thinking) stack
        // at the top as aligned tabs, separated from each other AND from the
        // response by a divider.
        for (final (i, block) in [
          if (message.searches.isNotEmpty)
            SearchesBlock(searches: message.searches, fontSize: metaFontSize),
          if (message.toolSteps.isNotEmpty)
            McpToolStepsBlock(
              steps: message.toolSteps,
              fontSize: metaFontSize,
              replyFontSize: contentFontSize,
            ),
          if (showReasoning)
            ReasoningBlock(text: message.reasoning, fontSize: metaFontSize),
        ].indexed) ...[
          // Divider between the tabs.
          if (i > 0)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: AppSpacing.xs),
              child: Divider(height: 1),
            ),
          block,
        ],
        if ((message.searches.isNotEmpty ||
                message.toolSteps.isNotEmpty ||
                showReasoning) &&
            (message.text.isNotEmpty || message.streaming))
          // Divide the meta tabs from the model's output below. Slightly more
          // space below the line (toward the output) so it doesn't read as
          // belonging to the tabs.
          const Padding(
            padding: EdgeInsets.only(top: AppSpacing.xs, bottom: AppSpacing.md),
            child: Divider(height: 1),
          ),
        MessageAttachments(
          imageFileIds: message.imageFileIds,
          docFiles: message.docFiles,
          followed: belowAttachments.isNotEmpty,
        ),
        ...belowAttachments,
      ],
    );

    // Finished replies keep their read/copy/share/report actions while another
    // reply runs, but actions that start a turn return only once Chat is idle.
    final showActions =
        !message.streaming && (message.text.isNotEmpty || !isUser);
    final hasActionText = showActions && message.text.trim().isNotEmpty;
    // These depend on the message, not sending. Do not redo clipboard
    // conversion for every earlier reply when the busy action row rebuilds.
    // A reply cut short takes the line drawn under it after its text: its
    // own error (the output limit, the safety filter or whatever else ended
    // it), or Stopped (owner, 2026-11-18, CHAT-48.4 A).
    final cutShort = isUser
        ? null
        : message.error != null
        ? presentChatError(l10n, message.error!)
        : message.incomplete
        ? l10n.chatStopped
        : null;
    final copyText = !showActions
        ? ''
        : hasActionText
        ? switch (chatClipboardText(
            message.text,
            citationNumbers: message.citations.keys.toSet(),
          )) {
            final text when cutShort != null =>
              '${text.trimRight()}\n\n$cutShort',
            final text => text,
          }
        : message.error != null
        ? presentChatError(l10n, message.error!)
        : '';
    final actions = showActions
        ? Consumer(
            builder: (context, ref, _) {
              final sending = ref.watch(
                chatControllerProvider.select((s) => s.sending),
              );
              final row = MessageActions(
                edge: isUser
                    ? MessageActionsEdge.end
                    : MessageActionsEdge.start,
                children: [
                  CopyButton(text: copyText),
                  if (!isUser) ...[
                    if (!sending && widget.retry)
                      MessageActionButton(
                        icon: AppIcons.retry,
                        label: l10n.actionRetry,
                        onPressed: () => ref
                            .read(chatControllerProvider.notifier)
                            .regenerate(message.id),
                      ),
                    if (!sending &&
                        message.incomplete &&
                        message.text.trim().isNotEmpty)
                      MessageActionButton(
                        icon: AppIcons.continueReply,
                        label: l10n.chatContinueReply,
                        onPressed: () => ref
                            .read(chatControllerProvider.notifier)
                            .continueReply(message.id),
                      ),
                    if (!sending && message.error == chatContextOverflowMarker)
                      MessageActionButton(
                        icon: AppIcons.newChat,
                        label: l10n.chatContinueWithSummary,
                        onPressed: () => ref
                            .read(chatControllerProvider.notifier)
                            .continueInNewChatWithSummary(),
                      ),
                    if (message.text.trim().isNotEmpty)
                      ReadAloudButton(
                        messageId: message.id,
                        text: message.text,
                      ),
                    if (message.text.trim().isNotEmpty)
                      MessageActionButton(
                        icon: AppIcons.share,
                        label: l10n.actionShare,
                        onPressed: _share,
                      ),
                    if (message.text.trim().isNotEmpty ||
                        message.reasoning.trim().isNotEmpty ||
                        message.imageFileIds.isNotEmpty)
                      MessageActionButton(
                        icon: AppIcons.report,
                        label: l10n.actionReport,
                        onPressed: _report,
                      ),
                  ],
                ],
              );
              if (isUser) return row;
              // Keep the idle layout footprint, not the hidden controls. The
              // remaining buttons still slide left as XC-62 A chose, but the
              // pager, or the row's second line on a narrow phone (REG-303
              // line 10), cannot jump up a line when Retry/Continue disappear.
              final idleCount =
                  1 +
                  (widget.retry ? 1 : 0) +
                  (message.incomplete && hasActionText ? 1 : 0) +
                  (message.error == chatContextOverflowMarker ? 1 : 0) +
                  (hasActionText ? 2 : 0) +
                  (hasActionText ||
                          message.reasoning.trim().isNotEmpty ||
                          message.imageFileIds.isNotEmpty
                      ? 1
                      : 0);
              return Stack(
                alignment: AlignmentDirectional.topStart,
                children: [
                  ExcludeSemantics(
                    child: MessageActions(
                      children: [
                        for (var i = 0; i < idleCount; i++)
                          const SizedBox.square(
                            dimension: kMinInteractiveDimension,
                          ),
                      ],
                    ),
                  ),
                  row,
                ],
              );
            },
          )
        : const SizedBox.shrink();

    if (isUser) {
      // Right-aligned accent-tinted bubble, constrained width. Apple-style:
      // soft fill, generous radius, no hard border.
      final bubbleColor = flash
          ? Color.alphaBlend(
              context.appAccent.withValues(alpha: 0.25),
              context.appSurface,
            )
          : context.appAccent.withValues(alpha: 0.12);
      return Align(
        alignment: Alignment.centerRight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            MessageBubble(
              margin: const EdgeInsets.only(top: AppSpacing.sm),
              maxWidth: 560,
              color: bubbleColor,
              child: body,
            ),
            actions,
          ],
        ),
      );
    }

    // Assistant: the reply sits straight on the page, left-aligned with the
    // actions under it — no card. It is tinted only for a moment when it is
    // focused (the flash-highlight from the Outline).
    final assistantColor = flash
        ? context.appAccent.withValues(alpha: 0.10)
        : context.appAccent.withValues(alpha: 0);
    // Version pager (‹ 1/N ›) — only for a finished assistant reply that has a
    // retry history; sits bottom-right, opposite the actions, as in Draw: on
    // a narrow phone, where the two don't fit on one line, on a line of its
    // own under them, still at the right (owner, 2026-11-11, REG-247.8).
    final showPager = !message.streaming && message.hasVersions;
    final footer = showPager
        ? SizedBox(
            width: double.infinity,
            child: ActionsPagerFooter(
              actions: actions,
              pager: VersionPager(
                index: message.selectedVersion,
                count: message.versions.length,
                onSelect: (i) => ref
                    .read(chatControllerProvider.notifier)
                    .selectVersion(message.id, i),
              ),
            ),
          )
        : actions;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        MessageBubble(
          fullWidth: true,
          radius: AppRadius.md,
          margin: const EdgeInsets.only(top: AppSpacing.md),
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm + 2),
          color: assistantColor,
          child: Material(type: MaterialType.transparency, child: body),
        ),
        footer,
      ],
    );
  }

  /// Opens the share screen with this reply's turn checked, titled as the
  /// chat is in the history.
  Future<void> _share() async {
    final chat = ref.read(chatControllerProvider);
    final sessionId = ref
        .read(chatControllerProvider.notifier)
        .currentSessionId;
    final session = await ref.read(sessionRepoProvider).sessionById(sessionId);
    if (!mounted) return;
    await showSharePage(
      context,
      turns: chatShareTurns(
        chat.messages,
        modelName: (r) => r == null ? null : modelDisplayName(ref, r),
        errorText: (e) => presentChatError(AppLocalizations.of(context), e),
      ),
      messageId: widget.message.id,
      title: session?.title,
    );
  }

  /// Opens Report for this reply: who made it, where its provider takes
  /// reports, and Hide.
  Future<void> _report() async {
    final hide = await showContentReportDialog(
      context,
      content: ReportedContent.reply,
      modelRef: widget.message.modelRef,
    );
    if (!hide || !mounted) return;
    final id = widget.message.id;
    ref.read(chatControllerProvider.notifier).setHidden(id, true);
    // A hidden reply is not read on: hearing it would defeat hiding it. A
    // read of another reply goes on.
    final voice = ref.read(voiceStatusProvider.notifier);
    if (voice.isReading(id)) await voice.stop();
  }
}

/// App-bar voice control — a 3-state toggle, always visible:
///  1. Auto-read OFF (idle)  → grey speaker; tap to ENABLE auto-read.
///  2. Auto-read ON, idle     → accent speaker; tap to DISABLE auto-read.
///  3. Reading now            → stop button; tap to stop THIS read (auto-read
///     stays as-is for the next response).
class _VoiceStatusButton extends ConsumerWidget {
  const _VoiceStatusButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final st = ref.watch(voiceStatusProvider);
    final theme = Theme.of(context);
    final reading = st.activity != VoiceActivity.none;

    final IconData icon;
    final Color color;
    final String tooltip;
    final VoidCallback onPressed;
    if (reading) {
      return CircleStopButton.forIcon(
        iconSize: kTopBarIconSize,
        highlight: kTopBarButtonSize,
        onStop: () => ref.read(voiceStatusProvider.notifier).stop(),
      );
    }
    if (st.autoRead) {
      icon = AppIcons.readAloud;
      color = theme.colorScheme.primary;
      tooltip = l10n.chatAutoReadOn;
      onPressed = () => ref.read(voiceStatusProvider.notifier).toggleAutoRead();
    } else {
      icon = AppIcons.readAloud;
      color = theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.4);
      tooltip = l10n.chatAutoReadOff;
      onPressed = () => ref.read(voiceStatusProvider.notifier).toggleAutoRead();
    }

    return TopBarIconButton(
      tooltip: tooltip,
      icon: Icon(icon),
      color: color,
      onPressed: onPressed,
    );
  }
}
