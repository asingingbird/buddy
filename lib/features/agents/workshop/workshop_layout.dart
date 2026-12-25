import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/repos/repos_provider.dart';
import '../../../services/settings/setting_save.dart';

/// On a window wide enough to split, whether the Workshop shows one pane with
/// Conversation and Changes tabs instead of the two side by side (owner,
/// 2026-11-16). Loaded with the other display settings before the app shows
/// ([databaseReadyProvider]), so the Workshop's first frame already has the
/// remembered layout.
class WorkshopUnifiedViewNotifier extends Notifier<bool> {
  static const key = 'workshop.unifiedView';
  int _revision = 0;

  @override
  bool build() {
    Future.microtask(() {
      if (ref.mounted && _revision == 0) return load();
    });
    return false;
  }

  Future<void> load() async {
    final revision = _revision;
    final v = await ref.read(settingsRepoProvider).getBool(key);
    if (!ref.mounted || revision != _revision) return;
    state = v ?? false;
  }

  Future<void> set(bool unified) async {
    final revision = ++_revision;
    state = unified;
    await saveShownSetting(
      ref.container,
      () => ref.mounted,
      () => ref.read(settingsRepoProvider).setBool(key, unified),
      restore: () async {
        if (revision == _revision) await load();
      },
    );
  }
}

final workshopUnifiedViewProvider =
    NotifierProvider<WorkshopUnifiedViewNotifier, bool>(
      WorkshopUnifiedViewNotifier.new,
    );
