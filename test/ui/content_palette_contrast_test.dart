import 'package:buddy/ui/image_content_palette.dart';
import 'package:buddy/ui/tag_content_palette.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

double _contrast(Color a, Color b) {
  final x = a.computeLuminance();
  final y = b.computeLuminance();
  return ((x > y ? x : y) + 0.05) / ((x < y ? x : y) + 0.05);
}

void main() {
  test('sampled image text and persisted tag marks retain 4.5:1 contrast', () {
    for (var channel = 0; channel < 256; channel++) {
      final background = ImageContentPalette.sampledBackground(
        channel,
        channel,
        channel,
      );
      expect(
        _contrast(background, ImageContentPalette.contrastingInk(background)),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrast(
          background,
          TagContentPalette.selectionInk(background.toARGB32()),
        ),
        greaterThanOrEqualTo(4.5),
      );
    }
    for (final background in ImageContentPalette.annotationInks) {
      expect(
        _contrast(background, ImageContentPalette.contrastingInk(background)),
        greaterThanOrEqualTo(4.5),
      );
    }
  });

  test('status labels contrast with tinted pills in both appearances', () {
    for (final theme in [AppTheme.light(), AppTheme.dark()]) {
      final cs = theme.colorScheme;
      for (final tint in [
        cs.primary,
        cs.error,
        cs.tertiary,
        cs.onSurfaceVariant,
      ]) {
        for (final surface in [
          cs.surface,
          AppColors.surface(theme.brightness),
          AppColors.surfaceSecondary(theme.brightness),
        ]) {
          final background = Color.alphaBlend(
            tint.withValues(alpha: 0.12),
            surface,
          );
          expect(
            _contrast(cs.onSurface, background),
            greaterThanOrEqualTo(4.5),
          );
        }
      }
    }
  });

  test('selected switches reuse the foreground paired with their accent', () {
    for (final theme in [AppTheme.light(), AppTheme.dark()]) {
      final states = {WidgetState.selected};
      final foreground = theme.switchTheme.thumbColor!.resolve(states)!;
      final background = theme.switchTheme.trackColor!.resolve(states)!;
      expect(foreground, theme.colorScheme.onPrimary);
      expect(_contrast(foreground, background), greaterThanOrEqualTo(3));
    }
  });
}
