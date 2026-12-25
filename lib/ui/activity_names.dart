import '../core/activity_registry.dart';
import '../l10n/app_localizations.dart';

/// Running work as the backup busy line and the quit question name it: one
/// name per activity, joined with the catalog's list separator.
String activityNames(AppLocalizations l10n, Iterable<Activity> running) {
  String name(Activity activity) => switch (activity) {
    Activity.chat => l10n.navChat,
    Activity.draw => l10n.navDraw,
    Activity.call => l10n.navCall,
    Activity.workshop => l10n.agentsTabWorkshop,
    Activity.scribe => l10n.navScribe,
    Activity.translate => l10n.navTranslate,
    Activity.ocr => l10n.navOcr,
    Activity.dictionary => l10n.navLookup,
    Activity.weather => l10n.navWeather,
    Activity.currency => l10n.navConvert,
    Activity.modelDownload => l10n.backupBusyModelDownload,
    Activity.undo => l10n.backupBusyRemoval,
    Activity.settings => l10n.navSettings,
    Activity.notifications => l10n.settingsNotifications,
    Activity.cleanup => l10n.backupBusyCleanup,
    Activity.erase => l10n.aboutDeleteAll,
    Activity.backup => l10n.backupBackUp,
    Activity.restore => l10n.backupRestoreSection,
  };
  return running.map(name).join(l10n.listSeparator);
}
