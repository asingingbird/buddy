import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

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
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  test(
    'appearance defaults follow the OS and use one readable text size',
    () async {
      expect(container.read(uiThemeModeProvider), ThemeMode.system);
      expect(
        container.read(uiTextSizeProvider),
        UiTextSizeNotifier.defaultSize,
      );
      await container.read(uiThemeModeProvider.notifier).load();
      await container.read(uiTextSizeProvider.notifier).load();
    },
  );

  for (final mode in ThemeMode.values) {
    test('persists and reloads ${mode.name} without a frame', () async {
      await container.read(uiThemeModeProvider.notifier).set(mode);
      expect(await settings.getString('ui.themeMode'), mode.name);
      final restarted = ProviderContainer(
        overrides: [settingsRepoProvider.overrideWithValue(settings)],
      );
      addTearDown(restarted.dispose);
      await restarted.read(uiThemeModeProvider.notifier).load();
      expect(restarted.read(uiThemeModeProvider), mode);
    });
  }

  test('unrecognized theme preference follows the system', () async {
    await settings.setString('ui.themeMode', 'unrecognized');
    await container.read(uiThemeModeProvider.notifier).load();
    expect(container.read(uiThemeModeProvider), ThemeMode.system);
  });

  test('one text preference persists, reloads and clamps', () async {
    await container.read(uiTextSizeProvider.notifier).set(18);
    expect(await settings.getDouble('ui.textSize'), 18);
    final restarted = ProviderContainer(
      overrides: [settingsRepoProvider.overrideWithValue(settings)],
    );
    addTearDown(restarted.dispose);
    await restarted.read(uiTextSizeProvider.notifier).load();
    expect(restarted.read(uiTextSizeProvider), 18);
    await restarted.read(uiTextSizeProvider.notifier).set(100);
    expect(restarted.read(uiTextSizeProvider), UiTextSizeNotifier.maxSize);
    await restarted.read(uiTextSizeProvider.notifier).set(0);
    expect(restarted.read(uiTextSizeProvider), UiTextSizeNotifier.minSize);
    expect(await settings.getDouble('ui.contentFontSize'), isNull);
    expect(await settings.getDouble('ui.themeFontSize'), isNull);
  });
}
