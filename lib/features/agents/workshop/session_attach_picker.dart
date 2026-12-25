import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/list_search.dart';
import '../../../data/repos/repos_provider.dart';
import '../../../data/repos/session_repo.dart';
import '../../../domain/llm/message.dart';
import '../../../l10n/app_localizations.dart';
import '../../../services/agents/agent_registry.dart';
import '../../../ui/app_icons.dart';
import '../../../ui/relative_time.dart';
import '../../../ui/tokens.dart';
import '../../../ui/widgets/app_picker_sheet.dart';
import '../../../ui/widgets/error_presenter.dart';
import '../../../ui/widgets/search_box.dart';
import '../../chat/chat_controller.dart';
import '../../draw/draw_controller.dart';
import '../../draw/draw_history_controller.dart';
import '../../draw/draw_history_drawer.dart';
import '../../models/model_display_name.dart';
import '../../providers/providers_controller.dart';
import '../../sessions/sessions_controller.dart';
import '../../share/share_conversation.dart';
import '../../share/share_page.dart';
import 'chat_evidence.dart';

/// What the Workshop's + panel attaches from a saved chat or Draw session:
/// the chosen turns as the helper reads them, the box's name for them, and
/// what they took in from outside the chat (REG-259, UNC-326).
typedef SessionAttachment = ({
  String transcript,
  String label,
  ChatEvidenceOutside outside,
});

/// Attach a session (owner request 28, 2026-11-16; so named 2026-11-17): the
/// user picks one of their saved chats or Draw sessions, newest first and
/// searchable as History lists them, then keeps all its turns or checks
/// some on the share screen's turn list. Null when they back out.
Future<SessionAttachment?> pickSessionAttachment(
  BuildContext context,
  WidgetRef ref,
) async {
  final picked = await showAppPickerSheet<_Attachable>(
    context: context,
    builder: (_) => const _SessionSheet(),
  );
  if (picked == null || !context.mounted) return null;
  final l10n = AppLocalizations.of(context);
  final pick = (label: l10n.workshopAttachTurns, icon: AppIcons.attachChat);
  if (picked.draw) {
    // The line the helper reads names an untitled Draw session as the sheet
    // lists it, in English (AGT-56); an untitled chat goes by its kind ("A
    // chat with…"), as its chip names it.
    final title = attachedDrawTitle(picked.title);
    final drawings = await ref.read(drawingsRepoProvider).forSession(picked.id);
    if (!context.mounted) return null;
    // Each card as Draw opens it: its newest version on show.
    final cards = [
      for (final card in drawSessionCards(drawings))
        (
          id: card.id,
          shown: card.versions.last,
          hidden: card.versions.any((v) => v.any((d) => d.hidden)),
        ),
    ];
    final turns = [
      for (final c in cards)
        ShareTurn(
          messageIds: {c.id},
          prompt: c.shown.first.prompt,
          // Its reference pictures are left out: one may be a copy of a
          // picture the user hid, which Draw covers.
          pictures: [
            if (!c.hidden)
              for (final d in c.shown) ShareImage.stored(d.attachmentId),
          ],
          model: c.hidden
              ? null
              : modelDisplayName(ref, c.shown.first.modelRef),
        ),
    ];
    final chosen = await pickTurns(context, turns: turns, pick: pick);
    if (chosen == null || !context.mounted) return null;
    final ids = {for (final t in chosen) ...t.messageIds};
    // A model the app no longer has is named in the line's language: the
    // helper reads it in English, the preview in the app's (AGT-56).
    String? modelName(String modelRef) =>
        ref.read(modelDisplayNameProvider(modelRef));
    final evidence = <DrawEvidenceCard>[
      for (final c in cards)
        if (ids.contains(c.id))
          (
            prompt: c.shown.first.prompt,
            model: modelName(c.shown.first.modelRef),
            modelRemoved: modelName(c.shown.first.modelRef) == null,
            request: c.shown.first.request,
            pictures: c.shown.length,
            notes: [
              for (final d in c.shown)
                if (d.request['responseText'] case final String text) text,
            ],
            hidden: c.hidden,
          ),
    ];
    final body = drawEvidenceTranscript(evidence);
    return (
      transcript:
          '${attachedSessionHeading(draw: true, title: title, chosen: chosen.length, total: turns.length)}'
          '\n\n$body',
      label: AttachedLabel.draw(
        picked.title,
        chosen.length,
        spans: drawEvidenceSpans(evidence),
        draws: drawEvidenceLines(evidence),
      ).encoded,
      // Draw runs no web search or MCP tool.
      outside: ChatEvidenceOutside.none,
    );
  }
  final stored = await ref.read(sessionRepoProvider).messagesFor(picked.id);
  if (!context.mounted) return null;
  final turns = chatShareTurns(
    [for (final s in stored) _shownMessage(s)],
    modelName: (r) => r == null ? null : modelDisplayName(ref, r),
    errorText: (e) => presentChatError(l10n, e),
  );
  final chosen = await pickTurns(context, turns: turns, pick: pick);
  if (chosen == null || !context.mounted) return null;
  final ids = {for (final t in chosen) ...t.messageIds};
  final kept = [
    for (final s in stored)
      if (ids.contains(s.id)) s,
  ];
  // A reply can repeat what an earlier one fetched, so what the chosen turns
  // took in from outside counts every reply up to the last of them.
  final last = stored.lastIndexWhere((s) => ids.contains(s.id));
  final agent = ref.read(agentLibraryProvider).agent(picked.agentId)?.name;
  // A summary's chat goes with its heading, and the title Buddy gave it, in
  // English (DATA-62).
  final title = chatTitleForModels(
    picked.title,
    seeded: startsWithSummarySeed(stored),
  );
  final firstId = stored.firstOrNull?.id;
  return (
    transcript:
        '${attachedSessionHeading(draw: false, title: title, agent: agent, chosen: chosen.length, total: turns.length)}'
        '\n\n${storedChatEvidenceTranscript(kept, firstId: firstId)}',
    label: AttachedLabel.chat(
      picked.title,
      chosen.length,
      spans: storedChatEvidenceSpans(kept, firstId: firstId),
    ).encoded,
    outside: storedChatEvidenceOutside(stored.sublist(0, last + 1)),
  );
}

