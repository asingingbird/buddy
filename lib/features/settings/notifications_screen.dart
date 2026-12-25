import 'dart:async';

import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/nav_registry.dart';
import '../../l10n/app_localizations.dart';
import '../../services/nav/nav_config_provider.dart';
import '../../services/notification/notification_service.dart';
import '../../ui/app_icons.dart';
import '../../ui/page_end_padding.dart';
import '../../ui/relative_time.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_text_context_menu.dart';
import '../../ui/widgets/copy_button.dart';
import '../../ui/widgets/linked_text.dart';
import '../../ui/widgets/notice_badge.dart';
import '../../ui/widgets/top_bar.dart';
import '../../ui/widgets/whole_words_text.dart';
import '../agents/editor_back.dart';
import 'widgets/settings_section.dart';

class NotificationsScreen extends ConsumerWidget {
  const NotificationsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifications = ref.watch(notificationServiceProvider);
    final svc = ref.read(notificationServiceProvider.notifier);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final l10n = AppLocalizations.of(context);

    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        leading: const TopBarBackButton(),
        leadingWidth: topBarLeadingWidth(1),
        title: Text(l10n.notificationsTitle),
      ),
      // Clear of a side system bar or cutout, as the top bar (XC-51), and
      // its end above the navigation bar (AGT-40.2).
      body: SafeArea(
        top: false,
        bottom: false,
        child: ListView(
          padding: withSystemBarBelow(
            context,
            const EdgeInsets.symmetric(
              horizontal: AppSpacing.lg,
              vertical: AppSpacing.md,
            ),
          ),
          children: [
            SettingsInfoBanner(text: l10n.notificationsBanner),
            const SizedBox(height: AppSpacing.lg),
            // The count and Clear all on the list's own header (owner,
            // 2026-11-13, NOTIF-2 A).
            Row(
              children: [
                Expanded(
                  child: SettingsSectionLabel(
                    label: notifications.isEmpty
                        ? l10n.notificationsRecent
                        : l10n.notificationsRecentCount(notifications.length),
                  ),
                ),
                if (notifications.isNotEmpty)
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      foregroundColor: context.appAccentText,
                    ),
                    onPressed: svc.clearAll,
                    icon: const Icon(AppIcons.delete, size: 16),
                    label: Text(l10n.notificationsClearAll),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),

            if (notifications.isEmpty)
              SettingsCard(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.lg,
                    vertical: AppSpacing.xl,
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: cs.primary.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(AppRadius.sm),
                        ),
                        child: Icon(
                          AppIcons.statusSuccess,
                          size: 22,
                          color: cs.primary,
                        ),
                      ),
                      const SizedBox(width: AppSpacing.md),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Words whole: the word drawn smaller where it
                            // can't fit (owner, 2026-11-11, XC-49; DESIGN.md
                            // §7).
                            WholeWordsText(
                              l10n.notificationsEmpty,
                              style: theme.textTheme.titleSmall?.copyWith(
                                color: cs.onSurface,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              l10n.notificationsEmptyDetail,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              )
            else
              SettingsCard(
                child: Column(
                  children: [
                    for (int i = 0; i < notifications.length; i++) ...[
                      _NotificationRow(
                        key: ValueKey(notifications[i].id),
                        notification: notifications[i],
                      ),
                      if (i < notifications.length - 1)
                        Divider(
                          height: 1,
                          thickness: 1,
                          indent: AppSpacing.md,
                          endIndent: AppSpacing.md,
                          color: context.appHairline,
                        ),
                    ],
                  ],
                ),
              ),
            const SizedBox(height: AppSpacing.xl),
          ],
        ),
      ),
    );
  }
}

/// The phrase of a notice that opens its remedy, and where it goes.
typedef NoticeLink = ({TextRange range, String route});

/// Each remedy phrase the catalogs put in a notice, in every language a notice
/// may have been raised in, with the page it names.
final List<(String, String)> _remedyPhrases = [
  for (final locale in AppLocalizations.supportedLocales)
    ...() {
      final l10n = lookupAppLocalizations(locale);
      String page(String name) => '${l10n.settingsTitle} → $name';
      return [
        (
          l10n.notificationsLinkDownloadModel,
          NotificationAction.speechModels.location,
        ),
        (page(l10n.settingsVoice), NotificationAction.voiceSettings.location),
        (page(l10n.settingsWebSearch), '/settings/search'),
        (page(l10n.settingsProviders), '/settings/providers'),
        (page(l10n.generalTitle), NotificationAction.generalSettings.location),
        // Call's Options sheet, Models tab: not a settings page (CALL-51).
        (
          '${l10n.chatOptions} → ${l10n.callModels}',
          NotificationAction.callModels.location,
        ),
      ];
    }(),
];

