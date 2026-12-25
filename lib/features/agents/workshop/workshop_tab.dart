import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/nav_registry.dart';
import '../../../data/attachments/attachment_store_provider.dart';
import '../../../data/repos/agent_repo.dart';
import '../../chat/chat_controller.dart' show DocAttachment;
import '../../tools/tool_hub_return.dart';
import 'chat_evidence.dart';
import 'workshop_controller.dart';
import 'workshop_screen.dart';

/// What the Workshop tool opens on (design §7.1): a saved session, or a new
/// one on a target agent or skill, with a chat attached as evidence; with no
/// target, a new agent.
@immutable
class WorkshopRequest {
  const WorkshopRequest({
    this.sessionId,
    this.target,
    this.draftAgent,
    this.draftNewSkills = const {},
    this.draftSkill,
    this.attachedChat,
    this.attachedOutside = ChatEvidenceOutside.none,
    this.attachedLabel,
  });

  final String? sessionId;
  final WorkshopTarget? target;
  final Agent? draftAgent;
  final Map<String, Skill> draftNewSkills;
  final Skill? draftSkill;
  final String? attachedChat;

  /// What [attachedChat]'s replies took in from outside it.
  final ChatEvidenceOutside attachedOutside;
  final String? attachedLabel;

  /// What a session in [state] reopens on: its saved conversation, or,
  /// before its first message, what it was started on.
  factory WorkshopRequest.of(WorkshopState state) => state.sessionId != null
      ? WorkshopRequest(sessionId: state.sessionId)
      : WorkshopRequest(
          target: state.target,
          draftAgent: state.draftAgent,
          draftNewSkills: state.draftNewSkills,
          draftSkill: state.draftSkill,
          attachedChat: state.attachedChat,
          attachedOutside: state.attachedOutside,
          attachedLabel: state.attachedLabel,
        );
}

/// The Workshop tool's state, kept while its tab is hidden, and when its
/// branch is closed and built again (taken off the bar, opened from Tools).
@immutable
class WorkshopTabState {
  const WorkshopTabState({
    this.generation = 0,
    this.request = const WorkshopRequest(),
    this.back,
  });

  /// Bumped by every [WorkshopTab.open]: the tab starts afresh on [request],
  /// as the separate page it replaces did.
  final int generation;

  /// What the tab shows when it's built: its last session, or the target
  /// (and evidence) it was last started on.
  final WorkshopRequest request;

  /// The page the tab was opened from (Settings › Agents), where its Back
  /// returns; null where Back takes its usual way, to Chat.
  final RouteMatchList? back;
}

class WorkshopTab extends Notifier<WorkshopTabState> {
  @override
  WorkshopTabState build() => const WorkshopTabState();

  /// Starts the tab afresh on [request]; Back returns to [back].
  void open(WorkshopRequest request, {RouteMatchList? back}) =>
      state = WorkshopTabState(
        generation: state.generation + 1,
        request: request,
        back: back,
      );

  /// The tab moved on by itself (the session saved, its target changed):
  /// remember it without starting over.
  void keep(WorkshopRequest request) => state = WorkshopTabState(
    generation: state.generation,
    request: request,
    back: state.back,
  );

  /// Back no longer returns to the page the tab was opened from: the user
  /// moved on to other work in it, or went back.
  void dropBack() {
    if (state.back == null) return;
    state = WorkshopTabState(
      generation: state.generation,
      request: state.request,
    );
  }

  /// Unsent messages by the saved session they were typed in, for this run
  /// of the app: reopening a session (from History, or by coming back to it)
  /// shows its draft again, and a new session starts without it.
  final _drafts = <String, String>{};

  /// What else a saved session's message box held when the tool moved on
  /// from it, by session: given back once, by [takeExtras].
  final _extras = <String, WorkshopDraftExtras>{};

  /// Typed in a session not saved yet when another replaced it: that session
  /// is not in History to come back to, so the next one without a draft of
  /// its own takes it rather than drop it.
  String _carried = '';

