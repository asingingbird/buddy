import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

double _contrast(Color a, Color b) {
  final first = a.computeLuminance();
  final second = b.computeLuminance();
  return first > second
      ? (first + .05) / (second + .05)
      : (second + .05) / (first + .05);
}

void main() {
  for (final brightness in Brightness.values) {
    testWidgets(
      'default filled buttons resolve accessible labels and icons in $brightness',
      (tester) async {
        final theme = brightness == Brightness.dark
            ? AppTheme.dark()
            : AppTheme.light();
        final background = brightness == Brightness.dark
            ? const Color(0xFF0A84FF)
            : const Color(0xFF0071E3);
        final foreground = brightness == Brightness.dark
            ? Colors.black
            : Colors.white;
        final states = WidgetStatesController();
        addTearDown(states.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Column(
                children: [
                  FilledButton(
                    statesController: states,
                    onPressed: () {},
                    child: const Text('New chat'),
                  ),
                  FilledButton.icon(
                    statesController: states,
                    onPressed: () {},
                    icon: const Icon(AppIcons.newChat),
                    label: const Text('New chat with icon'),
                  ),
                ],
              ),
            ),
          ),
        );

        for (final state in <WidgetState?>[
          null,
          WidgetState.hovered,
          WidgetState.focused,
          WidgetState.pressed,
        ]) {
          states.value = state == null ? {} : {state};
          await tester.pumpAndSettle();
          for (final label in ['New chat', 'New chat with icon']) {
            final labelContext = tester.element(find.text(label));
            final resolvedForeground = DefaultTextStyle.of(
              labelContext,
            ).style.color!;
            final button = find.ancestor(
              of: find.text(label),
              matching: find.byWidgetPredicate(
                (widget) => widget is FilledButton,
              ),
            );
            final material = tester.widget<Material>(
              find.descendant(of: button, matching: find.byType(Material)),
            );
            expect(material.color, background, reason: '$label, $state');
            expect(resolvedForeground, foreground, reason: '$label, $state');
            expect(
              _contrast(resolvedForeground, material.color!),
              greaterThanOrEqualTo(4.5),
              reason: '$label, $state',
            );
          }
          final iconContext = tester.element(find.byIcon(AppIcons.newChat));
          final resolvedIcon = IconTheme.of(iconContext).color!;
          expect(resolvedIcon, foreground, reason: '$state');
          expect(
            _contrast(resolvedIcon, background),
            greaterThanOrEqualTo(4.5),
          );
        }
      },
    );
  }
}
