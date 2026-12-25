import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/primary_action_button.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final theme in [AppTheme.light(), AppTheme.dark()]) {
    testWidgets(
      'go action pairs ink and exposes an accessible target ${theme.brightness}',
      (tester) async {
        var presses = 0;
        final semantics = tester.ensureSemantics();
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Center(
                child: PrimaryActionButton(
                  tooltip: 'Go',
                  icon: AppIcons.send,
                  onPressed: () => presses++,
                ),
              ),
            ),
          ),
        );
        final button = tester.widget<IconButton>(find.byType(IconButton));
        expect(
          button.style!.foregroundColor!.resolve({}),
          theme.colorScheme.onPrimary,
        );
        expect(
          button.style!.backgroundColor!.resolve({}),
          theme.colorScheme.primary,
        );
        final luminances = [
          theme.colorScheme.primary.computeLuminance(),
          theme.colorScheme.onPrimary.computeLuminance(),
        ]..sort();
        expect(
          (luminances.last + 0.05) / (luminances.first + 0.05),
          greaterThanOrEqualTo(3),
        );
        expect(button.iconSize, 24);
        final size = tester.getSize(find.byType(IconButton));
        expect(size.width, greaterThanOrEqualTo(48));
        expect(size.height, greaterThanOrEqualTo(48));
        expect(
          tester.getSemantics(find.byType(IconButton)),
          matchesSemantics(
            tooltip: 'Go',
            isButton: true,
            hasEnabledState: true,
            isEnabled: true,
            hasTapAction: true,
            hasFocusAction: true,
            isFocusable: true,
          ),
        );
        await tester.tap(find.byType(IconButton));
        expect(presses, 1);
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: const Scaffold(
              body: PrimaryActionButton(
                tooltip: 'Go',
                icon: AppIcons.send,
                onPressed: null,
              ),
            ),
          ),
        );
        expect(
          tester.widget<IconButton>(find.byType(IconButton)).onPressed,
          isNull,
        );
        semantics.dispose();
      },
    );
  }
}