/// The tappable part of [notice]'s message: with a destination, the phrase
/// naming it, else the whole message; without one, the first phrase naming a
/// page; else none, as for a plain diagnostic error (owner, 2026-11-13,
/// NOTIF-2 A).
NoticeLink? noticeLink(AppNotification notice) {
  final message = notice.message;
  final destination = notice.action?.location;
  final first = _firstRemedyPhrase(message, route: destination);
  if (first != null || destination == null) return first;
  return (range: TextRange(start: 0, end: message.length), route: destination);
}

/// The first phrase in [message] naming one of [routes]' places, as the
/// centre links it, with where it goes, or null where it names none: Call's
/// error under the conversation links its "Options → Models" the same way
/// (owner, 2026-11-24), and its start warnings' "Download a free on-device
/// model" and "Settings → Voice & speech" (CALL-52 line 2).
NoticeLink? remedyLinkIn(String message, Iterable<String> routes) {
  NoticeLink? first;
  for (final route in routes) {
    final link = _firstRemedyPhrase(message, route: route);
    if (link != null &&
        (first == null || link.range.start < first.range.start)) {
      first = link;
    }
  }
  return first;
}

/// The first phrase in [message] naming a page, or [route]'s when given.
NoticeLink? _firstRemedyPhrase(String message, {String? route}) {
  NoticeLink? first;
  for (final (phrase, to) in _remedyPhrases) {
    if (route != null && to != route) continue;
    final start = message.indexOf(phrase);
    if (start < 0) continue;
    if (first != null && first.range.start <= start) continue;
    first = (
      range: TextRange(start: start, end: start + phrase.length),
      route: to,
    );
  }
  return first;
}

/// The name of the page [route] opens, in the app's language, for the link's
/// spoken label.
String noticePageName(AppLocalizations l10n, String route) =>
    switch (Uri.parse(route).path) {
      '/settings/voice' => l10n.settingsVoice,
      '/settings/search' => l10n.settingsWebSearch,
      '/settings/general' => l10n.generalTitle,
      '/call' => l10n.navCall,
      _ => l10n.settingsProviders,
    };

/// Opens [route]: a settings page over the centre, as Back returns to it; a
/// tool's own place (Call, its Options sheet) by going to it: its tab while
/// the tool is on the bar, else its page over Tools, with its Back to Tools,
/// as a tool off the bar always opens (REG-212, REG-309). A bar too narrow
/// for a tool it lists is the tool's own screen to see to.
///
/// Going there first closes the pages over the shell (the centre, and what
/// it was opened over: an editor, Network, a backup), one by one as Back
/// would, each asking its own question; where one stays, the user stays on
/// it and the tool doesn't open (owner, 2026-11-30, REG-320 A). So no
/// unsaved change is dropped unasked, no running backup or restore is
/// cancelled unasked, a finished restore keeps its Done page, and a shared
/// file's import, which ends as its page closes, always ends.
void openNoticeLink(BuildContext context, String route) {
  final uri = Uri.parse(route);
  if (uri.path.startsWith('/settings/')) {
    context.push(route);
    return;
  }
  unawaited(
    _goPastPages(
      GoRouter.of(context),
      ProviderScope.containerOf(context, listen: false),
      route,
    ),
  );
}

/// The navigator whose pages a link is closing: another link meanwhile (a
/// second tap) does nothing there. One that went (a restart) holds nothing.
NavigatorState? _closingPagesOf;

Future<void> _goPastPages(
  GoRouter router,
  ProviderContainer container,
  String route,
) async {
  final navigator = router.routerDelegate.navigatorKey.currentState;
  if (navigator != null && navigator.canPop()) {
    if (identical(_closingPagesOf, navigator) && navigator.mounted) return;
    _closingPagesOf = navigator;
    try {
      if (!await EditorBack.toFirstRoute(navigator)) return;
    } finally {
      if (identical(_closingPagesOf, navigator)) _closingPagesOf = null;
    }
  }
  final uri = Uri.parse(route);
  final tool = navRegistry
      .where((d) => isHubTool(d.id) && d.route == uri.path)
      .firstOrNull;
  final onBar =
      tool == null ||
      container.read(navConfigProvider).visible.contains(tool.id);
  router.go(
    onBar ? route : uri.replace(path: hubToolLocation(tool.id)).toString(),
  );
}

