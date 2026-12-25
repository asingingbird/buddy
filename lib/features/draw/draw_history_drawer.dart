import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/activity_registry.dart';
import '../../core/list_search.dart';
import '../../core/log.dart';
import '../../data/attachments/attachment_image.dart';
import '../../data/attachments/attachment_store_provider.dart';
import '../../l10n/app_localizations.dart';
import '../../services/notification/notification_service.dart';
import '../../ui/app_icons.dart';
import '../../ui/relative_time.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/error_presenter.dart';
import '../../ui/widgets/history_drawer_page.dart';
import '../../ui/widgets/history_search_field.dart';
import '../../ui/widgets/rename_dialog.dart';
import '../../ui/widgets/whole_words_text.dart';
import 'draw_controller.dart';
import 'draw_history_controller.dart';
import 'draw_missing_picture.dart';

class _PendingDeletionIds extends Notifier<Set<String>> {
  @override
  Set<String> build() => {};
  void add(String id) => state = {...state, id};
  void remove(String id) => state = {...state}..remove(id);
}

/// Draw sessions deleted from History while their Undo is still offered:
/// left out of every list of Draw sessions (History, the Workshop's Attach).
final drawPendingDeletionIdsProvider =
    NotifierProvider<_PendingDeletionIds, Set<String>>(_PendingDeletionIds.new);

/// History of past image generations, mirroring Chat's [HistoryDrawer].
/// Each entry is one attempt (a prompt + its produced images); tapping loads it
/// back into the canvas so it can be viewed and retried.
class DrawHistoryDrawer extends ConsumerStatefulWidget {
  const DrawHistoryDrawer({super.key});

  @override
  ConsumerState<DrawHistoryDrawer> createState() => _DrawHistoryDrawerState();
}

class _DrawHistoryDrawerState extends ConsumerState<DrawHistoryDrawer> {
  final _searchCtl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final history = ref.watch(drawHistoryProvider);
    final hiddenIds = ref.watch(drawPendingDeletionIdsProvider);
    final newCanvas = IconButton(
      icon: Icon(AppIcons.newCanvas, color: context.appAccent),
      tooltip: l10n.drawNewCanvas,
      onPressed: () {
        ref.read(drawControllerProvider.notifier).newCanvas();
        Navigator.of(context).pop();
      },
    );
    final search = HistorySearchField(
      controller: _searchCtl,
      onChanged: (q) => setState(() => _query = q.trim()),
    );
    Widget message(Widget text) => HistoryDrawerPage.message(
      title: l10n.drawHistoryTitle,
      action: newCanvas,
      search: search,
      message: text,
    );
    // Whole words, centred: a word too wide for the drawer is drawn just
    // small enough rather than split (owner, 2026-11-11, XC-50.15).
    Widget note(String text) => message(
      WholeWordsText(
        text,
        textAlign: TextAlign.center,
        style: AppTypography.body(
          context,
        ).copyWith(color: context.appSecondaryText),
      ),
    );

