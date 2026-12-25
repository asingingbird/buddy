import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/activity_registry.dart';
import '../../core/log.dart';
import '../../data/repos/session_repo.dart' show SessionRow;
import '../../l10n/app_localizations.dart';
import '../../services/notification/notification_service.dart';
import '../../services/notification/report.dart';
import '../../ui/app_icons.dart';
import '../../ui/relative_time.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/error_presenter.dart';
import '../../ui/widgets/history_drawer_page.dart';
import '../../ui/widgets/history_search_field.dart';
import '../../ui/widgets/rename_dialog.dart';
import '../../ui/widgets/whole_words_text.dart';
import '../chat/chat_controller.dart';
import 'sessions_controller.dart';

class HistoryDrawer extends ConsumerStatefulWidget {
  const HistoryDrawer({super.key});

  @override
  ConsumerState<HistoryDrawer> createState() => _HistoryDrawerState();
}

class _HistoryDrawerState extends ConsumerState<HistoryDrawer> {
  final _searchCtl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _searchCtl.text = ref.read(sessionsControllerProvider.notifier).query;
  }

  @override
  void dispose() {
    _searchCtl.dispose();
    super.dispose();
  }

  Future<void> _openSession(
    BuildContext context,
    String sessionId,
    bool isCurrent,
  ) async {
    try {
      if (!isCurrent) {
        await ref.read(chatControllerProvider.notifier).openSession(sessionId);
      }
    } catch (error) {
      if (context.mounted) {
        final notice = describeErrorNotice(
          AppLocalizations.of(context),
          error,
          context: ErrorContext.chat,
        );
        Report.errorFrom(
          ref,
          'chat',
          notice.message,
          summary: notice.summary,
          error: error,
        );
      }
      return;
    }
    if (context.mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final sessions = ref.watch(sessionsControllerProvider);
    final hiddenIds = ref.watch(chatPendingDeletionIdsProvider);
    final newChat = IconButton(
      icon: Icon(AppIcons.newChat, color: context.appAccent),
      tooltip: l10n.chatNewChat,
      onPressed: () {
        ref.read(chatControllerProvider.notifier).newSession();
        Navigator.of(context).pop();
      },
    );
    final search = HistorySearchField(
      controller: _searchCtl,
      onChanged: (q) => ref.read(sessionsControllerProvider.notifier).search(q),
    );
    Widget message(Widget text) => HistoryDrawerPage.message(
      title: l10n.historyConversations,
      action: newChat,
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
        child: sessions.when(
          // On first load (or reload) keep prior data visible instead of a
          // full-screen spinner; only spin when we truly have nothing yet —
          // and even then briefly, since the query is fast.
          skipLoadingOnReload: true,
          skipLoadingOnRefresh: true,
          loading: () => note(l10n.commonLoading),
          error: (e, _) =>
              message(Text(describeError(l10n, e, context: ErrorContext.chat))),
          data: (rawList) {
            final list = rawList
                .where((s) => !hiddenIds.contains(s.id))
                .toList();
            if (list.isEmpty) {
              return note(
                _searchCtl.text.isEmpty
                    ? l10n.historyEmpty
                    : l10n.historyNoMatches,
              );
            }
            // The conversation currently open in chat, so its row can be
            // highlighted. Read (not watched): the drawer is rebuilt each
            // time it opens, and picking a row closes it immediately.
            final currentId = ref
                .read(chatControllerProvider.notifier)
                .currentSessionId;
            return HistoryDrawerPage(
              title: l10n.historyConversations,
              action: newChat,
              search: search,
              itemCount: list.length,
              itemBuilder: (context, i) =>
                  _row(context, list[i], list[i].id == currentId),
            );
          },
        ),
      ),
    );
  }

  /// The row of conversation [s], highlighted when [isCurrent].
  Widget _row(BuildContext context, SessionRow s, bool isCurrent) {
    final l10n = AppLocalizations.of(context);
    // The buttons name the row they act on, as their tooltip and so their
    // spoken name (owner, 2026-11-11, XC-50.13).
    final title = s.title.isEmpty ? l10n.commonUntitled : s.title;
    return Semantics(
      selected: isCurrent,
      child: InkWell(
        onTap: () => _openSession(context, s.id, isCurrent),
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: Container(
          // Light blue wash marks the entry the user is viewing.
          decoration: isCurrent
              ? BoxDecoration(
                  color: Theme.of(
                    context,
                  ).colorScheme.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                )
              : null,
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              IconButton(
                icon: const Icon(AppIcons.navChat, size: 18),
                color: context.appSecondaryText,
                visualDensity: VisualDensity.standard,
                tooltip: l10n.historyOpenNamed(title),
                onPressed: () => _openSession(context, s.id, isCurrent),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    HistoryDrawerPage.rowTitle(context, title),
                    const SizedBox(height: 2),
                    HistoryDetailLine([
                      _relativeTime(l10n, s.updatedAt),
                    ], onWash: isCurrent),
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
                    current: s.title,
                  );
                  if (renamed == null) return;
                  await ref
                      .read(sessionsControllerProvider.notifier)
                      .rename(s.id, renamed);
                },
              ),
              IconButton(
                icon: const Icon(AppIcons.delete, size: 18),
                // Red, as every Delete, darker on the open row's highlight
                // (owner, 2026-11-19, MENU-2 A note and its answers).
                color: historyDeleteRed(context, onWash: isCurrent),
                visualDensity: VisualDensity.standard,
                tooltip: l10n.historyDeleteNamed(title),
                onPressed: () async {
                  final sessions = ref.read(
                    sessionsControllerProvider.notifier,
                  );
                  final chat = ref.read(chatControllerProvider.notifier);
                  final pending = ref.read(
                    chatPendingDeletionIdsProvider.notifier,
                  );
                  final wasOpen = chat.currentSessionId == s.id;
                  chat.stopSession(s.id);
                  if (wasOpen) chat.newSession();
                  final replacementId = chat.currentSessionId;
                  final replacementEpoch = chat.sessionOperationEpoch;
                  final replacementIncognito = ref
                      .read(chatControllerProvider)
                      .incognito;
                  pending.add(s.id);
                  final notices = ref.read(
                    notificationServiceProvider.notifier,
                  );
                  notices.hideToast();
                  final closed = notices.flashUndo(
                    l10n.historyItemDeleted,
                    onUndo: () async {
                      pending.remove(s.id);
                      if (wasOpen &&
                          chat.isUntouchedEmptySession(
                            sessionId: replacementId,
                            operationEpoch: replacementEpoch,
                            incognito: replacementIncognito,
                          )) {
                        try {
                          await chat.openSession(s.id);
                        } catch (error, stack) {
                          final notice = describeErrorNotice(
                            l10n,
                            error,
                            context: ErrorContext.chat,
                          );
                          AppLog.error('chat', notice.message, error, stack);
                          notices.push(
                            notice.message,
                            summary: notice.summary,
                            level: NotificationLevel.error,
                          );
                        }
                      }
                    },
                  );
                  // The open window and its delete are registered, so no
                  // backup starts while the session may still go.
                  await ActivityRegistry.instance.run(Activity.undo, () async {
                    final reason = await closed.closed;
                    if (reason == ToastDismissReason.action) {
                      return;
                    }
                    try {
                      await ActivityRegistry.instance.run(
                        Activity.undo,
                        () => sessions.delete(s.id),
                        automatic: true,
                      );
                      pending.remove(s.id);
                    } catch (error) {
                      pending.remove(s.id);
                      final message = l10n.removalHistoryFailed;
                      AppLog.error('chat', message, error);
                      notices.push(message, level: NotificationLevel.error);
                    }
                  });
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _relativeTime(AppLocalizations l10n, int ms) =>
      formatRelativeTime(l10n, DateTime.fromMillisecondsSinceEpoch(ms));
}