class _NotificationRow extends StatelessWidget {
  const _NotificationRow({super.key, required this.notification});

  final AppNotification notification;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final material = MaterialLocalizations.of(context);
    final at = notification.at.toLocal();

    final title = noticeTitle(l10n, notification);
    final titleStyle = theme.textTheme.labelMedium!.copyWith(
      color: cs.onSurface,
      fontWeight: FontWeight.w600,
    );
    final titleLine = StrutStyle.fromTextStyle(
      titleStyle,
      forceStrutHeight: true,
    );
    final bodyStyle = theme.textTheme.bodyMedium?.copyWith(
      color: cs.onSurface,
      height: 1.4,
    );
    final link = noticeLink(notification);

    // One unit for a screen reader: the title and time, then the message
    // with its link, then Copy and Delete; Tab follows the same order (the
    // centre's check, 2026-11-14).
    return Semantics(
      container: true,
      child: FocusTraversalGroup(
        policy: OrderedTraversalPolicy(),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.md,
            10,
            AppSpacing.sm,
            12,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // One borderless bar, centred: badge · title · time · Copy ·
              // Delete; where the five don't fit on a line, the time goes
              // under the title (owner, 2026-11-13, NOTIF-2 A).
              Row(
                children: [
                  NoticeBadge(level: notification.level),
                  const SizedBox(width: 10),
                  Expanded(
                    // The title's line box for both, so the time, centred,
                    // sits on the title's baseline: each on its own put the
                    // smaller time 0.8 px above, 1.5 px in Chinese (owner,
                    // 2026-11-14).
                    child: Wrap(
                      spacing: AppSpacing.sm,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(title, strutStyle: titleLine, style: titleStyle),
                        Tooltip(
                          message:
                              '${material.formatMediumDate(at)} '
                              '${material.formatTimeOfDay(TimeOfDay.fromDateTime(at), alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context))}',
                          child: Text(
                            formatRelativeTime(l10n, notification.at),
                            strutStyle: titleLine,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  // Copy the full alert text — the same CopyButton as chat
                  // and draw replies (compact = icon-only).
                  Semantics(
                    container: true,
                    sortKey: const OrdinalSortKey(2),
                    child: FocusTraversalOrder(
                      order: const NumericFocusOrder(2),
                      child: CopyButton(
                        text: notification.message,
                        compact: true,
                      ),
                    ),
                  ),
                  // Delete keeps the same 48 px target as Copy.
                  Semantics(
                    container: true,
                    sortKey: const OrdinalSortKey(3),
                    child: FocusTraversalOrder(
                      order: const NumericFocusOrder(3),
                      child: Consumer(
                        builder: (context, ref, _) => IconButton(
                          visualDensity: VisualDensity.standard,
                          constraints: const BoxConstraints.tightFor(
                            width: kIconButtonHighlight,
                            height: kIconButtonHighlight,
                          ),
                          icon: Icon(
                            AppIcons.close,
                            size: 18,
                            color: cs.onSurfaceVariant,
                          ),
                          onPressed: () => ref
                              .read(notificationServiceProvider.notifier)
                              .dismiss(notification.id),
                          tooltip: l10n.notificationsClearTooltip,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              // The full message, from the badge's edge, whole: the centre
              // is where a notice's detail is (owner, 2026-11-13, change 1),
              // so its remedy, the underlined phrase, is never scrolled out
              // of sight; the page scrolls (the centre's check, 2026-11-14).
              Semantics(
                container: true,
                sortKey: const OrdinalSortKey(1),
                child: FocusTraversalOrder(
                  order: const NumericFocusOrder(1),
                  child: Padding(
                    padding: const EdgeInsets.only(right: AppSpacing.sm),
                    child: SelectionArea(
                      contextMenuBuilder: appSelectionContextMenu,
                      child: LinkedText(
                        notification.message,
                        style: bodyStyle,
                        link: link?.range,
                        onLinkTap: link == null
                            ? null
                            : () => openNoticeLink(context, link.route),
                        linkSemanticsLabel: link == null
                            ? null
                            : l10n.notificationsLinkSemantics(
                                link.range.textInside(notification.message),
                                noticePageName(l10n, link.route),
                              ),
                        linkStyle: TextStyle(
                          color: context.appAccentText,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
