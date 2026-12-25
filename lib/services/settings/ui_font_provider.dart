import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/log.dart';
import '../../data/repos/repos_provider.dart';
import '../../data/repos/settings_repo.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/app_font.dart';
import '../fonts/system_fonts.dart';
import '../notification/notification_service.dart';
import 'app_localizations_provider.dart';
import 'setting_save.dart';

/// Settings → General → Font: the family all app text is drawn in; null is
/// the system's. Loaded by the database gate before the app, as the other
/// `ui.*` settings, and carried by backups like them: a name from another
/// device that isn't installed here is kept, not applied
/// ([uiFontStateProvider]).
class UiFontFamilyNotifier extends Notifier<String?> {
  static const key = 'ui.font';
  int _revision = 0;

  @override
  String? build() {
    Future.microtask(() {
      if (ref.mounted && _revision == 0) return load();
    });
    return null;
  }

  Future<void> load() async {
    final revision = _revision;
    final settings = ref.read(settingsRepoProvider);
    final v = await settings.getString(key);
    // Settings no longer read: the retired font for Chinese (the owner's
    // single picker, 2026-11-14), the OCR tool's Lines or Paragraphs
    // (2026-11-24), the currency list Convert once fetched (2026-11-26).
    // Best-effort: a failed removal on a full disk must not keep the app
    // from opening (REG-283).
    for (final retired in SettingsRepo.retiredKeys) {
      try {
        if (await settings.getString(retired) != null) {
          await settings.remove(retired);
        }
      } on Object catch (error, stack) {
        AppLog.error('settings', 'could not remove $retired', error, stack);
      }
    }
    if (!ref.mounted || revision != _revision) return;
    state = v == null || v.trim().isEmpty ? null : v;
  }

  Future<void> set(String? family) async {
    final revision = ++_revision;
    final chosen = family == null || family.trim().isEmpty ? null : family;
    state = chosen;
    final settings = ref.read(settingsRepoProvider);
    await saveShownSetting(
      ref.container,
      () => ref.mounted,
      () => chosen == null
          ? settings.remove(key)
          : settings.setString(key, chosen),
      // A newer choice decides for itself.
      restore: () async {
        if (revision == _revision) await load();
      },
    );
  }
}

final uiFontFamilyProvider = NotifierProvider<UiFontFamilyNotifier, String?>(
  UiFontFamilyNotifier.new,
);

/// The stored font against this device's ([systemFontsProvider]).
class UiFontState {
  const UiFontState({
    this.family,
    this.familyMissing = false,
    this.listed = false,
  });

  /// The stored name (null: the system's).
  final String? family;

  /// The stored font isn't installed here, so the system's is used.
  final bool familyMissing;

  /// The device's fonts have been listed (not yet, or the listing failed:
  /// false), so [familyMissing] is known.
  final bool listed;

  /// The font as drawn: a missing one is left out, so the system's is used.
  /// While the device's fonts are being listed a stored one is applied (the
  /// engine falls back for a name it can't find).
  AppFont get applied => AppFont(family: familyMissing ? null : family);
}

final uiFontStateProvider = Provider<UiFontState>((ref) {
  final family = ref.watch(uiFontFamilyProvider);
  // The device's fonts are only listed once a font is chosen.
  if (family == null) return const UiFontState();
  // During a relisting, the previous list stands.
  final installed = ref.watch(systemFontsProvider).value;
  if (installed == null) return UiFontState(family: family);
  final missing = !installed.any((f) => f.family == family);
  // Installed while Buddy was in the background: list again on return, so
  // the font applies without a restart (the picker lists again on opening).
  if (missing) {
    final listener = AppLifecycleListener(
      onResume: () {
        SystemFonts.forget();
        ref.invalidate(systemFontsProvider);
      },
    );
    ref.onDispose(listener.dispose);
  }
  return UiFontState(family: family, familyMissing: missing, listed: true);
});

/// The font the theme draws text in.
final appFontProvider = Provider<AppFont>(
  (ref) => ref.watch(uiFontStateProvider).applied,
);

/// Sets the system font back when the app language changes (App language,
/// or the system's when that is followed) to one the chosen font can't draw,
/// and says so in one saved warning that opens Settings → General (owner,
/// 2026-11-14: "if the current font does not support the language, reset
/// back to system default and send a notification"). Start-up counts as a
/// change too, since the system's language may have changed while Buddy was
/// closed: the app watches this once the gate has loaded the font and the
/// language, and the check waits for the font list without holding the
/// first frame (coordinator, 2026-11-15). A font this device doesn't list is
/// left alone (kept, unused) until it is listed (installed while Buddy runs,
/// or a listing that had failed succeeds), which counts as a change too
/// (REG-263 line 16).
final fontLanguageGuardProvider = Provider<void>((ref) {
  ref.listen<AppLocalizations>(appLocalizationsProvider, (previous, next) {
    if (previous == null || previous.localeName == next.localeName) return;
    resetFontIfUnsupported(ref, next);
  });
  // The stored font listed, after it was missing or its listing had failed:
  // it now draws the app, so check it as a switch would. Through the font's
  // state rather than the font list, which is only read once a font is
  // chosen. At start-up this and the check below may both run; the second
  // finds the font already set back.
  ref.listen<UiFontState>(uiFontStateProvider, (previous, next) {
    if (previous == null ||
        (previous.listed && !previous.familyMissing) ||
        !next.listed ||
        next.familyMissing ||
        next.family == null ||
        previous.family != next.family) {
      return;
    }
    resetFontIfUnsupported(ref, ref.read(appLocalizationsProvider));
  });
  // After this build: the check may set the font back.
  Future.microtask(() {
    if (ref.mounted) {
      return resetFontIfUnsupported(ref, ref.read(appLocalizationsProvider));
    }
  });
});

/// [fontLanguageGuardProvider]'s check for the app now in [l10n]'s language.
Future<void> resetFontIfUnsupported(Ref ref, AppLocalizations l10n) async {
  final family = ref.read(uiFontFamilyProvider);
  if (family == null) return;
  final List<SystemFont> installed;
  try {
    installed = await ref.read(systemFontsProvider.future);
  } catch (_) {
    return; // Without the list, what the font draws is unknown.
  }
  if (!ref.mounted || ref.read(uiFontFamilyProvider) != family) return;
  final font = installed.where((f) => f.family == family).firstOrNull;
  final language = l10n.localeName.split('_').first;
  if (font == null || font.supports(language)) return;
  await ref.read(uiFontFamilyProvider.notifier).set(null);
  if (!ref.mounted) return;
  // The centre's message names the page to pick another font on; the toast
  // says what happened in short (owner, 2026-11-15, REG-263.22 B).
  final zh = language == 'zh';
  ref
      .read(notificationServiceProvider.notifier)
      .push(
        zh ? l10n.fontResetChinese(family) : l10n.fontResetEnglish(family),
        summary: zh
            ? l10n.fontResetChineseShort(family)
            : l10n.fontResetEnglishShort(family),
        level: NotificationLevel.warning,
        action: NotificationAction.generalSettings,
      );
}