  /// Keeps [text], typed in [sessionId] (null: not saved yet), as the tab
  /// moves on from it, and for a saved session [extras], with any files
  /// still kept for it from before (the screen closed while another session
  /// was loading in place): those wait for Send or the session's deletion.
  void keepDraft(
    String? sessionId,
    String text, {
    WorkshopDraftExtras extras = const WorkshopDraftExtras(),
  }) {
    if (sessionId == null) {
      _carried = text;
      return;
    }
    if (text.isEmpty) {
      _drafts.remove(sessionId);
    } else {
      _drafts[sessionId] = text;
    }
    final old = _extras.remove(sessionId);
    final kept = old == null ? extras : extras.withFilesOf(old);
    if (!kept.isEmpty) _extras[sessionId] = kept;
  }

  /// The message box's text for [sessionId] (null: a new session): its own
  /// draft, else what an unsaved session left.
  String takeDraft(String? sessionId) {
    final own = sessionId == null ? null : _drafts[sessionId];
    if (own != null) return own;
    final carried = _carried;
    _carried = '';
    return carried;
  }

  /// The files and chat kept with [sessionId]'s draft, handed back to its
  /// message box; null when it kept none.
  WorkshopDraftExtras? takeExtras(String sessionId) =>
      _extras.remove(sessionId);

  /// [sessionId] was deleted: its draft goes, and the files kept with it.
  void dropDraft(String sessionId) {
    _drafts.remove(sessionId);
    _discard(_extras.remove(sessionId)?.fileIds);
  }

  void _discard(Iterable<String>? fileIds) {
    if (fileIds == null) return;
    final store = ref.read(attachmentStoreProvider);
    for (final id in fileIds) {
      unawaited(store.discardIfUnreferenced(id));
    }
  }
}

/// What a saved Workshop session's message box held besides its text when
/// the tool moved on from it: the photos and files staged for its next
/// message (Undo gives a request's back there, REG-267 line 22), unsent
/// until Send, and the chat attached to it.
@immutable
class WorkshopDraftExtras {
  const WorkshopDraftExtras({
    this.imageFileIds = const [],
    this.docFiles = const [],
    this.attachedChat,
    this.attachedLabel,
    this.attachedOutside = ChatEvidenceOutside.none,
  });

  final List<String> imageFileIds;
  final List<DocAttachment> docFiles;
  final String? attachedChat;
  final String? attachedLabel;
  final ChatEvidenceOutside attachedOutside;

  bool get isEmpty =>
      imageFileIds.isEmpty && docFiles.isEmpty && attachedChat == null;

  Iterable<String> get fileIds => [
    ...imageFileIds,
    for (final d in docFiles) d.fileId,
  ];

  /// These, with [earlier]'s files not among them, and [earlier]'s chat
  /// while these have none.
  WorkshopDraftExtras withFilesOf(WorkshopDraftExtras earlier) =>
      WorkshopDraftExtras(
        imageFileIds: [
          ...imageFileIds,
          for (final id in earlier.imageFileIds)
            if (!imageFileIds.contains(id)) id,
        ],
        docFiles: [
          ...docFiles,
          for (final d in earlier.docFiles)
            if (!docFiles.any((x) => x.fileId == d.fileId)) d,
        ],
        attachedChat: attachedChat ?? earlier.attachedChat,
        attachedLabel: attachedChat != null
            ? attachedLabel
            : earlier.attachedLabel,
        attachedOutside: attachedChat != null
            ? attachedOutside
            : earlier.attachedOutside,
      );
}

final workshopTabProvider = NotifierProvider<WorkshopTab, WorkshopTabState>(
  WorkshopTab.new,
);

/// Opens the Workshop tool on [request] (design §7.1): its tab, or, when it
/// isn't on the bar, its branch with Tools lit, as a link opens any tool.
/// From a page over the bar (Settings › Agents) Back returns to that page;
/// from a tab (Chat's Improve) Back takes its usual way, to Chat.
void openWorkshop(BuildContext context, WorkshopRequest request) {
  final router = GoRouter.of(context);
  final here = router.routerDelegate.currentConfiguration;
  final overShell =
      here.matches.isNotEmpty && here.matches.last is! ShellRouteMatch;
  ProviderScope.containerOf(context, listen: false)
      .read(workshopTabProvider.notifier)
      .open(request, back: overShell ? here : null);
  router.go(navDestinationOf('workshop')!.route);
}

