import 'dart:io';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/settings_picker_row.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

double contrast(Color ink, Color surface) {
  final a = Color.alphaBlend(ink, surface).computeLuminance();
  final b = surface.computeLuminance();
  return a > b ? (a + .05) / (b + .05) : (b + .05) / (a + .05);
}

void main() {
  test('XC-08 semantic status tokens cannot colour TextStyle', () {
    final colouredText = RegExp(
      r'(?:TextStyle\(|\.copyWith\()[^)]*AppColors\.system(?:Green|Orange|Red)',
      dotAll: true,
    );
    for (final file in Directory(
      'lib',
    ).listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      expect(
        colouredText.hasMatch(file.readAsStringSync()),
        isFalse,
        reason: file.path,
      );
    }
  });

  for (final brightness in Brightness.values) {
    final theme = brightness == Brightness.light
        ? AppTheme.light()
        : AppTheme.dark();
    test('XC-08 neutral and retained error roles meet AA in $brightness', () {
      final cs = theme.colorScheme;
      for (final surface in [cs.surface, cs.surfaceContainerHighest]) {
        expect(contrast(cs.onSurface, surface), greaterThanOrEqualTo(4.5));
      }
      // Retained error controls use surface, never surfaceContainerHighest.
      expect(contrast(cs.error, cs.surface), greaterThanOrEqualTo(4.5));
    });

    testWidgets('XC-08 warning ink and U09 Stop in $brightness', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Column(
              children: [
                SettingsPickerRow<int>(
                  icon: AppIcons.statusHelp,
                  title: 'Interruption',
                  value: 1,
                  items: const [1],
                  itemLabel: (_) => 'Always',
                  onChanged: (_) {},
                  help: 'Echo warning',
                ),
                Builder(
                  builder: (context) => OutlinedButton.icon(
                    style: LabeledStop.style(context),
                    onPressed: () {},
                    icon: LabeledStop.icon(context),
                    label: Text(LabeledStop.label(context)),
                  ),
                ),
                CircleStopButton(diameter: 40, onStop: () {}),
              ],
            ),
          ),
        ),
      );
      final warning = tester.widget<Text>(find.text('Echo warning'));
      expect(warning.style!.color, theme.colorScheme.onSurfaceVariant);
      final button = tester.widget<OutlinedButton>(find.byType(OutlinedButton));
      final ink = button.style!.foregroundColor!.resolve({})!;
      final surface = button.style!.backgroundColor!.resolve({})!;
      expect(ink, theme.colorScheme.error);
      expect(surface, theme.colorScheme.surface);
      expect(contrast(ink, surface), greaterThanOrEqualTo(4.5));
      // The circle Stop's ring and square sit on a light error fill over the
      // surface: non-text graphics need 3:1 against what they paint on.
      final fill = tester
          .widget<Material>(
            find
                .descendant(
                  of: find.byType(CircleStopButton),
                  matching: find.byType(Material),
                )
                .first,
          )
          .color!;
      final painted = Color.alphaBlend(fill, theme.colorScheme.surface);
      expect(
        contrast(theme.colorScheme.error, painted),
        greaterThanOrEqualTo(3),
      );
    });
  }
}
