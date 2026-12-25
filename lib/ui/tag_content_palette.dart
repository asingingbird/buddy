import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';

/// Persisted, user-selected tag content; not a UI surface palette.
abstract final class TagContentPalette {
  static const blue = 0xFF4C6FFF;
  static const green = 0xFF06D6A0;
  static const cyan = 0xFF00BBF9;
  static const purple = 0xFF9B5DE5;
  static const yellow = 0xFFFFD166;
  static const pink = 0xFFEF476F;
  // Batch voice content retains its distinct stored orange.
  static const orange = 0xFFF77F00;

  // Keep the established order in each picker, as well as the persisted ARGB.
  static const modelChoices = [blue, green, cyan, purple, yellow, pink];
  static const providerChoices = [blue, green, pink, yellow, purple, cyan];

  /// [argb]'s name, as a swatch's screen-reader label says it: “Tag color:
  /// Blue” / “标签颜色：蓝色” (owner, 2026-11-28, SET-54.16 A). Null for a
  /// colour outside the palette, which the label names by its hex code.
  static String? nameOf(AppLocalizations l10n, int argb) => switch (argb) {
    blue => l10n.colorNameBlue,
    green => l10n.colorNameGreen,
    cyan => l10n.colorNameCyan,
    purple => l10n.colorNamePurple,
    yellow => l10n.colorNameYellow,
    pink => l10n.colorNamePink,
    orange => l10n.colorNameOrange,
    _ => null,
  };

  // Tags carry the user's chosen colour across themes and exports, so replacing
  // their stored ARGB with a theme role would erase meaningful identification.
  static Color swatch(int argb) => Color(argb);

  // The selection mark must stay visible even on yellow or very dark swatches.
  static const _darkSelectionInk = Colors.black;
  static const _lightSelectionInk = Colors.white;

  static Color selectionInk(int argb) =>
      swatch(argb).computeLuminance() > 0.179128784747792
      ? _darkSelectionInk
      : _lightSelectionInk;
}
