import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repos/repos_provider.dart';
import '../models/mirror/mirror_source.dart';
import 'setting_save.dart';

/// Which host Buddy downloads models from.
///
/// [auto] measures both mirrors and takes the faster one, which is right for
/// almost everyone: a VPN, a carrier route, or a bad afternoon at one site can
/// invert the answer, and guessing from locale gets it wrong. The explicit
/// choices exist for when someone knows their network better than a probe can
/// — a user who can only reach one of the two sites should not have to wait
/// for the other to time out on every download.
enum ModelHostPreference {
  auto,
  modelScopeCn,
  modelScopeAi;

  /// The stored value. Kept stable and independent of the enum's index so
  /// reordering this list can never silently change a user's saved choice.
  String get id => switch (this) {
    ModelHostPreference.auto => 'auto',
    ModelHostPreference.modelScopeCn => 'modelscope-cn',
    ModelHostPreference.modelScopeAi => 'modelscope-ai',
  };

  /// The host to pin to, or null when Buddy should measure.
  MirrorHost? get host => switch (this) {
    ModelHostPreference.auto => null,
    ModelHostPreference.modelScopeCn => MirrorHost.modelScopeCn,
    ModelHostPreference.modelScopeAi => MirrorHost.modelScopeAi,
  };

  static ModelHostPreference fromId(String? id) => switch (id) {
    'modelscope-cn' => ModelHostPreference.modelScopeCn,
    'modelscope-ai' => ModelHostPreference.modelScopeAi,
    _ => ModelHostPreference.auto,
  };
}

/// Persisted download-host selection.
class ModelHostNotifier extends Notifier<ModelHostPreference> {
  static const _key = 'models.host';

  @override
  ModelHostPreference build() {
    // The stored value is read after build returns, so the repo is captured
    // FIRST: this provider is watched by the download managers, and one of
    // those being disposed mid-read would otherwise leave the microtask
    // reaching through a dead ref.
    final repo = ref.read(settingsRepoProvider);
    var disposed = false;
    ref.onDispose(() => disposed = true);

    Future.microtask(() async {
      final v = await repo.getString(_key);
      if (disposed || v == null) return;
      state = ModelHostPreference.fromId(v);
    });
    return ModelHostPreference.auto;
  }

  int _revision = 0;

  Future<void> set(ModelHostPreference preference) async {
    final revision = ++_revision;
    state = preference;
    final repo = ref.read(settingsRepoProvider);
    await saveShownSetting(
      ref.container,
      () => ref.mounted,
      () => repo.setString(_key, preference.id),
      // A newer choice decides for itself.
      restore: () async {
        final stored = await repo.getString(_key);
        if (ref.mounted && revision == _revision) {
          state = ModelHostPreference.fromId(stored);
        }
      },
    );
  }
}

final modelHostProvider =
    NotifierProvider<ModelHostNotifier, ModelHostPreference>(
      ModelHostNotifier.new,
    );
