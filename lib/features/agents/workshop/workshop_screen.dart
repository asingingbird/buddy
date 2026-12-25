import 'dart:async';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/log.dart';
import '../../../core/photo_metadata.dart' show uploadImageMime;
import '../../../data/attachments/attachment_store.dart';
import '../../../data/attachments/attachment_store_provider.dart';
import '../../../data/repos/agent_repo.dart';
import '../../../data/repos/repos_provider.dart';
import '../../../data/repos/session_repo.dart';
import '../../../domain/entities/provider.dart' as ent;
import '../../../domain/llm/message.dart';
import '../../../l10n/app_localizations.dart';
import '../../../services/agents/agent_registry.dart';
import '../../../services/mcp/mcp_server_proposal.dart';
import '../../../services/notification/notification_service.dart';
import '../../../services/notification/report.dart';
import '../../../services/settings/ui_font_size_provider.dart';
import '../../../ui/app_icons.dart';
import '../../../ui/file_picking.dart';
import '../../../ui/file_type_groups.dart';
import '../../../ui/lost_photos.dart';
import '../../../ui/relative_time.dart';
import '../../../ui/tokens.dart';
import '../../../ui/widgets/actions_pager_footer.dart';
import '../../../ui/widgets/app_markdown.dart';
import '../../../ui/widgets/app_picker_sheet.dart';
import '../../../ui/widgets/app_text_context_menu.dart';
import '../../../ui/widgets/composer_shell.dart';
import '../../../ui/widgets/confirm_destructive_dialog.dart';
import '../../../ui/widgets/copy_button.dart';
import '../../../ui/widgets/error_presenter.dart';
import '../../../ui/widgets/file_drop_target.dart';
import '../../../ui/widgets/first_line_icon.dart';
import '../../../ui/widgets/following_list_view.dart';
import '../../../ui/widgets/guarded_back_swipe.dart';
import '../../../ui/widgets/history_drawer_page.dart';
import '../../../ui/widgets/history_search_field.dart';
import '../../../ui/widgets/image_pick_error.dart';
import '../../../ui/widgets/keyboard_fold.dart';
import '../../../ui/widgets/message_bubble.dart';
import '../../../ui/widgets/more_actions_menu.dart';
import '../../../ui/widgets/open_location.dart';
import '../../../ui/widgets/quiet_notice.dart';
import '../../../ui/widgets/reasoning_block.dart';
import '../../../ui/widgets/rename_dialog.dart';
import '../../../ui/widgets/text_search.dart';
import '../../../ui/widgets/tool_app_bar_title.dart';
import '../../../ui/widgets/top_bar.dart';
import '../../../ui/widgets/version_pager.dart';
import '../../../ui/widgets/whole_words_text.dart';
import '../../chat/chat_attachment_policy.dart';
import '../../chat/chat_composer.dart';
import '../../chat/chat_controller.dart';
import '../../chat/chat_copy_text.dart';
import '../../chat/chat_image_picker.dart';
import '../../chat/mcp_tool_widgets.dart';
import '../../models/model_display_name.dart';
import '../../models/model_picker_sheet.dart';
import '../../models/model_setup_button.dart';
import '../../providers/providers_controller.dart';
import '../../report/content_report.dart';
import '../../tools/tool_hub_return.dart';
import '../agent_avatar.dart';
import '../agent_editor_screen.dart';
import '../skill_editor_screen.dart';
import 'attached_session_chip.dart';
import 'changes_pane.dart';
import 'chat_evidence.dart';
import 'mcp_proposal_card.dart';
import 'session_attach_picker.dart';
import 'workshop_controller.dart';
import 'workshop_intro.dart';
import 'workshop_layout.dart';
import 'workshop_options_bar.dart';
import 'workshop_session_removals.dart';
import 'workshop_tab.dart';

/// Saved Workshop sessions, newest first (design §7.3). Pinned first.
final workshopSessionsProvider = FutureProvider.autoDispose<List<SessionRow>>((
  ref,
) async {
  ref.watch(workshopSessionsTitleTickProvider);
  final pending = ref.watch(workshopSessionRemovalsProvider);
  final rows =
      (await ref
              .watch(sessionRepoProvider)
              .allSessions(kind: SessionKind.workshop))
          .map(
            (r) =>
                pending.contains('pin:${r.id}') ? r.copyWith(pinned: false) : r,
          )
          .toList();
  return [
    ...rows.where((r) => r.pinned && !pending.contains(r.id)),
    ...rows.where((r) => !r.pinned && !pending.contains(r.id)),
  ];
});

final _workshopSearchProvider = FutureProvider.autoDispose
    .family<List<SessionRow>, String>((ref, query) async {
      // Follow list invalidation after rename, pin, removal and route return.
      await ref.watch(workshopSessionsProvider.future);
      final pending = ref.watch(workshopSessionRemovalsProvider);
      final rows =
          (await ref
                  .watch(sessionRepoProvider)
                  .searchSessions(query, kind: SessionKind.workshop))
              .map(
                (r) => pending.contains('pin:${r.id}')
                    ? r.copyWith(pinned: false)
                    : r,
              )
              .toList();
      return [
        ...rows.where((r) => r.pinned && !pending.contains(r.id)),
        ...rows.where((r) => !r.pinned && !pending.contains(r.id)),
      ];
    });

/// The Workshop tool's history (design §7.3): its saved sessions, newest
/// first and pinned first, with search, pin, rename and delete, in a drawer
/// as Chat's and Draw's history. Opening a row reopens that session in the
/// tool; [onNew] starts a new one.
class WorkshopSessionsDrawer extends ConsumerStatefulWidget {
  const WorkshopSessionsDrawer({
    super.key,
    required this.currentId,
    required this.onOpen,
    required this.onNew,
  });

  /// The session the tool shows, highlighted.
  final String? currentId;
  final ValueChanged<String> onOpen;
  final VoidCallback onNew;

  @override
  ConsumerState<WorkshopSessionsDrawer> createState() =>
      _WorkshopSessionsDrawerState();
}

