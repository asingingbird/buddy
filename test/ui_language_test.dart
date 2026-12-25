import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/services/settings/ui_language_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// The UI language is the foundation of localization: it must persist, and it
/// must map to the Locale handed to MaterialApp (null = follow the OS).
void main() {
  late AppDatabase db;
  late SettingsRepo settings;
  late ProviderContainer container;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    settings = SettingsRepo(db);
    container = ProviderContainer(
      overrides: [settingsRepoProvider.overrideWithValue(settings)],
    );
  });
  tearDown(() {
    container.dispose();
    db.close();
  });

  test('defaults to system, which means a null Locale', () {
    expect(container.read(uiLanguageProvider), UiLanguage.system);
    expect(
      container.read(uiLanguageProvider).locale,
      isNull,
      reason: 'null lets Flutter resolve the OS locale',
    );
  });

  test('each option maps to the right Locale', () {
    expect(UiLanguage.en.locale, const Locale('en'));
    expect(UiLanguage.zh.locale, const Locale('zh'));
  });

  test('a choice persists and is restored', () async {
    await container.read(uiLanguageProvider.notifier).set(UiLanguage.zh);
    expect(container.read(uiLanguageProvider), UiLanguage.zh);
    expect(await settings.getString('ui.language'), 'zh');

    // A fresh container (app restart) reads it back.
    final restarted = ProviderContainer(
      overrides: [settingsRepoProvider.overrideWithValue(settings)],
    );
    addTearDown(restarted.dispose);
    // build() loads asynchronously, so let the microtask run.
    restarted.read(uiLanguageProvider);
    await Future<void>.delayed(Duration.zero);
    expect(restarted.read(uiLanguageProvider), UiLanguage.zh);
  });

  test('stored ids are stable and unknown values fall back to system', () {
    // Ids must not be derived from the enum index: reordering the enum would
    // otherwise silently change what a stored value means.
    expect(UiLanguage.system.id, 'system');
    expect(UiLanguage.en.id, 'en');
    expect(UiLanguage.zh.id, 'zh');
    expect(UiLanguage.fromId('nonsense'), UiLanguage.system);
    expect(UiLanguage.fromId(null), UiLanguage.system);
  });

  test('every option is labelled in its own language', () {
    // A language menu must be readable to someone who cannot read the currently
    // active language.
    expect(UiLanguage.zh.label, '中文');
    expect(UiLanguage.en.label, 'English');
  });
}