/// A saved chat message as Chat reopens it for Share: the reply version the
/// user left shown, with its own text, sources, model and error, and whether
/// it was cut off, so the list marks it as Share does (CHAT-48.4 A).
ChatMessage _shownMessage(StoredMessage s) {
  final v = shownStoredVersion(s);
  return ChatMessage(
    id: s.id,
    role: s.message.role,
    text: v?.text ?? s.message.text,
    citations: v?.citations ?? s.citations,
    modelRef: v?.modelRef ?? s.message.modelRef,
    incomplete: v?.incomplete ?? s.incomplete,
    error: v?.error,
    imageFileIds: [
      for (final p in s.message.parts.whereType<ImagePart>()) p.fileId,
    ],
    docFiles: [
      for (final p in s.message.parts.whereType<FilePart>())
        DocAttachment(p.fileId, p.mime, p.name),
    ],
    hidden: s.hidden,
  );
}

/// A saved chat or Draw session in the picker.
class _Attachable {
  _Attachable.chat(SessionRow row)
    : draw = false,
      id = row.id,
      title = row.title,
      updatedAt = row.updatedAt,
      agentId = row.agentId,
      thumbnailId = '',
      imageCount = 0;

  _Attachable.draw(DrawSessionEntry e)
    : draw = true,
      id = e.sessionId,
      title = e.title,
      updatedAt = e.updatedAt,
      agentId = null,
      thumbnailId = e.thumbnailId,
      imageCount = e.imageCount;

  final bool draw;
  final String id;
  final String title;
  final int updatedAt;
  final String? agentId;
  final String thumbnailId;
  final int imageCount;
}

