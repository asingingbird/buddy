import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../services/notification/notification_service.dart';
import '../app_icons.dart';
import '../tokens.dart';

/// The title the notification centre gives [notice] beside its badge, which
/// its toast says first to a screen reader (XC-55): a missing voice-input
/// model's "Voice input", else its level's word.
String noticeTitle(AppLocalizations l10n, AppNotification notice) =>
    notice.action == NotificationAction.speechModels
    ? l10n.settingsVoiceVoiceInput
    : noticeLevelWord(l10n, notice.level);

/// [level]'s word: Error, Warning or Info.
String noticeLevelWord(AppLocalizations l10n, NotificationLevel level) =>
    switch (level) {
      NotificationLevel.error => l10n.notificationsLevelError,
      NotificationLevel.warning => l10n.notificationsLevelWarning,
      NotificationLevel.info => l10n.notificationsLevelInfo,
    };

/// The rounded square that carries a notice's level: a tint of the level's
/// colour behind its 18 px icon, as the toast and the notification centre
/// both draw it (owner, 2026-11-13, TOAST-2 A and NOTIF-2 A). A light
/// warning draws its icon in ink on the orange tint, since orange alone is
/// 1.89:1 on a light card.
class NoticeBadge extends StatelessWidget {
  const NoticeBadge({super.key, required this.level});

  final NotificationLevel level;

  static const double size = 28;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final light = Theme.of(context).brightness == Brightness.light;
    final (fill, ink, icon) = switch (level) {
      NotificationLevel.error => (
        cs.errorContainer,
        cs.error,
        AppIcons.statusErrorOutline,
      ),
      NotificationLevel.warning => (
        AppColors.systemOrange.withValues(alpha: 0.18),
        light ? cs.onSurface : AppColors.systemOrange,
        AppIcons.statusWarning,
      ),
      NotificationLevel.info => (
        cs.primary.withValues(alpha: 0.14),
        cs.primary,
        AppIcons.statusInfo,
      ),
    };
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(AppRadius.xs),
      ),
      child: Icon(icon, size: 18, color: ink),
    );
  }
}