    return Drawer(
      width: AppSpacing.historyDrawerWidth(MediaQuery.sizeOf(context).width),
      backgroundColor: context.appSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.horizontal(
          right: Radius.circular(AppRadius.lg),
        ),
      ),
      child: SafeArea(
        child: history.when(
          skipLoadingOnReload: true,
          skipLoadingOnRefresh: true,
          loading: () => note(l10n.commonLoading),
          error: (e, _) =>
              message(Text(describeError(l10n, e, context: ErrorContext.tool))),
          data: (all) {
            final unhidden = all
                .where((e) => !hiddenIds.contains(e.sessionId))
                .toList();
            // Every word typed, in the title or any prompt (XC-73.6 A).
            final filter = ListSearch(_query);
            final list = filter.isEmpty
                ? unhidden
                : unhidden
                      .where((e) => filter.matches([e.title, ...e.prompts]))
                      .toList();
            if (list.isEmpty) {
              return note(
                _query.isEmpty ? l10n.drawHistoryEmpty : l10n.historyNoMatches,
              );
            }
            return HistoryDrawerPage(
              title: l10n.drawHistoryTitle,
              action: newCanvas,
              search: search,
              itemCount: list.length,
              itemBuilder: (context, i) => _row(context, list[i]),
            );
          },
        ),
      ),
    );
  }

  /// The row of drawing session [e].
  Widget _row(BuildContext context, DrawSessionEntry e) {
    final l10n = AppLocalizations.of(context);
    // The buttons name the row they act on, as their tooltip and so their
    // spoken name (owner, 2026-11-11, XC-50.13).
    final title = e.title.isEmpty ? l10n.commonUntitled : e.title;
    final selected =
        ref.watch(drawControllerProvider.notifier).currentSessionId ==
        e.sessionId;
    return Semantics(
      selected: selected,
      child: InkWell(
        onTap: () {
          ref.read(drawControllerProvider.notifier).openSession(e.sessionId);
          Navigator.of(context).pop();
        },
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: DecoratedBox(
          // The open drawing: Chat and Call's rounded wash.
          decoration: selected
              ? BoxDecoration(
                  color: Theme.of(
                    context,
                  ).colorScheme.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                )
              : const BoxDecoration(),
          child: Padding(
            padding: const EdgeInsets.only(
              left: AppSpacing.sm,
              top: AppSpacing.sm,
              bottom: AppSpacing.sm,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                DrawSessionThumb(fileId: e.thumbnailId),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      HistoryDrawerPage.rowTitle(context, title),
                      const SizedBox(height: 2),
                      // Part by part where it doesn't fit, as Call's: the
                      // time keeps its size (REG-247.34).
                      HistoryDetailLine(partLines: true, onWash: selected, [
                        l10n.drawHistoryImageCount(e.imageCount),
                        _relativeTime(l10n, e.updatedAt),
                      ]),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(AppIcons.edit, size: 18),
                  color: context.appSecondaryText,
                  visualDensity: VisualDensity.standard,
                  tooltip: l10n.historyRenameNamed(title),
                  onPressed: () async {
                    final renamed = await showRenameDialog(
                      context,
                      current: e.title,
                    );
                    if (renamed == null) return;
                    await ref
                        .read(drawHistoryProvider.notifier)
                        .renameSession(e.sessionId, renamed);
                  },
                ),
                IconButton(
                  icon: const Icon(AppIcons.delete, size: 18),
                  // Red, as every Delete, darker on the open row's highlight
                  // (owner, 2026-11-19, MENU-2 A note and its answers).
                  color: historyDeleteRed(context, onWash: selected),
                  visualDensity: VisualDensity.standard,
                  tooltip: l10n.historyDeleteNamed(title),
                  onPressed: () async {
                    final history = ref.read(drawHistoryProvider.notifier);
                    final draw = ref.read(drawControllerProvider.notifier);
                    draw.cancelSessionWork(e.sessionId);
                    final wasOpen = draw.currentSessionId == e.sessionId;
                    if (wasOpen) draw.newCanvas();
                    final replacementId = draw.currentSessionId;
                    final replacementEpoch = draw.navigationEpoch;
                    final replacementDraft = ref
                        .read(drawControllerProvider)
                        .draft;
                    final pending = ref.read(
                      drawPendingDeletionIdsProvider.notifier,
                    );
                    pending.add(e.sessionId);
                    final notices = ref.read(
                      notificationServiceProvider.notifier,
                    );
                    notices.hideToast();
                    final closed = notices.flashUndo(
                      l10n.historyItemDeleted,
                      onUndo: () {
                        if (wasOpen &&
                            draw.canRestoreDeletedSession(
                              replacementId,
                              replacementEpoch,
                              replacementDraft,
                            )) {
                          draw.openSession(e.sessionId);
                        }
                        pending.remove(e.sessionId);
                      },
                    );
                    // The open window and its delete are registered, so no
                    // backup starts while the drawing may still go.
                    await ActivityRegistry.instance.run(
                      Activity.undo,
                      () async {
                        final reason = await closed.closed;
                        if (reason == ToastDismissReason.action) {
                          return;
                        }
                        try {
                          await ActivityRegistry.instance.run(
                            Activity.undo,
                            () => history.deleteSession(e.sessionId),
                            automatic: true,
                          );
                        } catch (error) {
                          final message = l10n.removalHistoryFailed;
                          AppLog.error('draw', message, error);
                          notices.push(message, level: NotificationLevel.error);
                        } finally {
                          pending.remove(e.sessionId);
                        }
                      },
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _relativeTime(AppLocalizations l10n, int ms) =>
      formatRelativeTime(l10n, DateTime.fromMillisecondsSinceEpoch(ms));
}

/// A Draw session's thumbnail in a list of sessions: its newest picture on
/// show, or a blank tile when it has none.
///
/// Drawn from its attachment ([AttachmentImage]): the file is read only to
/// decode it, the image cache keeps the 44 px thumbnail under the
/// attachment's id and size, not a copy of the file, and a list opened again
/// reuses it (DRAW-41 line 3, as CHAT-52 for Chat's pictures).
class DrawSessionThumb extends ConsumerWidget {
  const DrawSessionThumb({super.key, required this.fileId});
  final String fileId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final blank = Container(color: context.appSurfaceSecondary);
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(color: context.appHairline),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: SizedBox(
          width: 44,
          height: 44,
          // A session with no picture on show has no id, and stays blank.
          child: fileId.isEmpty
              ? blank
              : Image(
                  // Its shorter side at the tile's 44 px × DPR: the tile
                  // crops it.
                  image: AttachmentImage.cover(
                    ref.read(attachmentStoreProvider),
                    fileId,
                    (44 * MediaQuery.devicePixelRatioOf(context)).round(),
                  ),
                  width: 44,
                  height: 44,
                  fit: BoxFit.cover,
                  gaplessPlayback: true,
                  // Not read: its file is gone.
                  errorBuilder: (_, _, _) => const DrawMissingPicture(size: 44),
                  frameBuilder: (_, child, frame, _) =>
                      frame == null ? blank : child,
                ),
        ),
      ),
    );
  }
}