class _WorkshopSessionsDrawerState
    extends ConsumerState<WorkshopSessionsDrawer> {
  final _searchCtl = TextEditingController();
  String _query = '';
  final _hiddenDuringReload = <String>{};

  @override
  void dispose() {
    _searchCtl.dispose();
    super.dispose();
  }

  Future<void> _rename(SessionRow s) async {
    final title = await showRenameDialog(context, current: s.title);
    if (title == null) return;
    await ref.read(sessionRepoProvider).updateTitle(s.id, title);
    ref.invalidate(workshopSessionsProvider);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final lib = ref.watch(agentLibraryProvider);
    final q = _query.trim();
    final result = q.isEmpty
        ? ref.watch(workshopSessionsProvider)
        : ref.watch(_workshopSearchProvider(q));
    final pending = ref.watch(workshopSessionRemovalsProvider);
    if (!result.isLoading) _hiddenDuringReload.clear();
    _hiddenDuringReload.addAll(pending);
    final sessions = result.value
        ?.where((session) => !_hiddenDuringReload.contains(session.id))
        .toList();
    final newSession = IconButton(
      icon: Icon(AppIcons.add, color: context.appAccent),
      tooltip: l10n.workshopNewSession,
      onPressed: () {
        Navigator.of(context).pop();
        widget.onNew();
      },
    );
    final search = HistorySearchField(
      controller: _searchCtl,
      onChanged: (v) => setState(() => _query = v),
    );
    Widget message(Widget child) => HistoryDrawerPage.message(
      title: l10n.workshopSessions,
      action: newSession,
      search: search,
      message: child,
    );
    Widget note(String text) => message(
      WholeWordsText(
        text,
        textAlign: TextAlign.center,
        style: AppTypography.body(
          context,
        ).copyWith(color: context.appSecondaryText),
      ),
    );
    final Widget page;
    if (result.hasError) {
      page = message(
        Text(describeError(l10n, result.error!, context: ErrorContext.session)),
      );
    } else if (sessions == null) {
      page = note(l10n.commonLoading);
    } else if (sessions.isEmpty) {
      page = note(
        q.isEmpty ? l10n.workshopSessionsEmpty : l10n.historyNoMatches,
      );
    } else {
      page = HistoryDrawerPage(
        title: l10n.workshopSessions,
        action: newSession,
        search: search,
        itemCount: sessions.length,
        itemBuilder: (context, i) => _row(context, l10n, lib, sessions[i]),
      );
    }
    return Drawer(
      width: AppSpacing.historyDrawerWidth(MediaQuery.sizeOf(context).width),
      backgroundColor: context.appSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.horizontal(
          right: Radius.circular(AppRadius.lg),
        ),
      ),
      child: SafeArea(child: page),
    );
  }

  Widget _row(
    BuildContext context,
    AppLocalizations l10n,
    AgentLibrary lib,
    SessionRow s,
  ) {
    final t = WorkshopTarget.decode(s.target);
    final agent = t?.type == 'agent' ? lib.agent(t!.id) : null;
    final skill = t?.type == 'skill' ? lib.skill(t!.id) : null;
    final targetName =
        agent?.name ??
        skill?.name ??
        (t == null ? l10n.workshopNewAgent : l10n.workshopTargetDeleted);
    final when = DateTime.fromMillisecondsSinceEpoch(s.updatedAt);
    final title = s.title.isEmpty ? l10n.workshopNewSessionTitle : s.title;
    final current = s.id == widget.currentId;
    // The light wash Chat's history gives the conversation shown, behind the
    // rows' own colours: the title, detail line and ⋮ keep them, where
    // `selected` alone would draw them in the primary blue (owner,
    // 2026-11-15, REG-263.29). `selected` still tells screen readers.
    final theme = Theme.of(context);
    return Semantics(
      selected: current,
      child: InkWell(
        onTap: () {
          Navigator.of(context).pop();
          if (!current) widget.onOpen(s.id);
        },
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: Container(
          decoration: current
              ? BoxDecoration(
                  color: theme.colorScheme.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                )
              : null,
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
          child: Row(
            children: [
              SizedBox(
                width: kMinInteractiveDimension,
                child: Center(
                  child: AgentAvatar(
                    avatar: agent?.avatar ?? skill?.avatar ?? '',
                    name: agent?.name ?? skill?.name ?? '',
                    fallback: skill != null
                        ? AppIcons.skill
                        : AppIcons.workshop,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    HistoryDrawerPage.rowTitle(context, title),
                    const SizedBox(height: 2),
                    HistoryDetailLine(
                      [targetName, formatRelativeTime(l10n, when)],
                      partLines: true,
                      onWash: current,
                    ),
                  ],
                ),
              ),
              // Names the session it acts on (XC-50.13; XC-52 line 3). Each
              // item starts with its icon, and Delete, as the Agents, Skills
              // and MCP servers rows' (and still with its Undo), is red, icon
              // and word (owner, 2026-11-19, MENU-2 A and its note).
              MoreActionsMenu(
                tooltip: l10n.moreActionsNamed(title),
                actions: [
                  MoreAction(
                    label: s.pinned ? l10n.workshopUnpin : l10n.workshopPin,
                    icon: s.pinned ? AppIcons.pinned : AppIcons.pin,
                    onSelected: () async {
                      final removals = ref.read(
                        workshopSessionRemovalsProvider.notifier,
                      );
                      if (s.pinned) {
                        removals.unpin(s.id);
                      } else {
                        removals.keepPinned(s.id);
                        await ref
                            .read(sessionRepoProvider)
                            .setPinned(s.id, true);
                      }
                      ref.invalidate(workshopSessionsProvider);
                    },
                  ),
                  MoreAction(
                    label: l10n.actionRename,
                    icon: AppIcons.edit,
                    onSelected: () => _rename(s),
                  ),
                  MoreAction(
                    label: l10n.actionDelete,
                    icon: AppIcons.delete,
                    destructive: true,
                    onSelected: () async {
                      await ref
                          .read(workshopSessionRemovalsProvider.notifier)
                          .remove(s.id);
                      ref.invalidate(workshopSessionsProvider);
                    },
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One Workshop session (design §7.2): the model picker and options in the
/// top bar, the conversation with the built-in helper, and the Changes pane.
/// On narrow screens, and on wide ones where the user picks it, Conversation
/// and Changes are two tabs.
///
/// The Workshop tool ([WorkshopTabScreen]) shows it [inTab]: with its
/// history drawer, and a Working on line that picks what to work on. The
/// editors' Edit with AI pushes it as a page over the editor instead, with
/// the editor's unsaved values, and Back returns them there.
class WorkshopScreen extends StatelessWidget {
  const WorkshopScreen({
    super.key,
    this.onSaved,
    this.sessionId,
    this.target,
    this.draftAgent,
    this.draftNewSkills = const {},
    this.draftSkill,
    this.attachedChat,
    this.attachedOutside = ChatEvidenceOutside.none,
    this.attachedLabel,
    this.inTab = false,
  });

  /// Opens an agent, with its unsaved editor values ("Edit with AI"), and
  /// the unsaved new skills among its skills by their temporary ids.
  factory WorkshopScreen.forAgent({
    String? targetId,
    Agent? draft,
    Map<String, Skill> draftNewSkills = const {},
    ValueChanged<Object>? onSaved,
  }) => WorkshopScreen(
    target: targetId == null ? null : WorkshopTarget('agent', targetId),
    draftAgent: draft,
    draftNewSkills: draftNewSkills,
    onSaved: onSaved,
  );

  factory WorkshopScreen.forSkill({
    String? targetId,
    Skill? draft,
    ValueChanged<Object>? onSaved,
  }) => WorkshopScreen(
    target: targetId == null ? null : WorkshopTarget('skill', targetId),
    draftSkill: draft,
    onSaved: onSaved,
  );

  /// A saved session to reopen; null starts a new one.
  final String? sessionId;
  final WorkshopTarget? target;
  final Agent? draftAgent;

  /// [draftAgent]'s skills not in the library yet, by their temporary ids.
  final Map<String, Skill> draftNewSkills;
  final Skill? draftSkill;
  final String? attachedChat;

  /// What [attachedChat]'s replies took in from outside it.
  final ChatEvidenceOutside attachedOutside;
  final String? attachedLabel;
  final ValueChanged<Object>? onSaved;

  /// Shown as the Workshop tool, not as a page over an editor.
  final bool inTab;

  @override
  Widget build(BuildContext context) => ProviderScope(
    // A nested Edit with AI route must not replace the conversation below it.
    overrides: [
      workshopControllerProvider.overrideWith(WorkshopController.new),
    ],
    child: _WorkshopRoute(screen: this),
  );
}

class _WorkshopRoute extends ConsumerStatefulWidget {
  const _WorkshopRoute({required this.screen});
  final WorkshopScreen screen;

  @override
  ConsumerState<_WorkshopRoute> createState() => _WorkshopScreenState();
}

/// How far the Conversation/Changes tabs' 48 px target reaches past their
/// 40 px outline, above and below.
const _tabsTargetPad = (kMinInteractiveDimension - 40) / 2;

class _WorkshopScreenState extends ConsumerState<_WorkshopRoute> {
  WorkshopScreen get screen => widget.screen;
  final _input = TextEditingController();
  // The message box's field, so the fold can tell it from Search.
  final _inputFocus = FocusNode();
  final _listCtl = FollowingListController();

  /// The header's keyboard fold (see build): its scope has the focus while
  /// any field of the conversation does (the message box or its Search);
  /// while one has the keyboard on a phone, the header and the
  /// Conversation/Changes row fold away, and while Search has it, the
  /// message box too. Its footer key keeps the notes, the gap and the
  /// message box below the conversation in their state (focus, an open +
  /// panel, a recording) as a short window moves them into the
  /// conversation's page, and as the conversation starts or clears, as in
  /// Chat.
  late final _fold = KeyboardFold(input: _inputFocus, onChanged: _refold);
  late final AttachmentStore _attachmentStore;
  bool _changesTab = false;
  bool _showReasoning = false;

  /// Undo is waiting for an Apply to be recorded before it reads the
  /// round ([_undo]).
  bool _undoWaiting = false;

  WorkshopController get _ctl => ref.read(workshopControllerProvider.notifier);

  /// The Workshop tool's unsent drafts ([WorkshopTab.keepDraft]), read once:
  /// the box hands its text over in dispose, when ref is no longer usable.
  late final WorkshopTab _tab;

  /// The saved session the message box's text was typed in; null before
  /// the session's first message.
  String? _draftSession;

  /// The chat attached in the box as the controller last had it, read in
  /// build: dispose keeps it with the draft, when ref is no longer usable.
  ({String? chat, String? label, ChatEvidenceOutside outside}) _attached = (
    chat: null,
    label: null,
    outside: ChatEvidenceOutside.none,
  );

  /// The tool moves on from this session: its unsent text stays with it,
  /// and for a saved session the chat attached in the box and the photos
  /// and files staged there (Undo gives a request's back, REG-267 line 22),
  /// which leave the box, whether the screen closes ([leaving]) or another
  /// session takes its place.
  void _keepDraft({bool leaving = false}) {
    if (!screen.inTab) return;
    final saved = _draftSession != null;
    _tab.keepDraft(
      _draftSession,
      _input.text,
      extras: WorkshopDraftExtras(
        imageFileIds: saved ? [..._pendingImages] : const [],
        docFiles: saved ? [..._pendingDocs] : const [],
        attachedChat: _attached.chat,
        attachedLabel: _attached.label,
        attachedOutside: _attached.outside,
      ),
    );
    if (saved && !leaving) {
      setState(() {
        _pendingImages.clear();
        _pendingDocs.clear();
      });
    }
  }

  /// The box shows [sessionId]'s draft (null: a new session's).
  void _showDraft(String? sessionId) {
    _draftSession = sessionId;
    if (!screen.inTab) return;
    _input.text = _tab.takeDraft(sessionId);
    _showDraftExtras(sessionId);
  }

  /// The files and chat kept with [sessionId]'s draft come back to the box,
  /// the chat unless another is attached.
  void _showDraftExtras(String? sessionId) {
    final extras = sessionId == null ? null : _tab.takeExtras(sessionId);
    if (extras == null) return;
    setState(() {
      for (final id in extras.imageFileIds) {
        if (!_pendingImages.contains(id)) _pendingImages.add(id);
      }
      for (final d in extras.docFiles) {
        if (!_pendingDocs.any((p) => p.fileId == d.fileId)) _pendingDocs.add(d);
      }
    });
    final chat = extras.attachedChat;
    if (chat != null &&
        ref.read(workshopControllerProvider).attachedChat == null) {
      _ctl.attachChat(
        chat,
        extras.attachedLabel,
        outside: extras.attachedOutside,
      );
    }
  }

  @override
  void initState() {
    super.initState();
    _attachmentStore = ref.read(attachmentStoreProvider);
    _tab = ref.read(workshopTabProvider.notifier);
    // A server card's verdict needs the Public Suffix List: read it now, so
    // a card the helper suggests draws on its first frame (REG-272.psl A).
    ref.read(mcpPublicSuffixListProvider);
    // The fold follows the focus (the scope's listener, and the box's) and
    // whether Search is open (see build).
    _inputFocus.addListener(_refold);
    _listCtl.searchOpen.addListener(_refold);
    _listCtl.searchBarHeight.addListener(_refold);
    // After the first frame: a provider must not be modified while the
    // widget tree is building. The first time the Workshop opens, it says
    // what it is for (owner, 2026-11-16).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _begin();
      if (mounted) unawaited(showWorkshopIntroIfNeeded(context, ref));
    });
    // The tool's tab takes the photos Android's camera or photo picker
    // handed back after Android ended Buddy, once its session is open
    // (PLAT-41 A); the launch opens the tab on their session.
    if (screen.inTab) {
      listenForLostPhotos(
        ref,
        tool: LostPhotoTool.workshop,
        mounted: () => mounted,
        ready: () => _begun.future,
        use: _addLostPhotos,
      );
    }
  }

  /// Completes when [_begin] has opened or started the session.
  final _begun = Completer<void>();

  /// Where the camera's or photo picker's photos go: this session's message
  /// box, noted on Android while the picker is open (PLAT-41 A).
  LostPhotoPlace _photoPlace() {
    final s = ref.read(workshopControllerProvider);
    final attached = s.attachedChat;
    return LostPhotoPlace(
      LostPhotoTool.workshop,
      session: s.sessionId,
      inTab: screen.inTab,
      target: s.target?.encode(),
      attachedChat: attached,
      attachedOutside: attached == null ? null : s.attachedOutside.name,
      attachedLabel: attached == null ? null : s.attachedLabel,
      unsavedEdits:
          s.draftAgent != null ||
          s.draftSkill != null ||
          s.draftNewSkills.isNotEmpty,
    );
  }

  /// Photos the camera or photo picker handed back after Android ended Buddy
  /// on their way to a Workshop session's message box (owner, 2026-11-30,
  /// PLAT-41 A): the tab opened on that session takes them as a pick does;
  /// a saved session that is gone says so.
  Future<void> _addLostPhotos(LostPhotos photos) async {
    final place = photos.place;
    if (place.session != null &&
        ref.read(workshopControllerProvider).sessionId != place.session) {
      reportLostPhotosNotAdded(
        ref.read(notificationServiceProvider.notifier),
        AppLocalizations.of(context),
      );
      return;
    }
    await _addImages(photos.files, photoLibrary: true);
  }

  void _toggleLayout() {
    final notifier = ref.read(workshopUnifiedViewProvider.notifier);
    unawaited(notifier.set(!ref.read(workshopUnifiedViewProvider)));
  }

  void _refold() {
    if (mounted) setState(() {});
  }

  Future<void> _begin() async {
    try {
      await _beginSession();
    } finally {
      if (!_begun.isCompleted) _begun.complete();
    }
  }

  Future<void> _beginSession() async {
    // The model list may still be loading on a cold start.
    if (!ref.read(providersControllerProvider).hasValue) {
      await ref.read(providersControllerProvider.future);
    }
    if (!mounted) return;
    if (screen.sessionId != null) {
      await _ctl.open(screen.sessionId!);
      // The list is built with the saved conversation already in it, and a
      // list only follows the bottom as it GROWS: start it there.
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _listCtl.armAutoFollow(),
      );
    } else {
      _ctl.start(
        target: screen.target,
        draftAgent: screen.draftAgent,
        draftNewSkills: screen.draftNewSkills,
        draftSkill: screen.draftSkill,
        attachedChat: screen.attachedChat,
        attachedOutside: screen.attachedOutside,
        attachedLabel: screen.attachedLabel,
        preferredModel: ref.read(chatControllerProvider).modelRef,
      );
    }
    if (!mounted) return;
    // Unless something was typed while the session loaded.
    if (_input.text.isEmpty) {
      _showDraft(screen.sessionId);
    } else {
      _draftSession = screen.sessionId;
      if (screen.inTab) _showDraftExtras(screen.sessionId);
    }
  }

  @override
  void dispose() {
    // The tab started afresh on another request (Edit with AI, Improve):
    // this session's unsent text waits for it, and a saved session's files.
    final filesKept = screen.inTab && _draftSession != null;
    _keepDraft(leaving: true);
    if (!filesKept) {
      for (final id in [
        ..._pendingImages,
        ..._pendingDocs.map((d) => d.fileId),
      ]) {
        unawaited(_attachmentStore.discardIfUnreferenced(id));
      }
    }
    _input.dispose();
    _listCtl.searchOpen.removeListener(_refold);
    _listCtl.searchBarHeight.removeListener(_refold);
    _listCtl.dispose();
    _fold.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  // Attachments waiting for the next message, as in Chat.
  final _pendingImages = <String>[];
  final _pendingDocs = <DocAttachment>[];

  /// How many photos are being read for the box: each shows as a tile with
  /// a ring until it is added or refused, and Send waits for them, as in
  /// Chat (owner, 2026-11-30, CHAT-62 A).
  int _readingPhotos = 0;

  void _reading(int change) {
    if (!mounted || change == 0) return;
    setState(() => _readingPhotos = math.max(0, _readingPhotos + change));
  }

  void _send() {
    final text = _input.text;
    if (_readingPhotos > 0) return;
    // An attached chat or Draw session goes alone too, as a file does
    // (owner, 2026-11-18, AGT-45.5 A).
    if (text.trim().isEmpty &&
        _pendingImages.isEmpty &&
        _pendingDocs.isEmpty &&
        ref.read(workshopControllerProvider).attachedChat == null) {
      return;
    }
    final images = List<String>.from(_pendingImages);
    final docs = List<DocAttachment>.from(_pendingDocs);
    // Sending is an explicit "show me the latest", as in Chat.
    _listCtl.armAutoFollow();
    unawaited(
      _ctl.send(
        text,
        imageFileIds: images,
        docFiles: docs,
        onAccepted: () {
          if (!mounted) return;
          if (_input.text == text) _input.clear();
          setState(() {
            _pendingImages.removeWhere(images.contains);
            _pendingDocs.removeWhere(docs.contains);
          });
        },
      ),
    );
  }

  /// Undo under the last reply (owner, 2026-11-20, UNDO-AI A2). Under a
  /// round that applied something it asks nothing: the helper is asked to
  /// undo it, and the conversation shows a status line ([_undoLine]). Under
  /// one that applied nothing, once confirmed, the round leaves the
  /// conversation and its request comes back to the message box, ahead of
  /// anything typed since, with its photos and files (owner, 2026-11-15);
  /// Undo's own request goes, and nothing of it comes back. An Apply still
  /// being saved lands first (UNC-365).
  Future<void> _undo() async {
    if (_undoWaiting) return;
    _undoWaiting = true;
    try {
      await _ctl.appliesSettled();
    } finally {
      _undoWaiting = false;
    }
    if (!mounted) return;
    if (_ctl.undoAsksHelper) return _ctl.undoByModel();
    final l10n = AppLocalizations.of(context);
    final ok = await confirmDestructive(
      context,
      title: l10n.workshopUndoTitle,
      body: _ctl.undoIsRequest
          ? l10n.workshopUndoBodyNotice
          : l10n.workshopUndoBody,
      actionLabel: l10n.actionUndo,
    );
    if (!ok || !mounted) return;
    final prompt = _ctl.undo();
    // Undo's own request goes; nothing of it is the user's to edit.
    if (prompt == null || prompt.undoData != null) return;
    final typed = _input.text;
    _input.value = TextEditingValue(
      text: typed.trim().isEmpty ? prompt.text : '${prompt.text}\n$typed',
      selection: TextSelection.collapsed(offset: prompt.text.length),
    );
    setState(() {
      for (final id in prompt.imageFileIds) {
        if (!_pendingImages.contains(id)) _pendingImages.add(id);
      }
      for (final d in prompt.docFiles) {
        if (!_pendingDocs.any((p) => p.fileId == d.fileId)) _pendingDocs.add(d);
      }
    });
  }

  /// The Outline belongs to the conversation list, which the narrow layout
  /// takes off screen while Changes shows: switch back to it first.
  void _showOutline() {
    if (!_changesTab) return _listCtl.showOutline();
    setState(() => _changesTab = false);
    WidgetsBinding.instance.addPostFrameCallback((_) => _listCtl.showOutline());
  }

  ent.ModelCapabilities? get _caps => ref
      .read(modelForRefProvider(ref.read(workshopControllerProvider).modelRef))
      ?.caps;

  bool _attachmentAllowed(String mime, int bytes) {
    // A pick can settle after the Workshop closed; its ref is gone by then.
    if (!mounted) return false;
    if (chatAttachmentAllowed(mime, bytes, video: _caps?.video ?? false)) {
      return true;
    }
    _unsupportedAttachment();
    return false;
  }

  void _unsupportedAttachment() {
    if (!mounted) return;
    Report.info(
      'workshop',
      AppLocalizations.of(context).chatAttachmentLimit,
      widgetRef: ref,
      warning: true,
    );
  }

  /// Says how many picked photos couldn't be loaded, once the others are
  /// added, as Chat does (owner, 2026-11-30, CHAT-65.6 A).
  void _photosNotLoaded(int count) {
    if (!mounted || count == 0) return;
    Report.info(
      'workshop',
      AppLocalizations.of(context).chatPhotosNotLoaded(count),
      widgetRef: ref,
      warning: true,
    );
  }

  /// Chat's capability-first check: reports the missing capability and its
  /// remedy, and is false, when the helper model can't take [kind].
  bool _takes(ChatAttachmentKind kind) {
    if (!mounted) return false;
    final refusal = chatAttachmentRefusal(
      AppLocalizations.of(context),
      _caps,
      kind,
    );
    if (refusal == null) return true;
    Report.info('workshop', refusal, widgetRef: ref, warning: true);
    return false;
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
      _dropError(error, stack);
    } finally {
      _reading(-announced);
      await deletePhotoCopies(photos);
    }
  }

  /// Adds [files] to the box as photos. Each shows as a tile with a ring
  /// until it is added or refused, and Send waits for it, as in Chat
  /// (owner, 2026-11-30, CHAT-62 A): counted here, or by the caller when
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
      final store = _attachmentStore;
      for (final file in files) {
        if (!mounted) return;
        try {
          if (!photoLibrary && await file.length() > 32 * 1024 * 1024) {
            _attachmentAllowed('image/jpeg', chatImageBytesLimit + 1);
            continue;
          }
          final bytes = photoLibrary
              ? await readChatImage(file)
              : await compute(normalizeChatImage, await file.readAsBytes());
          // The picture as chosen, or the JPEG made of it (owner,
          // 2026-11-27).
          final mime = uploadImageMime(bytes, 'image/jpeg');
          if (!mounted || !_attachmentAllowed(mime, bytes.length)) {
            continue;
          }
          final id = await store.save(bytes: bytes, mime: mime);
          if (!mounted) {
            await store.discardIfUnreferenced(id);
            return;
          }
          setState(() => _pendingImages.add(id));
        } on FormatException {
          _attachmentAllowed('image/jpeg', chatImageBytesLimit + 1);
        } finally {
          coming--;
          _reading(-1);
        }
      }
    } finally {
      _reading(-coming);
    }
  }

  Future<void> _takePhoto() async {
    XFile? file;
    try {
      file = await pickingPhotosFor(
        ref.read(settingsRepoProvider),
        _photoPlace,
        takeChatPhoto,
      );
      if (!mounted || file == null) return;
      await _addImages([file], photoLibrary: true);
    } catch (error, stack) {
      _dropError(error, stack);
    } finally {
      await deletePhotoCopies([file]);
    }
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
      // A picture, which File lists on Android, is added as a photo is, as
      // in Chat (owner, 2026-11-27, ANDROID-LOC B), shown as a tile until
      // it is added (CHAT-62 A).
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
      _dropError(error, stack);
    } finally {
      _reading(-coming);
      await deletePickedCopies(files);
    }
  }

  Future<void> _addDocuments(List<XFile> files) async {
    final store = _attachmentStore;
    for (final f in files) {
      final mime = docMimeForName(f.name);
      if (!_takes(chatDocumentKindOf(mime))) continue;
      if (!_attachmentAllowed(mime, await f.length())) continue;
      final id = await store.save(bytes: await f.readAsBytes(), mime: mime);
      if (!mounted) {
        await store.discardIfUnreferenced(id);
        return;
      }
      setState(() => _pendingDocs.add(DocAttachment(id, mime, f.name)));
    }
  }

  /// As in Chat: an unsupported drop, such as a folder, is a warning that is
  /// not saved; a refused camera or photo library says how to allow it; other
  /// failures are errors.
  void _dropError(Object error, StackTrace stack) {
    if (!mounted) return;
    if (error is FormatException) {
      _unsupportedAttachment();
      return;
    }
    reportImagePickError(
      context,
      ref,
      'workshop',
      ErrorContext.session,
      error,
      stack,
    );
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
          _dropError(error, stack);
        }
      }
    } finally {
      _reading(-coming);
    }
  }

  // A staged attachment has no reference yet, so a GLOBAL orphan sweep would
  // also delete the OTHER staged files. Only the one removed is discarded.
  Future<void> _removePendingImage(String fileId) async {
    setState(() => _pendingImages.remove(fileId));
    await ref.read(attachmentStoreProvider).discardIfUnreferenced(fileId);
  }

  /// Swaps a pending photo for its marked-up copy, once that is saved. A
  /// photo removed or sent while the copy was made is no longer pending:
  /// the copy is discarded and the box left as it is (CHAT-56).
  Future<void> _replacePendingImage(String oldId, String newId) async {
    if (!mounted || !_pendingImages.contains(oldId)) {
      await _attachmentStore.discardIfUnreferenced(newId);
      return;
    }
    setState(() {
      _pendingImages[_pendingImages.indexOf(oldId)] = newId;
    });
    await ref.read(attachmentStoreProvider).discardIfUnreferenced(oldId);
  }

  Future<void> _removePendingDoc(String fileId) async {
    setState(() => _pendingDocs.removeWhere((d) => d.fileId == fileId));
    await ref.read(attachmentStoreProvider).discardIfUnreferenced(fileId);
  }

  /// Attach a session (owner request 28): one of the user's
  /// saved chats or Draw sessions, all its turns or the ones they check,
  /// attached as Improve from this chat attaches a chat (design §7.3).
  Future<void> _attachSession() async {
    final attachment = await pickSessionAttachment(context, ref);
    if (attachment == null || !mounted) return;
    _ctl.attachChat(
      attachment.transcript,
      attachment.label,
      outside: attachment.outside,
    );
  }

  void _pickModel() {
    final l10n = AppLocalizations.of(context);
    final ok = _ctl.toolModelRefs().toSet();
    showAppPickerSheet<void>(
      context: context,
      builder: (_) => ModelPickerSheet(
        currentRef: ref.read(workshopControllerProvider).modelRef ?? '',
        title: l10n.workshopModel,
        modelFilter: (m) => ok.contains('${m.providerId}/${m.id}'),
        onSelected: _ctl.setModel,
      ),
    );
  }

  Future<void> _apply(ProposalPart p, Set<String> checked) async {
    final l10n = AppLocalizations.of(context);
    final notifications = ref.read(notificationServiceProvider.notifier);
    // Read now: Back may close this screen while the save runs, and the
    // editor that opened it still learns what it saved (AGT-59 line 6).
    final ok = await _ctl.apply(p, checked, onSaved: screen.onSaved);
    // A deletion's eight-second Undo toast is its notice; a flash would
    // replace it, and that ends its Undo (owner, 2026-11-20, UNDO-AI.2 A).
    if (ok && p.deletion == null) {
      AppLog.log('agents', l10n.workshopApplied);
      notifications.flash(l10n.workshopApplied);
    }
  }

  Future<void> _openInEditor(ProposalPart p, Set<String> checked) async {
    final draft = _ctl.editorDraft(p, checked);
    final lib = ref.read(agentLibraryProvider);
    final sessionId = ref.read(workshopControllerProvider).sessionId;
    // What a save replaces, for Undo of the round (REG-267 line 18).
    final base = await _ctl.applyBase(
      draft is Skill ? 'skill' : 'agent',
      draft is Skill ? draft.id : (draft as Agent).id,
    );
    if (!mounted) return;
    final saved = await Navigator.of(context).push<Object>(
      MaterialPageRoute(
        builder: (_) => draft is Skill
            ? SkillEditorScreen(skill: lib.skill(draft.id), draft: draft)
            : AgentEditorScreen(
                agent: lib.agent((draft as Agent).id),
                draft: draft,
                newSkills: _ctl.editorNewSkills(p, checked),
              ),
      ),
    );
    if (saved != null && mounted) {
      await _ctl.editorSaved(p, saved, sessionId: sessionId, base: base);
      screen.onSaved?.call(saved);
    }
  }

  String _targetName(AppLocalizations l10n, WorkshopState s) {
    final t = s.target;
    final lib = ref.watch(agentLibraryProvider);
    if (t == null) {
      return s.draftAgent?.name.isNotEmpty == true
          ? s.draftAgent!.name
          : s.draftSkill?.name.isNotEmpty == true
          ? s.draftSkill!.name
          : l10n.workshopNewAgent;
    }
    final name = t.type == 'agent'
        ? lib.agent(t.id)?.name
        : lib.skill(t.id)?.name;
    return name ?? l10n.workshopTargetDeleted;
  }

  /// The page's own item once a session on this page saved it: every later
  /// New session here starts on it (REG-276 line 18).
  WorkshopTarget? _pageSaved;

  /// New session: the + in the bar and the drawer's. In the tool it starts
  /// with no target, and Back then no longer returns to where the tool was
  /// opened from; on Edit with AI it starts again on what the editor opened
  /// it for, with the editor's unsaved values (owner request 24, 2026-11-16),
  /// or, once an Apply or an editor save on this page saved that item, on
  /// the saved item with no draft, this time and every time after: the
  /// values from before are out of date (REG-276 line 18).
  void _newSession() {
    if (screen.inTab) ref.read(workshopTabProvider.notifier).dropBack();
    _keepDraft();
    final s = ref.read(workshopControllerProvider);
    final model = s.modelRef;
    final saved = _savedHere(s);
    if (screen.inTab) {
      _ctl.start(preferredModel: model);
    } else if (saved != null) {
      _ctl.start(target: saved, preferredModel: model);
    } else {
      _ctl.start(
        target: screen.target,
        draftAgent: screen.draftAgent,
        draftNewSkills: screen.draftNewSkills,
        draftSkill: screen.draftSkill,
        preferredModel: model,
      );
    }
    _showDraft(null);
  }

  /// The page's own item once an Apply or editor save on this page saved
  /// it, in session [s] or one before it ([_pageSaved]): the one the page
  /// was opened on, or one of its kind that an Apply made from New agent or
  /// New skill. Null if none was, its round was undone before New session,
  /// or it is gone. An Apply to another item the helper moved to, or a new
  /// item of the other kind (a skill made from New agent), leaves the
  /// page's own as it was.
  WorkshopTarget? _savedHere(WorkshopState s) {
    final own = screen.target;
    final kind = screen.draftSkill != null ? 'skill' : 'agent';
    WorkshopTarget? saved;
    for (final m in s.messages) {
      for (final v in m.allVersions) {
        for (final p in v.proposals) {
          final c = p.applied;
          if (p.state != ProposalState.applied || c == null) continue;
          final ownItem = own == null
              ? c.before == null &&
                    c.targetBefore == null &&
                    c.targetType == kind
              : c.targetType == own.type && c.targetId == own.id;
          if (ownItem) saved = WorkshopTarget(c.targetType, c.targetId);
        }
      }
    }
    saved ??= _pageSaved;
    if (saved == null) return null;
    final lib = ref.read(agentLibraryProvider);
    final exists = saved.type == 'skill'
        ? lib.skill(saved.id) != null
        : lib.agent(saved.id) != null;
    return _pageSaved = exists ? saved : null;
  }

  /// A session picked in the tool's history drawer, reopened in place.
  Future<void> _openSession(String sessionId) async {
    ref.read(workshopTabProvider.notifier).dropBack();
    _keepDraft();
    await _ctl.open(sessionId);
    if (!mounted) return;
    _showDraft(sessionId);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _listCtl.armAutoFollow(),
    );
  }

  /// The tool's Working on line: pick an agent to work on, or New agent; a
  /// new session starts on it, with this session's model. The row already
  /// marked only closes the sheet: the session, its conversation, the typed
  /// text and an attached chat all stay (owner, 2026-11-15, UNC-308).
  Future<void> _chooseTarget() async {
    final s = ref.read(workshopControllerProvider);
    final current = s.target;
    final currentAgentId = current?.type == 'agent' ? current!.id : null;
    final none =
        current == null && s.draftAgent == null && s.draftSkill == null;
    final picked = await showAppPickerSheet<({WorkshopTarget? target})>(
      context: context,
      builder: (_) =>
          _TargetSheet(currentAgentId: currentAgentId, newAgentCurrent: none),
    );
    if (picked == null || !mounted) return;
    final pick = picked.target;
    if (pick == null ? none : pick.id == currentAgentId) return;
    ref.read(workshopTabProvider.notifier).dropBack();
    _keepDraft();
    _ctl.start(target: pick, preferredModel: s.modelRef);
    _showDraft(null);
  }

  @override
  Widget build(BuildContext context) {
    // Any new turn, a send or a Retry (under the reply or in Changes), is an
    // explicit "show me the latest": follow the reply again, as Chat does.
    ref.listen(workshopControllerProvider.select((x) => x.sending), (
      prev,
      now,
    ) {
      if (now && prev != true) _listCtl.armAutoFollow();
    });
    // The first message saves the session: the box's text is now its. A
    // session deleted while shown leaves the box to the unsaved session in
    // its place, whose files are discarded at close as before.
    ref.listen(workshopControllerProvider.select((x) => x.sessionId), (
      prev,
      now,
    ) {
      if (prev == null && now != null) _draftSession = now;
      if (prev != null && now == null) _draftSession = null;
    });
    ref.listen(
      workshopControllerProvider.select(
        (x) => (
          chat: x.attachedChat,
          label: x.attachedLabel,
          outside: x.attachedOutside,
        ),
      ),
      (_, now) => _attached = now,
    );
    // The tool remembers what it shows, so its tab comes back to it when it
    // is built again: the saved session, or what it was started on.
    if (screen.inTab) {
      ref.listen(
        workshopControllerProvider.select(
          (x) => (
            x.sessionId,
            x.target?.encode(),
            x.draftAgent,
            x.draftSkill,
            x.attachedChat,
            x.attachedOutside,
          ),
        ),
        (_, _) => ref
            .read(workshopTabProvider.notifier)
            .keep(WorkshopRequest.of(ref.read(workshopControllerProvider))),
      );
    }

    // The shell's rail takes window width: the top bar fits this panel, as
    // Chat's does.
    return LayoutBuilder(
      builder: (context, constraints) =>
          _page(context, narrow: constraints.maxWidth < 600),
    );
  }

  /// The tool's page, its top bar as Chat's in a panel as wide: [narrow]
  /// (under 600 px), the options fold into one button.
  Widget _page(BuildContext context, {required bool narrow}) {
    final l10n = AppLocalizations.of(context);
    final s = ref.watch(workshopControllerProvider);
    final models = ref.watch(providersControllerProvider).asData?.value;
    final hasToolModel = models == null || _ctl.toolModelRefs().isNotEmpty;
    final modelName = ref.watch(modelDisplayNameProvider(s.modelRef));
    final hasOutline = s.messages.any((m) => m.role == Role.user);
    final textSize = ref.watch(uiTextSizeProvider);
    // The split layout needs a window 900 px wide; there the user picks it
    // or the narrow one's single pane with tabs, remembered and loaded
    // before the app shows, so the first frame has it (owner, 2026-11-16).
    final canSplit = MediaQuery.sizeOf(context).width >= 900;
    final unified = ref.watch(workshopUnifiedViewProvider);
    final wide = canSplit && !unified;

    // The tool leads with its history and New session, as Chat and Draw do
    // (owner, 2026-11-16), after a back arrow while Back returns to where it
    // was opened from or to Tools. Its page over Tools drops the way back
    // before it is shown (REG-262, WorkshopTabScreen), so there the arrow is
    // Back to Tools.
    final tabBack =
        screen.inTab &&
        ref.watch(workshopTabProvider.select((t) => t.back != null));
    final hubBack = screen.inTab && !tabBack && isPushedToolPage(context);
    // Chat's top bar, with no title: the options bar centred in the
    // toolbar's row and the model button centred under it (owner,
    // 2026-11-16). Until a model that can use tools is picked, the model
    // button alone.
    ToolHeaderBars header({required bool foldedModel}) => ToolHeaderBars(
      themeFontSize: textSize,
      textScaler: MediaQuery.textScalerOf(context),
      configBar: hasToolModel && s.modelRef != null
          ? WorkshopOptionsBar(
              compact: narrow,
              showReasoning: _showReasoning,
              onShowReasoningChanged: (value) =>
                  setState(() => _showReasoning = value),
            )
          : const SizedBox.shrink(),
      modelBar: ScrollableModelBar(
        label: modelName ?? l10n.modelSelect,
        whole: modelName == null,
        onTap: hasToolModel ? _pickModel : null,
      ),
      inToolbar: true,
      foldedConfig: narrow,
      foldedModel: foldedModel,
      leadingActions: [
        if (!screen.inTab || tabBack) const TopBarBackButton(),
        if (hubBack) const ToolBackButton(),
        if (screen.inTab)
          Builder(
            builder: (context) => TopBarIconButton(
              tooltip: l10n.chatHistory,
              icon: const Icon(AppIcons.history),
              onPressed: () {
                _inputFocus.unfocus();
                Scaffold.of(context).openDrawer();
              },
            ),
          ),
        TopBarIconButton(
          tooltip: l10n.workshopNewSession,
          icon: const Icon(AppIcons.add),
          onPressed: _newSession,
        ),
      ],
      trailingActions: [
        // Named for what a tap shows.
        if (canSplit)
          TopBarIconButton(
            tooltip: unified
                ? l10n.workshopSplitView
                : l10n.workshopUnifiedView,
            icon: Icon(unified ? AppIcons.layoutSplit : AppIcons.layoutUnified),
            onPressed: _toggleLayout,
          ),
        FollowingListSearchButton(
          controller: _listCtl,
          enabled: s.messages.isNotEmpty,
        ),
        TopBarIconButton(
          tooltip: l10n.chatOutline,
          icon: const Icon(AppIcons.outline),
          // Dimmed when there is nothing to outline, as in Chat.
          color: hasOutline
              ? null
              : Theme.of(
                  context,
                ).colorScheme.onSurfaceVariant.withValues(alpha: 0.4),
          onPressed: _showOutline,
        ),
      ],
    );

    final room = threeConversationLines(context, textSize);
    // The room between the window's top inset and the keyboard.
    final page =
        MediaQuery.sizeOf(context).height -
        MediaQuery.viewInsetsOf(context).bottom -
        MediaQuery.paddingOf(context).top;
    final keyboardUp = _fold.keyboardUp(context);
    final searchHasKeyboard =
        keyboardUp && _listCtl.searchOpen.value && !_inputFocus.hasFocus;
    final fullHeader = header(foldedModel: false).preferredSize.height;
    final foldedHeader = header(foldedModel: true).preferredSize.height;
    // With an on-screen keyboard up on a phone, the model button and the
    // Conversation/Changes row give their height to the conversation, its
    // Search and its composer; they return when the keyboard closes. A
    // hardware keyboard's IME bar folds nothing. The split layout's model
    // button folds by Chat's rule, in a window too short for the header,
    // three lines of the conversation and the box, as on a phone 900 dp or
    // wider on its side; a tablet keeps it (owner, 2026-11-11, AGT-36).
    // While Search has that keyboard, its bar stands in for the box it
    // folds, so the fold never undoes itself.
    final composing = !wide
        ? keyboardUp
        : searchHasKeyboard
        ? _listCtl.searchLeavesNoLine(page - fullHeader, room + AppSpacing.md)
        : _fold.foldsRows(context, page: page, header: fullHeader, room: room);
    // While that keyboard is Search's, the message box, its notes and the gap
    // above them fold too, so the matches get their height; they return, as
    // they were, when Search or the keyboard closes.
    final searching = composing && searchHasKeyboard;
    // With that keyboard up for Search in a window where the toolbar would
    // leave the search field under it (a phone on its side: 86 px above
    // Gboard), the toolbar folds too, as Chat's and Draw's do; it returns
    // when the keyboard or Search closes (coordinator, 2026-11-11).
    // With it up for the message box where the toolbar alone still leaves
    // the page too short to show the box's field whole, the toolbar folds
    // too, and then, where even that isn't enough, the gap under the box,
    // as in Chat ([KeyboardFold]).
    final keyboardFoldsToolbar =
        !searching &&
        _fold.foldsToolbar(
          context,
          page: page,
          header: foldedHeader,
          rowsFolded: composing,
        );
    final foldToolbar =
        keyboardFoldsToolbar ||
        (searching &&
            _listCtl.searchLeavesNoLine(page - foldedHeader, room / 3));
    final foldFootGap = _fold.foldsFootGap(
      context,
      page: page,
      toolbarFolded: keyboardFoldsToolbar,
    );
    final headerBars = header(foldedModel: composing);
    final proposal = s.openProposal;
    // The tabs' outline sits as far below the model button's label as the
    // label sits below the options bar, as the eye measures them (owner,
    // 2026-11-17): its painted top as far below the model's pill as the pill
    // is below the options' icons, at every text size. The segmented
    // button's 48 px target reaches 4 px past its 40 px outline. Where the
    // header's own room under the pill is already more than that (at Text
    // size 20 with the options unfolded), the header gives back the rest of
    // its empty foot, so the tabs come up to it.
    final tabsRoom =
        headerBars.configToModelPill -
        headerBars.modelPillToEnd -
        _tabsTargetPad;
    final tabsTop = math.max(0.0, tabsRoom);
    // Nothing under the tabs but their target's 4 px: the search bar comes
    // 8 px and the conversation 16 px below their outline, as every layer
    // below another (the layer rule, DESIGN.md §4), [FollowingListView]
    // taking that 4 px off its gaps ([FollowingListView.headerFoot]).

    // In a narrow layout the Conversation/Changes row heads each tab: above
    // the conversation or Changes, or, in a window too short for it, three
    // lines of conversation and the message box, at the top of the one page
    // that tab makes, below the toolbar (owner, 2026-11-09, AGT-31.11). The
    // keyboard folds it first.
    final top = wide || composing
        ? null
        // At its own width, centred, in the conversation's page and over
        // Changes alike.
        : Center(
            heightFactor: 1,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                AppSpacing.sm,
                tabsTop,
                AppSpacing.sm,
                0,
              ),
              child: SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(
                    value: false,
                    // A label wider than its half is drawn smaller, never
                    // split (XC-44).
                    label: WholeWordsText(l10n.workshopConversation),
                  ),
                  ButtonSegment(
                    value: true,
                    // A new proposal's dot after the label, centred on its
                    // line, so it covers none of the word: the label, a 4 px
                    // gap and the 8 px dot (owner, 2026-11-11, AGT-38.10). The
                    // dot's room is kept while it is hidden, so the tabs keep
                    // their size as it comes and goes, and an equal invisible
                    // 12 px before the word keeps the word in its tab's middle
                    // (owner, 2026-11-12, REG-249.1).
                    label: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(width: AppSpacing.xs + 8),
                        Flexible(child: WholeWordsText(l10n.workshopChanges)),
                        const SizedBox(width: AppSpacing.xs),
                        Visibility.maintain(
                          visible: proposal != null && !_changesTab,
                          child: const Badge(smallSize: 8),
                        ),
                      ],
                    ),
                  ),
                ],
                selected: {_changesTab},
                onSelectionChanged: (v) =>
                    setState(() => _changesTab = v.first),
              ),
            ),
          );
    // Never more than the header's empty foot, under the model's target.
    final headerTrim = top == null
        ? 0.0
        : (-tabsRoom).clamp(0.0, AppSpacing.xs * 1.5);
    final trimmedBottom =
        headerBars.toolbarBottom.preferredSize.height - headerTrim;
    // Changes follows the conversation's rule at its own height, so a window
    // that turns decides both tabs in the same frame; rebuilt as the
    // conversation moves its header and box.
    final changes = ValueListenableBuilder<bool>(
      valueListenable: _listCtl.onePage,
      builder: (context, _, _) => LayoutBuilder(
        builder: (context, constraints) => ChangesPane(
          proposal: proposal,
          onApply: (checked) => _apply(proposal!, checked),
          onDiscard: () => _ctl.discard(proposal!),
          onOpenInEditor: (checked) => _openInEditor(proposal!, checked),
          header: top,
          headerFoot: _tabsTargetPad,
          onePage:
              top != null && _listCtl.scrollsAsOnePage(constraints.maxHeight),
        ),
      ),
    );
    final conversation = Focus(
      focusNode: _fold.scope,
      child: _conversation(
        context,
        l10n,
        s,
        hasToolModel,
        top: top,
        room: room,
        searching: searching,
        closeInSearchBar: foldToolbar,
        foldFootGap: foldFootGap,
      ),
    );

    // The tab has no route of its own to swipe back: on iOS the edge swipe
    // goes Back as its arrow does, to where it was opened from.
    return GuardedBackSwipe(
      enabled: tabBack,
      onSwipe: () => Navigator.maybePop(context),
      child: Scaffold(
        drawer: screen.inTab
            ? WorkshopSessionsDrawer(
                currentId: s.sessionId,
                onOpen: _openSession,
                onNew: _newSession,
              )
            : null,
        // Where Back has the left edge, History opens from its button.
        drawerEnableOpenDragGesture:
            screen.inTab &&
            !tabBack &&
            !hubBack &&
            historyDrawerEdgeDrag(context),
        appBar: AppBar(
          automaticallyImplyLeading: false,
          titleSpacing: 0,
          toolbarHeight: foldToolbar ? 0 : kToolbarHeight,
          // Kept, with its buttons' state, while folded, and laid out at its
          // own height there, out of sight, as Chat's.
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
              : headerTrim > 0
              // The header's empty foot, given back to the tabs; laid out
              // whole above, it ends past the bar with nothing in that room.
              ? PreferredSize(
                  preferredSize: Size.fromHeight(trimmedBottom),
                  child: SizedBox(height: trimmedBottom),
                )
              : headerBars.toolbarBottom,
        ),
        // Clear of a side system bar or cutout, as the top bar (XC-46).
        body: SafeArea(
          top: false,
          bottom: false,
          child: wide
              ? Row(
                  children: [
                    Expanded(flex: 3, child: conversation),
                    const VerticalDivider(width: 1),
                    Expanded(flex: 2, child: changes),
                  ],
                )
              // Both stay built, so coming back from Changes finds the
              // conversation where it was left, not scrolled to its start.
              : IndexedStack(
                  index: _changesTab ? 1 : 0,
                  sizing: StackFit.expand,
                  children: [conversation, changes],
                ),
        ),
      ),
    );
  }

  /// The Working on line over the message box, where Chat's notes are
  /// (owner, 2026-11-16), drawn as Chat's Incognito note (owner, 2026-11-17):
  /// the Workshop's filled handyman, as Incognito's sign is its filled one
  /// while it is on, then the words, on one line. In the tool it picks what
  /// to work on (an agent, or New agent), the whole pill one button with a
  /// ▾; on a page over an editor it only says.
  Widget _workingOn(AppLocalizations l10n, WorkshopState s) {
    final workingOn = l10n.workshopWorkingOn(_targetName(l10n, s));
    return Padding(
      // The message box's 8 px sides, as Chat's notes over it.
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
      child: screen.inTab
          ? Tooltip(
              message: l10n.workshopChooseTarget,
              // A button to a screen reader, as it is to the eye.
              child: Semantics(
                button: true,
                // The ▾ as wide as the sign, and as far from the words, so
                // they sit on the centre line with the message box
                // (REG-249.1; owner, 2026-11-15, REG-263.9).
                child: QuietNotice(
                  text: workingOn,
                  icon: AppIcons.workshopSelected,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  trailingIcon: AppIcons.dropdown,
                  onTap: _chooseTarget,
                ),
              ),
            )
          // The words are its label; the tooltip read too, VoiceOver would
          // say them twice (XC-71 line 3, as XC-70 line 15).
          : Tooltip(
              message: workingOn,
              excludeFromSemantics: true,
              child: QuietNotice(
                text: workingOn,
                icon: AppIcons.workshopSelected,
                textAlign: TextAlign.center,
                maxLines: 1,
              ),
            ),
    );
  }

  /// The conversation, with [top] (the narrow layout's tabs row) above it
  /// or at the top of its page, as [FollowingListView.header].
  Widget _conversation(
    BuildContext context,
    AppLocalizations l10n,
    WorkshopState s,
    bool hasToolModel, {
    required Widget? top,
    required double room,
    required bool searching,
    bool closeInSearchBar = false,
    bool foldFootGap = false,
  }) {
    final theme = Theme.of(context);
    if (!hasToolModel) {
      final setup = Padding(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(l10n.workshopNeedsTools, textAlign: TextAlign.center),
            const SizedBox(height: AppSpacing.md),
            const ModelSetupButton(),
          ],
        ),
      );
      if (top == null) return Center(child: setup);
      return EmptyConversationPage(
        opensAtTop: true,
        header: top,
        footer: const SizedBox.shrink(),
        room: room,
        placeholder: (minHeight) => minHeight != null
            ? ConstrainedBox(
                constraints: BoxConstraints(minHeight: minHeight),
                child: Center(child: setup),
              )
            // Taller than the room it is given, it scrolls, showing its foot
            // first so Providers & models stays whole above the box, as
            // Chat's setup does; where it fits it stays centred (AGT-47
            // line 7).
            : LayoutBuilder(
                builder: (context, constraints) => SingleChildScrollView(
                  reverse: true,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: constraints.maxHeight,
                    ),
                    child: Center(child: setup),
                  ),
                ),
              ),
      );
    }
    // Below the conversation, or at the foot of the one page it makes with
    // the conversation on a window too short for three lines of it, as in
    // Chat. Kept built while folded, so the box comes back as it was left, an
    // open + panel included.
    final footer = _fold.footer(
      Visibility(
        visible: !searching,
        maintainState: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (s.modelRef == null && s.sessionId != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
                // Centred at every width, as the Workshop's setup line
                // (owner, 2026-11-11, XC-49).
                child: Text(
                  l10n.workshopPickModel,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ),
            const SizedBox(height: AppSpacing.sm),
            _workingOn(l10n, s),
            // The same composer as Chat: text, photo, camera, file and voice.
            ChatInputBar(
              controller: _input,
              focusNode: _inputFocus,
              sending: s.sending,
              canSend: s.modelRef != null,
              onSend: _send,
              onStop: _ctl.stop,
              onAttach: _pickImage,
              onCamera: _takePhoto,
              pendingImages: _pendingImages,
              readingImages: _readingPhotos,
              onRemoveImage: _removePendingImage,
              onReplaceImage: _replacePendingImage,
              canAttach: _caps?.vision ?? false,
              onAttachDoc: _pickDocument,
              pendingDocs: _pendingDocs,
              onRemoveDoc: _removePendingDoc,
              canAttachDoc: s.modelRef != null,
              drop: FileDropHandler(
                hint: l10n.fileDropAttachmentsHint,
                enabled: s.modelRef != null,
                onFiles: _dropFiles,
                onError: _dropError,
              ),
              hintText: l10n.workshopHint,
              foldFootGap: foldFootGap,
              // Attach a session: all or some of a chat's or Draw session's
              // turns, attached as Improve from this chat attaches a chat
              // (§7.3).
              extraAttachOptions: [
                ComposerAttachmentOption(
                  icon: AppIcons.attachChat,
                  label: l10n.workshopAttachSession,
                  onTap: _attachSession,
                ),
              ],
              // The attached chat or Draw session, as a document's chip
              // among the box's attachments (owner, 2026-11-16, request 28).
              extraAttachments: [
                if (s.attachedChat case final transcript?)
                  AttachedSessionChip(
                    label: s.attachedLabel,
                    transcript: transcript,
                    onDeleted: _ctl.detachChat,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
    if (s.messages.isEmpty) {
      return EmptyConversationPage(
        // On a short window a new session opens at its top, the Working on
        // line and the options bar whole below the toolbar; a saved one opens
        // at its latest reply and the box (owner, 2026-11-15), also once Undo
        // took out its only round, the request back in the box (UNC-333).
        opensAtTop: s.sessionId == null,
        header: top,
        footer: footer,
        room: room,
        placeholder: (minHeight) {
          final hint = Center(
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.xl),
              child: Text(
                l10n.workshopHint,
                textAlign: TextAlign.center,
                style: TextStyle(color: context.appSecondaryText),
              ),
            ),
          );
          return minHeight == null
              ? hint
              : ConstrainedBox(
                  constraints: BoxConstraints(minHeight: minHeight),
                  child: hint,
                );
        },
      );
    }
    // The reply Retry and Undo are under, and the replies whose versions a
    // later request locked (owner, 2026-11-15).
    final lastReply = s.lastReply?.id;
    final lastRequest = s.messages.lastIndexWhere((m) => m.role == Role.user);
    final locked = {
      for (final (i, m) in s.messages.indexed)
        if (i < lastRequest && m.hasVersions) m.id,
    };
    final canRetry = s.modelRef != null;
    // Undo's requests whose reply is still arriving (owner, 2026-11-20,
    // UNDO-AI A2): their status line says so. One with no reply after it
    // counts only while it is being sent: left so by Buddy ending before
    // the reply's first save, or by a Stop, nothing answers it (REG-309
    // line 8).
    final working = {
      for (final (i, m) in s.messages.indexed)
        if (m.undoData != null &&
            (s.messages.elementAtOrNull(i + 1)?.streaming ?? s.sending))
          m.id,
    };
    final asksHelper = _ctl.undoAsksHelper;
    // Undo's request nothing answers: Retry and Cancel under it (REG-309
    // line 8).
    final unanswered = s.unansweredUndo?.id;
    return FollowingListView<WorkshopMessage>(
      controller: _listCtl,
      items: s.messages,
      idOf: (m) => m.id,
      // A proposal's line follows its target being deleted, and a reply's
      // reasoning the Show reasoning switch, at once, as in Chat
      // (owner, 2026-11-11, AGT-34).
      rowVersionOf: (m) => (
        ref.watch(uiTextSizeProvider),
        m.proposals.any(_ctl.targetDeleted),
        _showReasoning,
        m.id == lastReply,
        locked.contains(m.id),
        canRetry,
        working.contains(m.id),
        m.id == lastReply && asksHelper,
        m.id == unanswered,
      ),
      // Only the user's requests are Outline landmarks; Undo's status line
      // is no request of theirs.
      outlineOf: (m) =>
          m.role == Role.user && m.undoData == null ? m.text : null,
      conversationId: s.sessionId,
      // A reply the user hid shows none of its text.
      searchSourceOf: (m) =>
          '${m.role.name}:${m.hidden}:${m.citations.keys.join(',')}:'
          '${m.text}',
      searchTextOf: (m) => m.role == Role.user
          ? SearchText([m.text])
          : m.hidden
          ? const SearchText([])
          : markdownSearchText(
              m.text,
              citationNumbers: m.citations.keys.toSet(),
            ),
      itemBuilder: (context, m, flash) => _message(
        context,
        l10n,
        m,
        flash: flash,
        last: m.id == lastReply,
        locked: locked.contains(m.id),
        canRetry: canRetry,
        working: working.contains(m.id),
        asksHelper: asksHelper,
        unanswered: m.id == unanswered,
      ),
      // A request's bubble draws 8 px down its row; a reply, the line of a
      // hidden one and Undo's status line 16 (REG-312.6 A).
      leadingMarginOf: (m) => m.role == Role.user && m.undoData == null
          ? AppSpacing.sm
          : AppSpacing.md,
      header: top,
      headerFoot: _tabsTargetPad,
      footer: footer,
      footerRoom: room,
      closeInSearchBar: closeInSearchBar,
    );
  }

  /// Undo's request (owner, 2026-11-20, UNDO-AI A2): a status line, not a
  /// bubble, so it never reads as words to type: centred, in a small box
  /// tinted with the theme's tertiary tone, the app's tone for status (MCP's
  /// Changed badge, a rate-limited search key), as the theme tints its
  /// containers (primaryContainer is the accent at 15 %); its words and
  /// icon in that tone. A spinner while the helper's answer arrives
  /// ([working]), then the Undo icon. No Copy, and screen readers hear it
  /// change. Left without an answer ([unanswered]), it has Retry (with a
  /// model, as a reply's Retry) and Cancel, an × rather than the word Undo,
  /// centred under it (owner, 2026-11-24, REG-309 line 8).
  Widget _undoLine(
    BuildContext context,
    AppLocalizations l10n,
    WorkshopMessage m,
    bool working, {
    bool unanswered = false,
    bool canRetry = false,
  }) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.tertiary;
    final style = theme.textTheme.bodyMedium?.copyWith(
      color: color,
      fontWeight: FontWeight.w500,
      fontSize: ref.watch(uiTextSizeProvider),
    );
    final line = Center(
      child: Semantics(
        liveRegion: true,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.sm,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (working)
                  // On the first line's centre, as FirstLineIcon puts
                  // the icon.
                  SizedBox(
                    width: 18,
                    height: math.max(textLineHeight(context, style), 18),
                    child: Center(
                      child: SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: color,
                        ),
                      ),
                    ),
                  )
                else
                  FirstLineIcon(
                    AppIcons.undo,
                    style: style,
                    size: 18,
                    color: color,
                  ),
                const SizedBox(width: AppSpacing.sm),
                Flexible(
                  child: Text(
                    WorkshopController.undoNotice(
                      l10n,
                      m.undoData!,
                      working: working,
                    ),
                    style: style,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(
        vertical: AppSpacing.md,
        horizontal: AppSpacing.lg,
      ),
      child: Column(
        children: [
          line,
          if (unanswered)
            MessageActions(
              children: [
                if (canRetry)
                  MessageActionButton(
                    icon: AppIcons.retry,
                    label: l10n.actionRetry,
                    onPressed: () => unawaited(_ctl.retryUndoRequest()),
                  ),
                MessageActionButton(
                  icon: AppIcons.close,
                  label: l10n.actionCancel,
                  onPressed: _ctl.cancelUndoRequest,
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _message(
    BuildContext context,
    AppLocalizations l10n,
    WorkshopMessage m, {
    bool flash = false,
    bool last = false,
    bool locked = false,
    bool canRetry = false,
    bool working = false,
    bool asksHelper = false,
    bool unanswered = false,
  }) {
    final theme = Theme.of(context);
    final mine = m.role == Role.user;
    if (mine && m.undoData != null) {
      return _undoLine(
        context,
        l10n,
        m,
        working,
        unanswered: unanswered,
        canRetry: canRetry,
      );
    }
    if (!mine && m.hidden && !m.streaming) {
      return HiddenContentLine(
        content: ReportedContent.reply,
        onShow: () => unawaited(_ctl.setHidden(m.id, false)),
      );
    }
    final errorText = presentWorkshopError(l10n, m.error);
    final text = m.text;
    // What the bubble draws under its attachments; the attachments keep
    // their 4 px gap only when there is some (CHAT-36.1).
    final belowAttachments = <Widget>[
      if (text.isNotEmpty)
        mine
            // Marked as Chat marks a prompt; built under the row's search
            // scope, which the list puts around what this method returns.
            ? Builder(
                builder: (context) => SelectableText.rich(
                  searchMarkedSpan(context, text),
                  style: TextStyle(fontSize: ref.watch(uiTextSizeProvider)),
                  contextMenuBuilder: appTextContextMenu,
                ),
              )
            : AppMarkdown(
                data: m.text,
                citations: m.citations,
                fontSize: ref.watch(uiTextSizeProvider),
              ),
      // The reply waits on the user to allow an MCP call, as in Chat.
      if (!mine && m.pendingApproval != null)
        McpApprovalCard(
          key: ObjectKey(m.pendingApproval),
          pending: m.pendingApproval!,
          fontSize: ref.watch(uiTextSizeProvider),
          word: McpApprovalWord.session,
        )
      else if (text.isEmpty && m.streaming)
        const Padding(
          padding: EdgeInsets.all(AppSpacing.xs),
          child: SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      if (errorText != null)
        Text(errorText, style: TextStyle(color: theme.colorScheme.error)),
      for (final p in m.proposals)
        Padding(
          padding: const EdgeInsets.only(top: AppSpacing.xs),
          child: _ProposalChip(
            l10n.workshopProposalState(
              // Still open, but its target is gone, so it can't be applied
              // (AGT-33.3): the red line's reason, not "Ready to apply".
              p.state == ProposalState.open && _ctl.targetDeleted(p)
                  ? l10n.workshopTargetDeleted
                  : _stateText(l10n, p.state),
            ),
          ),
        ),
      // The MCP servers the reply suggests (request 35): Set up opens the
      // add page; nothing is added from here.
      if (!mine)
        for (final p in m.mcpProposals)
          McpProposalCard(
            key: ValueKey(p.id),
            proposal: p,
            fontSize: ref.watch(uiTextSizeProvider),
            // Working on an agent, a server saved here joins its proposal
            // (requests 32, 35).
            onSaved: (id, title) => _ctl.addServerToProposal(m.id, id, title),
          ),
      // A reply cut off without an error, as in Chat: the user stopped it, or
      // the OS or Buddy's end did, or its stream ended early. One that failed
      // says so in its error alone (owner, 2026-11-11, AGT-33.8).
      if (!mine && m.incomplete && errorText == null)
        Padding(
          padding: const EdgeInsets.only(top: AppSpacing.xs),
          child: Text(
            l10n.chatStopped,
            style: theme.textTheme.labelSmall?.copyWith(
              color: context.appSecondaryText,
            ),
          ),
        ),
    ];
    final children = <Widget>[
      if (!mine && m.toolSteps.isNotEmpty)
        McpToolStepsBlock(
          steps: m.toolSteps,
          fontSize: ref.watch(uiTextSizeProvider) - 2,
          replyFontSize: ref.watch(uiTextSizeProvider),
        ),
      if (!mine && m.reasoning.isNotEmpty && _showReasoning)
        ReasoningBlock(
          text: m.reasoning,
          fontSize: ref.watch(uiTextSizeProvider) - 2,
        ),
      for (final t in m.tools)
        Text(
          _toolText(l10n, t),
          style: theme.textTheme.labelSmall?.copyWith(
            // A declined call is the user's choice, not a failure (C67-6 A).
            color: t.ok || t.declined
                ? context.appSecondaryText
                : theme.colorScheme.error,
          ),
        ),
      if (m.imageFileIds.isNotEmpty || m.docFiles.isNotEmpty)
        // As in Chat (AGT-40.4).
        MessageAttachments(
          imageFileIds: m.imageFileIds,
          docFiles: m.docFiles,
          followed: m.attachedChat != null || belowAttachments.isNotEmpty,
        ),
      // The chat or Draw session it carried, as its files' chips, after
      // them, where the box has it (owner, 2026-11-18, REG-276.22 A).
      if (m.attachedChat case final transcript?)
        Padding(
          padding: EdgeInsets.only(
            bottom: belowAttachments.isNotEmpty ? AppSpacing.xs : 0,
          ),
          child: AttachedSessionChip(
            label: m.attachedLabel,
            transcript: transcript,
          ),
        ),
      ...belowAttachments,
    ];
    // Copy what the bubble says: the prompt, or the reply (or its error when
    // there is no text), without the citation numbers drawn as source badges,
    // as Chat's copy button does (XC-61 line 9). A reply cut short takes the
    // line drawn under it after its text, a blank line between: its error,
    // or Stopped, as Chat's Copy does (owner, 2026-11-28, AGT-57.4 A; Chat's
    // CHAT-48.4 A). Report, as under a Chat reply, is for what the model
    // wrote.
    final cutShort = mine
        ? null
        : errorText ?? (m.incomplete ? l10n.chatStopped : null);
    final copyText = text.trim().isNotEmpty
        ? switch (chatClipboardText(
            text,
            citationNumbers: m.citations.keys.toSet(),
          )) {
            final copied when cutShort != null =>
              '${copied.trimRight()}\n\n$cutShort',
            final copied => copied,
          }
        : (errorText ?? '');
    final reportable =
        !mine && (m.text.trim().isNotEmpty || m.reasoning.trim().isNotEmpty);
    final actions = MessageActions(
      edge: mine ? MessageActionsEdge.end : MessageActionsEdge.start,
      children: [
        if (copyText.trim().isNotEmpty) CopyButton(text: copyText),
        // On the last reply only, the Workshop's own rule (owner,
        // 2026-11-15); Chat offers Retry under every reply.
        if (last && canRetry)
          MessageActionButton(
            icon: AppIcons.retry,
            label: l10n.actionRetry,
            onPressed: () => unawaited(_ctl.retry()),
          ),
        // Asking the helper needs a model, as Retry does; removing a round
        // that applied nothing doesn't (owner, 2026-11-20, UNDO-AI A2).
        if (last && (canRetry || !asksHelper))
          MessageActionButton(
            icon: AppIcons.undo,
            label: l10n.actionUndo,
            onPressed: () => unawaited(_undo()),
          ),
        if (reportable)
          MessageActionButton(
            icon: AppIcons.report,
            label: l10n.actionReport,
            onPressed: () => unawaited(_report(m)),
          ),
      ],
    );
    final hasActions = copyText.trim().isNotEmpty || reportable || last;
    // ‹ 1/2 › at the end of the row, as under a Chat reply; greyed once a
    // request was sent after it, its version kept (owner, 2026-11-15).
    final footer = m.hasVersions
        ? SizedBox(
            width: double.infinity,
            child: ActionsPagerFooter(
              actions: hasActions ? actions : const SizedBox.shrink(),
              pager: VersionPager(
                index: m.selectedVersion,
                count: m.versions.length,
                locked: locked,
                onSelect: (i) => _ctl.selectVersion(m.id, i),
              ),
            ),
          )
        : hasActions
        ? actions
        : null;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.sm),
        child: Column(
          crossAxisAlignment: mine
              ? CrossAxisAlignment.end
              : CrossAxisAlignment.start,
          children: [
            MessageBubble(
              fullWidth: !mine,
              maxWidth: mine ? 560 : null,
              margin: EdgeInsets.only(
                top: mine ? AppSpacing.sm : AppSpacing.md,
              ),
              padding: mine
                  ? MessageBubble.promptPadding
                  : const EdgeInsets.symmetric(vertical: AppSpacing.sm + 2),
              color: context.appAccent.withValues(
                alpha: flash
                    ? 0.25
                    : mine
                    ? 0.12
                    : 0,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: children,
              ),
            ),
            if (footer != null && !m.streaming) footer,
          ],
        ),
      ),
    );
  }

  /// Opens Report for reply [m]: who made it, where its provider takes
  /// reports, and Hide.
  Future<void> _report(WorkshopMessage m) async {
    final hide = await showContentReportDialog(
      context,
      content: ReportedContent.reply,
      modelRef: m.modelRef,
    );
    if (hide && mounted) await _ctl.setHidden(m.id, true);
  }

  String _stateText(AppLocalizations l10n, ProposalState s) => switch (s) {
    ProposalState.open => l10n.workshopStateOpen,
    ProposalState.applied => l10n.workshopStateApplied,
    ProposalState.discarded => l10n.workshopStateDiscarded,
    ProposalState.superseded => l10n.workshopStateSuperseded,
  };

  String _toolText(AppLocalizations l10n, WorkshopToolLine t) {
    final count = t.ok ? int.tryParse(t.detail) : null;
    final label = switch (t.tool) {
      'agents_list' =>
        count == null ? l10n.agentsTabAgents : l10n.workshopToolAgents(count),
      'skills_list' =>
        count == null ? l10n.agentsTabSkills : l10n.workshopToolSkills(count),
      'agent_get' => t.detail.isEmpty ? l10n.workshopToolAgent : t.detail,
      'skill_get' => t.detail.isEmpty ? l10n.workshopToolSkill : t.detail,
      'tools_list' => l10n.workshopToolTools,
      'schema_get' => l10n.workshopToolSchema,
      'mcp_servers_list' => l10n.mcpSettingsTitle,
      'web_search' => l10n.workshopToolWebSearch,
      'web_fetch' => l10n.workshopToolWebFetch,
      'document_check' =>
        t.ok
            ? l10n.workshopToolChecked(
                t.problems == 0
                    ? l10n.workshopToolCheckedOk
                    : l10n.workshopToolCheckedProblems(t.problems),
              )
            : l10n.workshopToolDraftCheck,
      // A deletion is a proposal too, applied from Changes (REG-309 line
      // 10; every `workshop` tool gets a named line, AGT-47 line 8).
      'document_propose' || 'item_delete_propose' =>
        t.ok ? l10n.workshopToolProposed : l10n.workshopToolNotProposed,
      'mcp_server_propose' =>
        t.ok
            ? l10n.workshopToolServerProposed
            : l10n.workshopToolServerNotProposed,
      _ => l10n.workshopToolUnknown,
    };
    if (t.declined) return l10n.workshopToolDeclined(label);
    if (!t.ok &&
        t.tool != 'document_propose' &&
        t.tool != 'item_delete_propose' &&
        t.tool != 'mcp_server_propose') {
      return l10n.workshopToolFailed(label);
    }
    return switch (t.tool) {
      'agents_list' ||
      'skills_list' ||
      'agent_get' ||
      'skill_get' ||
      'tools_list' ||
      'mcp_servers_list' ||
      'schema_get' => l10n.workshopToolLookedAt(label),
      'web_search' || 'web_fetch' => l10n.workshopToolOther(label),
      _ => label,
    };
  }
}

/// A reply's proposal and its state, drawn as Material's compact chip draws a
/// label but on as many lines as its words need: a [Chip] keeps its label on
/// one line and fades what doesn't fit, so at large text “Proposal: Ready to
/// apply” lost its end (XC-44).
class _ProposalChip extends StatelessWidget {
  const _ProposalChip(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final style = theme.textTheme.labelLarge?.copyWith(
      color: colors.onSurfaceVariant,
    );
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.xs),
          side: BorderSide(color: colors.outlineVariant),
        ),
      ),
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(10, 6, 16, 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            FirstLineIcon(
              AppIcons.workshop,
              style: style,
              size: 16,
              color: colors.primary,
            ),
            const SizedBox(width: 10),
            Flexible(child: WholeWordsText(label, style: style)),
          ],
        ),
      ),
    );
  }
}

/// The Workshop tool's target chooser: New agent, then every agent, the one
/// it works on marked; a tap closes the sheet with the pick (a null target
/// is New agent).
class _TargetSheet extends ConsumerWidget {
  const _TargetSheet({
    required this.currentAgentId,
    required this.newAgentCurrent,
  });

  final String? currentAgentId;
  final bool newAgentCurrent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final agents = ref.watch(agentLibraryProvider).agents;
    void pick(WorkshopTarget? target) =>
        Navigator.of(context).pop((target: target));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppPickerHeader(title: l10n.workshopChooseTarget),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.only(
              top: AppSpacing.sm,
              bottom: AppSpacing.md,
            ),
            children: [
              _row(
                context,
                // An avatar-wide slot, so New agent's name starts where the
                // agents' do (REG-263.8).
                leading: SizedBox(
                  width: AgentAvatar.defaultSize,
                  child: Icon(
                    AppIcons.add,
                    color: newAgentCurrent
                        ? Theme.of(context).colorScheme.primary
                        : null,
                  ),
                ),
                title: l10n.workshopNewAgent,
                subtitle: null,
                selected: newAgentCurrent,
                onTap: () => pick(null),
              ),
              for (final a in agents)
                _row(
                  context,
                  leading: AgentAvatar(
                    avatar: a.avatar,
                    name: a.name,
                    fallback: a.surface == AgentSurface.draw
                        ? AppIcons.settingsDraw
                        : AppIcons.agent,
                  ),
                  title: a.name,
                  subtitle: a.description.isEmpty ? null : a.description,
                  selected: a.id == currentAgentId,
                  onTap: () => pick(WorkshopTarget('agent', a.id)),
                ),
            ],
          ),
        ),
      ],
    );
  }

  /// A row as the agent picker's: the name and description keep the rows'
  /// colours and the choice ends in the primary tick, where `selected` alone
  /// would draw them in the primary blue (DESIGN.md §2, REG-232; owner,
  /// 2026-11-15, REG-263.8). `selected` still tells screen readers.
  Widget _row(
    BuildContext context, {
    required Widget leading,
    required String title,
    required String? subtitle,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Semantics(
      selected: selected,
      child: ListTile(
        leading: leading,
        title: DefaultTextStyle.merge(
          style: TextStyle(
            color: theme.listTileTheme.titleTextStyle?.color ?? cs.onSurface,
          ),
          child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
        subtitle: subtitle == null
            ? null
            : Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color:
                      theme.listTileTheme.subtitleTextStyle?.color ??
                      cs.onSurfaceVariant,
                ),
              ),
        trailing: selected
            ? Icon(AppIcons.statusCheck, color: cs.primary)
            : null,
        selected: selected,
        onTap: onTap,
      ),
    );
  }
}
