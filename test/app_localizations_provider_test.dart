import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/settings/ui_language_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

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

  test('appLocalizationsProvider respects uiLanguageProvider', () async {
    container.read(uiLanguageProvider);
    await Future<void>.delayed(Duration.zero);
    await container.read(uiLanguageProvider.notifier).set(UiLanguage.zh);
    final l10n = container.read(appLocalizationsProvider);
    expect(l10n.localeName, 'zh');
  });

  test(
    'appLocalizationsProvider falls back to en/system when set to system',
    () async {
      container.read(uiLanguageProvider);
      await Future<void>.delayed(Duration.zero);
      await container.read(uiLanguageProvider.notifier).set(UiLanguage.system);
      final l10n = container.read(appLocalizationsProvider);
      expect(l10n, isA<AppLocalizations>());
    },
  );

  test('with System, appLocalizationsProvider follows the system locales as '
      'they change (CHK-69 F1)', () async {
    container.read(uiLanguageProvider);
    await Future<void>.delayed(Duration.zero);
    container.read(systemLocalesProvider.notifier).update(const [Locale('en')]);
    expect(container.read(appLocalizationsProvider).localeName, 'en');
    container.read(systemLocalesProvider.notifier).update(const [
      Locale('fr'),
      Locale('zh', 'CN'),
    ]);
    expect(container.read(appLocalizationsProvider).localeName, 'zh');
    await container.read(uiLanguageProvider.notifier).set(UiLanguage.en);
    expect(container.read(appLocalizationsProvider).localeName, 'en');
  });
}
