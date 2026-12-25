import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import 'tokens.dart' show contrastRatio;

/// Colours that are part of image content, never viewer or editor chrome.
abstract final class ImageContentPalette {
  // Annotation ink must survive export unchanged; theme colours would change
  // the user's drawing when switching appearance or reopening an image.
  static const annotationRed = Colors.red;
  static const annotationWhite = Colors.white;
  static const annotationBlack = Colors.black;
  static const annotationInks = <Color>[
    annotationRed,
    Colors.orange,
    Colors.yellow,
    Colors.green,
    Colors.blue,
    Colors.purple,
    annotationWhite,
    annotationBlack,
  ];

  /// [ink]'s name, as Annotate's swatch label says it: “Annotation color:
  /// Red” / “标注颜色：红色” (owner, 2026-11-28, SET-54.16 A). Null for a
  /// colour outside [annotationInks], which the label names by its hex code.
  static String? inkName(AppLocalizations l10n, Color ink) {
    // In [annotationInks]' order.
    final names = [
      l10n.colorNameRed,
      l10n.colorNameOrange,
      l10n.colorNameYellow,
      l10n.colorNameGreen,
      l10n.colorNameBlue,
      l10n.colorNamePurple,
      l10n.colorNameWhite,
      l10n.colorNameBlack,
    ];
    assert(names.length == annotationInks.length);
    final i = annotationInks.indexWhere((c) => c.toARGB32() == ink.toARGB32());
    return i < 0 ? null : names[i];
  }

  // Inpainting uses opaque keep pixels and transparent edit pixels. These
  // values describe the exported alpha mask, not the editor's background.
  static const maskKeep = annotationWhite;
  static const maskClearInk = annotationBlack;
  static final maskPreview = annotationRed.withValues(alpha: 0.5);

  // Sampled plates reproduce the source image rather than the app's surfaces.
  static Color sampledBackground(int red, int green, int blue) =>
      Color.fromARGB(255, red, green, blue);

  // A plate when the picture's pixels cannot be read: a light neutral grey,
  // never the app's surface, which a saved picture would keep (review
  // 2026-11-23).
  static const neutralPlate = Color(0xFFEDEDED);

  // Choose the higher-contrast extreme for an opaque sampled image plate.
  // The crossover of (L + .05)/.05 and 1.05/(L + .05) is ~.179;
  // even at that minimum the contrast is >4.5:1. A brightness heuristic of
  // .46 instead leaves mid-tone backgrounds with unreadable white text.
  static Color contrastingInk(Color background) =>
      background.computeLuminance() > 0.179128784747792
      ? annotationBlack
      : annotationWhite;

  // A translation drawn over a picture keeps its source text's colour,
  // 0xAARRGGBB, where that reads on the plate (3:1, the contrast for large
  // text and for graphics); otherwise, or when unknown, the plate's
  // contrasting black or white (IMG-8 A).
  static Color sourceInk(int? ink, Color plate) {
    if (ink == null) return contrastingInk(plate);
    final colour = sampledBackground(
      (ink >> 16) & 255,
      (ink >> 8) & 255,
      ink & 255,
    );
    return contrastRatio(colour, plate) >= 3 ? colour : contrastingInk(plate);
  }
}
