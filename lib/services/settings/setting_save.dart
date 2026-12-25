import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/log.dart';
import '../notification/notification_service.dart';
import 'app_localizations_provider.dart';

/// Saves a preference that applies at once: every setting on General (Theme,
/// Font, Text size, App language, Download from, Title model, Enter key and
/// Modifier key), on Voice & speech (the Dictation, Live STT and Read-aloud
/// models, the Voice, also on Call's Voice tab, SET-54.15 A, Speaking speed
/// and Recognition language), the Navigation bar and
/// Web access (the engine order, each Endpoint override switch and address;
/// SET-42 line 8). Weather's Air quality source sheet saves its token and
/// source through it too, though they apply only on Save (owner,
/// 2026-12-01, WEATHER-TOKEN.3 A), and Weather's °C/°F switch its unit,
/// which is used only once saved (TOOLS-54 line 8).
///
/// If [write] fails, [restore] puts the stored value back on screen and an
/// error, kept in Notifications, says the setting wasn't saved, so what the
/// screen shows is what Buddy uses next time (owner, 2026-11-08, SET-27.1;
/// SET-29).
/// [mounted] tells whether the caller (its ref or widget) is still there.
Future<void> saveShownSetting(
  ProviderContainer container,
  bool Function() mounted,
  Future<void> Function() write, {
  Future<void> Function()? restore,
}) async {
  try {
    await write();
  } catch (error, stack) {
    AppLog.error('settings', 'setting not saved', error, stack);
    try {
      await restore?.call();
    } catch (readError, readStack) {
      AppLog.error('settings', 'stored setting unread', readError, readStack);
    }
    if (!mounted()) return;
    // Read after [restore], so a restored App language words it too.
    container
        .read(notificationServiceProvider.notifier)
        .push(
          container.read(appLocalizationsProvider).settingSaveFailed,
          level: NotificationLevel.error,
          dedupeKey: 'settings.saveFailed',
        );
  }
}
