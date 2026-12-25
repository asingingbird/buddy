import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/notification_toast_scope.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

/// The [MaterialApp] every widget test should pump a screen through.
///
/// A screen that reads its copy from `AppLocalizations.of(context)` THROWS
/// under a bare `MaterialApp` — the lookup is non-null, so a missing delegate is
/// a crash rather than English text. Localizing a screen would therefore break
/// its test in a way that looks unrelated to the change. Routing every host
/// through here means a screen can be localized without touching its test.
///
/// [locale] defaults to English so assertions on English copy hold whatever the
/// machine's language is; pass `Locale('zh')` to check a screen in Chinese.
Widget l10nHost(
  Widget home, {
  Locale locale = const Locale('en'),
  ThemeData? theme,
  bool scaffold = false,
  bool messages = false,
}) => MaterialApp(
  locale: locale,
  localizationsDelegates: appLocalizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  theme: theme,
  builder: messages
      ? (_, child) => NotificationToastScope(child: child!)
      : null,
  home: scaffold ? Scaffold(body: home) : home,
);

/// [l10nHost] for a screen reached through a router rather than pumped directly
/// — a test that drives real navigation needs `MaterialApp.router`, which takes
/// no `home`.
Widget l10nRouterHost(
  RouterConfig<Object> router, {
  Locale locale = const Locale('en'),
  ThemeData? theme,
}) => MaterialApp.router(
  routerConfig: router,
  locale: locale,
  localizationsDelegates: appLocalizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  theme: theme,
);

/// [l10nHost] under a Riverpod scope, for a screen that reads providers.
///
/// Takes an already-built [container] rather than overrides so the test can
/// still read state out of it (`container.read(...)`) after pumping.
Widget l10nProviderHost(
  ProviderContainer container,
  Widget home, {
  Locale locale = const Locale('en'),
  ThemeData? theme,
  bool scaffold = false,
}) => UncontrolledProviderScope(
  container: container,
  child: l10nHost(
    home,
    locale: locale,
    theme: theme,
    scaffold: scaffold,
    messages: true,
  ),
);

/// The app's light theme at a given theme font size, for the tests that assert
/// layout scales with it. Named here so a host call reads as one line.
ThemeData l10nTheme({double themeSize = 12}) =>
    AppTheme.light(themeSize: themeSize);
