import 'dart:ui' show Locale, PlatformDispatcher;

import 'package:flutter/widgets.dart' show basicLocaleListResolution;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import 'ui_language_provider.dart';

/// The system's preferred locales, as [MaterialApp] sees them. The app keeps
/// it current ([update], from `didChangeLocales`): a system or per-app
/// language change while Buddy runs reaches the strings used outside the
/// widget tree (the Android "Finishing replies and pictures" notification
/// among them), not only the UI.
class SystemLocalesNotifier extends Notifier<List<Locale>> {
  @override
  List<Locale> build() => PlatformDispatcher.instance.locales;

  void update(List<Locale> locales) => state = locales;
}

final systemLocalesProvider =
    NotifierProvider<SystemLocalesNotifier, List<Locale>>(
      SystemLocalesNotifier.new,
    );

/// Provides the active [AppLocalizations] instance according to the selected
/// UI language or, for System, the system's locales resolved as [MaterialApp]
/// resolves them.
final appLocalizationsProvider = Provider<AppLocalizations>((ref) {
  final pinned = ref.watch(uiLanguageProvider).locale;
  final resolved = basicLocaleListResolution(
    pinned != null ? [pinned] : ref.watch(systemLocalesProvider),
    AppLocalizations.supportedLocales,
  );
  return lookupAppLocalizations(resolved);
});
