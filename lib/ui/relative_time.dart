import '../l10n/app_localizations.dart';

/// Shared list timestamps retain History's seven-day relative/date boundary.
/// Future timestamps (clock skew) read as just now rather than negative ages.
String formatRelativeTime(AppLocalizations l10n, DateTime at, {DateTime? now}) {
  final difference = (now ?? DateTime.now()).difference(at);
  if (difference.inMinutes < 1) return l10n.relTimeJustNow;
  if (difference.inHours < 1) {
    return l10n.relTimeMinutes(difference.inMinutes);
  }
  if (difference.inDays < 1) return l10n.relTimeHours(difference.inHours);
  if (difference.inDays < 7) return l10n.relTimeDays(difference.inDays);
  return '${at.year}-${at.month.toString().padLeft(2, '0')}-${at.day.toString().padLeft(2, '0')}';
}