/// The user's saved chats, or with [draw] Draw sessions, newest first, as
/// their History lists find them for [query] (a chat by its title or words,
/// a Draw session by its title or prompts), without the ones deleted while
/// Undo is offered.
final _attachableProvider = FutureProvider.autoDispose
    .family<List<_Attachable>, ({bool draw, String query})>((ref, key) async {
      final query = key.query;
      if (key.draw) {
        final gone = ref.watch(drawPendingDeletionIdsProvider);
        // Every word typed, in the title or any prompt (XC-73.6 A).
        final filter = ListSearch(query);
        return [
          for (final e in await ref.watch(drawHistoryProvider.future))
            if (!gone.contains(e.sessionId) &&
                filter.matches([e.title, ...e.prompts]))
              _Attachable.draw(e),
        ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      }
      final sessions = ref.watch(sessionRepoProvider);
      final gone = ref.watch(chatPendingDeletionIdsProvider);
      final chats = query.isEmpty
          ? await sessions.allSessions()
          : await sessions.searchSessions(query);
      return [
        for (final s in chats)
          if (!gone.contains(s.id)) _Attachable.chat(s),
      ];
    });

/// The sheet of saved chats and Draw sessions in two tabs, Chats first
/// (owner, 2026-11-16, request 28 note 1), each with its own search; a tap
/// closes it with that one.
class _SessionSheet extends StatelessWidget {
  const _SessionSheet();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    // As the other pickers: while a short on-screen keyboard is up (a phone
    // on its side) the title and the tabs fold, the search is drawn compact
    // at the top and the results right under it; they return when it closes
    // (XC-50.9). The tab on show stays.
    final folded = AppPickerSheet.keyboardFoldOf(context);
    return DefaultTabController(
      length: 2,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!folded) AppPickerHeader(title: l10n.workshopAttachSessionTitle),
          if (!folded)
            TabBar(
              // Between the search box's edges, 16 px in, as the title and
              // rows (owner, 2026-11-18, REG-276.3 A).
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
              tabs: [
                Tab(text: l10n.workshopAttachTabChats),
                Tab(text: l10n.workshopAttachTabDraw),
              ],
            ),
          const Expanded(
            key: ValueKey('attach-tabs'),
            child: TabBarView(
              children: [_SessionList(draw: false), _SessionList(draw: true)],
            ),
          ),
        ],
      ),
    );
  }
}

/// One tab of the sheet: its search, then its chats or Draw sessions.
class _SessionList extends ConsumerStatefulWidget {
  const _SessionList({required this.draw});

  final bool draw;

  @override
  ConsumerState<_SessionList> createState() => _SessionListState();
}

class _SessionListState extends ConsumerState<_SessionList>
    with AutomaticKeepAliveClientMixin {
  String _query = '';

  /// The last list found, kept on show while a new search loads, as History
  /// keeps its list while it reloads.
  List<_Attachable>? _last;

  /// A row's least height.
  static const double _rowMinHeight = 64;

  // Each tab keeps its search while the other is shown.
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final query = _query.trim();
    final found = ref.watch(
      _attachableProvider((draw: widget.draw, query: query)),
    );
    final folded = AppPickerSheet.keyboardFoldOf(context);
    final search = Padding(
      // 8 px under the tabs (the layer rule, DESIGN.md §4).
      padding: AppPickerSheet.searchPadding(
        folded: folded,
        above: AppSpacing.sm,
      ),
      child: SearchBox(
        compact: folded,
        onChanged: (value) => setState(() => _query = value),
      ),
    );
    // A short line at the rows' 16 px edge, as the agent picker's empty one.
    Widget line(String text) => Align(
      alignment: AlignmentDirectional.topStart,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.sm,
        ),
        child: Text(
          text,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: context.appSecondaryText,
          ),
        ),
      ),
    );
    if (found case AsyncData(:final value)) _last = value;
    final list = found.hasError ? null : _last;
    final empty = widget.draw
        ? l10n.workshopAttachDrawEmpty
        : l10n.workshopAttachChatsEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        search,
        Expanded(
          child: switch (list) {
            _ when found.hasError => line(
              describeError(l10n, found.error!, context: ErrorContext.session),
            ),
            null => const Center(child: CircularProgressIndicator()),
            [] => line(query.isEmpty ? empty : l10n.historyNoMatches),
            _ => ListView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: const EdgeInsets.only(bottom: AppSpacing.md),
              children: [for (final a in list) _row(a, l10n)],
            ),
          },
        ),
      ],
    );
  }

  /// [a]'s row: Chat's speech bubble or the Draw session's thumbnail, its
  /// title (an untitled chat as its chip names it, Chat), and its time (a
  /// Draw session's picture count first).
  Widget _row(_Attachable a, AppLocalizations l10n) {
    final when = formatRelativeTime(
      l10n,
      DateTime.fromMillisecondsSinceEpoch(a.updatedAt),
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: _rowMinHeight),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
        leading: a.draw
            ? DrawSessionThumb(fileId: a.thumbnailId)
            : const SizedBox(
                width: 44,
                child: Center(child: Icon(AppIcons.navChat)),
              ),
        title: Text(
          a.title.isNotEmpty
              ? a.title
              : a.draw
              ? l10n.commonUntitled
              : l10n.navChat,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Text(
          [
            if (a.draw) l10n.drawHistoryImageCount(a.imageCount),
            when,
          ].join(' · '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        onTap: () => Navigator.of(context).pop(a),
      ),
    );
  }
}