/// The Workshop tool (its tab, or its page over Tools): [WorkshopScreen] on
/// what [workshopTabProvider] holds, kept across tab switches.
class WorkshopTabScreen extends ConsumerStatefulWidget {
  const WorkshopTabScreen({super.key});

  @override
  ConsumerState<WorkshopTabScreen> createState() => _WorkshopTabScreenState();
}

class _WorkshopTabScreenState extends ConsumerState<WorkshopTabScreen> {
  /// While Back returns to the page the tab was opened from: this route's
  /// local history entry, which Back (the system's, the shell's or the back
  /// arrow) removes first.
  LocalHistoryEntry? _backEntry;

  /// The entry is being removed because Back no longer goes there, not
  /// because the user went back.
  bool _dropping = false;

  void _syncBack() {
    if (!mounted) return;
    final tab = ref.read(workshopTabProvider);
    final route = ModalRoute.of(context);
    // The tool's page over Tools goes back to Tools (REG-262): opened there,
    // the user has moved on from the page they came from.
    final pushed = isPushedToolPage(context);
    if (pushed && tab.back != null && _shownOverTools()) {
      ref.read(workshopTabProvider.notifier).dropBack();
      return;
    }
    final back = pushed ? null : tab.back;
    if (back != null && _backEntry == null && route != null) {
      final entry = _backEntry = LocalHistoryEntry(onRemove: () => _wentBack());
      route.addLocalHistoryEntry(entry);
    } else if (back == null) {
      final entry = _backEntry;
      if (entry == null) return;
      _dropping = true;
      entry.remove();
      _dropping = false;
    }
  }

  /// Whether this is the tool's page over Tools and the user is on it (not
  /// one left in the Tools branch while they work elsewhere).
  bool _shownOverTools() =>
      GoRouter.of(context).routerDelegate.currentConfiguration.uri.path ==
      hubToolLocation('workshop');

  void _wentBack() {
    _backEntry = null;
    if (_dropping || !mounted) return;
    final back = ref.read(workshopTabProvider).back;
    ref.read(workshopTabProvider.notifier).dropBack();
    if (back == null) return;
    final router = GoRouter.of(context);
    // After the pop that removed the entry has finished.
    WidgetsBinding.instance.addPostFrameCallback((_) => router.restore(back));
  }

  @override
  Widget build(BuildContext context) {
    final generation = ref.watch(
      workshopTabProvider.select((s) => s.generation),
    );
    ref.listen(workshopTabProvider.select((s) => s.generation), (_, _) {
      // A new request starts the tab afresh: a page left open over it (the
      // editor its last proposal opened) belonged to the session it replaces.
      final route = ModalRoute.of(context);
      if (route != null && !route.isCurrent) unawaited(_closeAbove(route));
    });
    ref.listen(workshopTabProvider.select((s) => s.back), (_, _) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncBack());
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncBack());
    final r = ref.read(workshopTabProvider).request;
    return WorkshopScreen(
      key: ValueKey(generation),
      inTab: true,
      sessionId: r.sessionId,
      target: r.target,
      draftAgent: r.draftAgent,
      draftNewSkills: r.draftNewSkills,
      draftSkill: r.draftSkill,
      attachedChat: r.attachedChat,
      attachedOutside: r.attachedOutside,
      attachedLabel: r.attachedLabel,
    );
  }

  /// Closes the pages over [route] one at a time, each as Back closes it, so
  /// an editor with changes asks Save changes? first (REG-261). Stops at a
  /// page that stays (it asked, or keeps the user there).
  Future<void> _closeAbove(ModalRoute<Object?> route) async {
    final navigator = Navigator.of(context);
    while (mounted && route.isActive && !route.isCurrent) {
      final top = _topRoute(navigator);
      await navigator.maybePop();
      if (identical(_topRoute(navigator), top)) return;
    }
  }

  /// [navigator]'s top route; nothing is popped.
  static Route<Object?>? _topRoute(NavigatorState navigator) {
    Route<Object?>? top;
    navigator.popUntil((r) {
      top = r;
      return true;
    });
    return top;
  }
}
