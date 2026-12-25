import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart' show ThemeMode;

import '../../data/repos/repos_provider.dart';
import 'setting_save.dart';

/// One persisted base size for all text; launcher labels remain fixed.
class UiTextSizeNotifier extends Notifier<double> {
  static const _key = 'ui.textSize';
  static const defaultSize = 14.0;
  static const minSize = 10.0;
  static const maxSize = 20.0;

  /// The Text size slider's divisions: 0.1 steps across the range.
  static final divisions = ((maxSize - minSize) * 10).round();

  /// The division [size] is shown at, 0 at [minSize] to [divisions] at
  /// [maxSize]: the nearest, so a size between two is at the one its
  /// one-decimal readout shows.
  static int divisionOf(double size) =>
      ((size.clamp(minSize, maxSize) - minSize) *
              divisions /
              (maxSize - minSize))
          .round();

  /// The size at [division], worked out as the slider works out its values,
  /// so the Smaller text and Larger text buttons give the very sizes the
  /// slider can (owner, 2026-11-26).
  static double atDivision(int division) =>
      minSize + division.clamp(0, divisions) * (maxSize - minSize) / divisions;

  int _revision = 0;

  @override
  double build() {
    Future.microtask(() {
      if (ref.mounted && _revision == 0) return load();
    });
    return defaultSize;
  }

  Future<void> load() async {
    final revision = _revision;
    final v = await ref.read(settingsRepoProvider).getDouble(_key);
    if (!ref.mounted || revision != _revision) return;
    state = v?.clamp(minSize, maxSize) ?? defaultSize;
  }

  Future<void> set(double size) async {
    final revision = ++_revision;
    final v = size.clamp(minSize, maxSize);
    state = v;
    await saveShownSetting(
      ref.container,
      () => ref.mounted,
      () => ref.read(settingsRepoProvider).setDouble(_key, v),
      // A newer choice decides for itself.
      restore: () async {
        if (revision == _revision) await load();
      },
    );
  }
}

final uiTextSizeProvider = NotifierProvider<UiTextSizeNotifier, double>(
  UiTextSizeNotifier.new,
);

/// Persisted appearance preference, loaded by the database gate before the app.
class UiThemeModeNotifier extends Notifier<ThemeMode> {
  static const _key = 'ui.themeMode';
  int _revision = 0;

  @override
  ThemeMode build() {
    Future.microtask(() {
      if (ref.mounted && _revision == 0) return load();
    });
    return ThemeMode.system;
  }

  Future<void> load() async {
    final revision = _revision;
    final value = await ref.read(settingsRepoProvider).getString(_key);
    if (!ref.mounted || revision != _revision) return;
    state = switch (value) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
  }

  Future<void> set(ThemeMode mode) async {
    final revision = ++_revision;
    state = mode;
    await saveShownSetting(
      ref.container,
      () => ref.mounted,
      () => ref.read(settingsRepoProvider).setString(_key, mode.name),
      restore: () async {
        if (revision == _revision) await load();
      },
    );
  }
}

final uiThemeModeProvider = NotifierProvider<UiThemeModeNotifier, ThemeMode>(
  UiThemeModeNotifier.new,
);
