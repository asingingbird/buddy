import 'dart:ui' show Locale;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repos/repos_provider.dart';
import 'setting_save.dart';

/// The app's UI language.
///
/// [system] follows the OS locale (Flutter resolves it against
/// `AppLocalizations.supportedLocales`); the rest pin the UI regardless of the
/// device setting — people on an English phone often want a Chinese app, and
/// vice versa.
enum UiLanguage {
  system,
  en,
  zh;

  /// The stored value. Kept stable and independent of the enum's index so
  /// reordering this list can never silently change a user's saved choice.
  String get id => switch (this) {
    UiLanguage.system => 'system',
    UiLanguage.en => 'en',
    UiLanguage.zh => 'zh',
  };

  /// The locale to hand [MaterialApp]; null means "follow the system".
  Locale? get locale => switch (this) {
    UiLanguage.system => null,
    UiLanguage.en => const Locale('en'),
    UiLanguage.zh => const Locale('zh'),
  };

  /// Shown in the picker. The concrete languages are written in THEIR OWN
  /// language (the convention for language menus, so a reader who can't read the
  /// active one can still find theirs). [system] is the exception: it describes
  /// a behaviour rather than naming a language, so it is localized — see
  /// `languageSystemDefault` and [labelOf].
  String get label => switch (this) {
    UiLanguage.system => 'System default',
    UiLanguage.en => 'English',
    UiLanguage.zh => '中文',
  };

  static UiLanguage fromId(String? id) => switch (id) {
    'en' => UiLanguage.en,
    'zh' => UiLanguage.zh,
    _ => UiLanguage.system,
  };
}

/// Persisted UI language selection, applied at the [MaterialApp] level so every
/// string — including Flutter's own widget copy (text-selection menus, date
/// pickers) — switches at once.
class UiLanguageNotifier extends Notifier<UiLanguage> {
  static const _key = 'ui.language';
  int _revision = 0;

  @override
  UiLanguage build() {
    Future.microtask(load);
    return UiLanguage.system;
  }

  Future<void> load() async {
    final revision = _revision;
    final v = await ref.read(settingsRepoProvider).getString(_key);
    if (!ref.mounted || revision != _revision) return;
    state = UiLanguage.fromId(v);
  }

  Future<void> set(UiLanguage language) async {
    final revision = ++_revision;
    state = language;
    await saveShownSetting(
      ref.container,
      () => ref.mounted,
      () => ref.read(settingsRepoProvider).setString(_key, language.id),
      restore: () async {
        if (revision == _revision) await load();
      },
    );
  }
}

final uiLanguageProvider = NotifierProvider<UiLanguageNotifier, UiLanguage>(
  UiLanguageNotifier.new,
);
