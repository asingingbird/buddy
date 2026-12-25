import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repos/provider_repo.dart';
import '../../data/repos/repos_provider.dart';
import '../../data/repos/settings_repo.dart';
import 'setting_save.dart';

/// The former utility model now has one purpose: naming sessions.
const titleModelSettingKey = 'utility.modelRef';

Future<String?> sessionTitleModel(
  SettingsRepo settings, {
  required ProviderRepo providers,
  String? fallback,
}) async {
  final selected = await settings.getString(titleModelSettingKey);
  if (selected == null || selected.trim().isEmpty) return fallback;
  final slash = selected.indexOf('/');
  if (slash < 1) return fallback;
  final providerId = selected.substring(0, slash);
  if (!(await providers.allProviders()).any((p) => p.id == providerId)) {
    return fallback;
  }
  final modelId = selected.substring(slash + 1);
  return (await providers.modelsFor(providerId)).any((m) => m.id == modelId)
      ? selected
      : fallback;
}

class TitleModelNotifier extends Notifier<String?> {
  @override
  String? build() {
    final settings = ref.read(settingsRepoProvider);
    final revision = ++_revision;
    Future.microtask(() async {
      // Preserve an unavailable selection so Settings can explain it; only
      // automatic title requests treat that selection as unset.
      final value = await settings.getString(titleModelSettingKey);
      if (ref.mounted && revision == _revision) state = value;
    });
    return null;
  }

  int _revision = 0;

  Future<void> set(String? value) async {
    final revision = ++_revision;
    final chosen = value == null || value.trim().isEmpty ? null : value;
    state = chosen;
    final settings = ref.read(settingsRepoProvider);
    await saveShownSetting(
      ref.container,
      () => ref.mounted,
      () => chosen == null
          ? settings.remove(titleModelSettingKey)
          : settings.setString(titleModelSettingKey, chosen),
      // A newer choice decides for itself.
      restore: () async {
        final stored = await settings.getString(titleModelSettingKey);
        if (ref.mounted && revision == _revision) state = stored;
      },
    );
  }
}

final titleModelRefProvider = NotifierProvider<TitleModelNotifier, String?>(
  TitleModelNotifier.new,
);
