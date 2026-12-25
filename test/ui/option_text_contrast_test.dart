import 'package:buddy/app/nav_rail_button.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:buddy/ui/widgets/provider_actions_footer.dart';
import 'package:flutter/rendering.dart';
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
    final theme = brightness == Brightness.dark
        ? AppTheme.dark()
        : AppTheme.light();
    final cs = theme.colorScheme;
    test('XC24 text tokens meet AA on actual $brightness surfaces', () {
      final accent = AppColors.accentText(brightness);
      for (final surface in [
        cs.surface,
        cs.surfaceContainerLow,
        AppColors.surface(brightness),
      ]) {
        expect(_contrast(accent, surface), greaterThanOrEqualTo(4.5));
      }
      final menu = Color.alphaBlend(
        AppColors.accent(brightness).withValues(alpha: .12),
        theme.menuTheme.style!.backgroundColor!.resolve({})!,
      );
      expect(_contrast(accent, menu), greaterThanOrEqualTo(4.5));
      expect(
        _contrast(AppColors.optionText(brightness), cs.surfaceContainerHighest),
        greaterThanOrEqualTo(4.5),
      );
      // ignore: avoid_print
      print(
        'XC24 $brightness: card ${_contrast(accent, AppColors.surface(brightness)).toStringAsFixed(2)}, sheet ${_contrast(accent, cs.surfaceContainerLow).toStringAsFixed(2)}, menu ${_contrast(accent, menu).toStringAsFixed(2)}, Draw ${_contrast(AppColors.optionText(brightness), cs.surfaceContainerHighest).toStringAsFixed(2)}',
      );
    });
    testWidgets(
      'XC24 rendered menu and provider actions use accessible ink ($brightness)',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Column(
                children: [
                  MenuPickerField<String>.pill(
                    value: 'Selected',
                    items: const ['Selected', 'Other'],
                    itemLabel: (value) => value,
                    onChanged: (_) {},
                  ),
                  ProviderActionsFooter(
                    editLabel: 'Edit',
                    browseLabel: 'Browse',
                    modelLabel: 'Model',
                    removeLabel: 'Remove',
                    onEdit: () {},
                    onBrowse: () {},
                    onAddModel: () {},
                  ),
                ],
              ),
            ),
          ),
        );
        for (final label in ['Edit', 'Browse', 'Model']) {
          final context = tester.element(find.text(label));
          expect(
            DefaultTextStyle.of(context).style.color,
            AppColors.accentText(brightness),
          );
        }
        await tester.tap(find.text('Selected'));
        await tester.pumpAndSettle();
        final selected = tester.widgetList<Text>(find.text('Selected')).last;
        expect(selected.style!.color, AppColors.accentText(brightness));
      },
    );
    testWidgets('XC43 the lit nav label reads 4.5:1 on its wash and its icon '
        'stays the accent ($brightness)', (tester) async {
      NavItem item(String label, {required bool selected}) => NavItem(
        id: label,
        icon: Icons.chat_bubble_outline,
        activeIcon: Icons.chat_bubble,
        label: label,
        selected: selected,
        onTap: () {},
      );
      // The bar and the rail are both drawn on the app surface.
      final bar = AppColors.surface(brightness);
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: ColoredBox(
              color: bar,
              child: Row(
                children: [
                  NavRailButton(item: item('Chat', selected: true)),
                  NavRailButton(item: item('Draw', selected: false)),
                ],
              ),
            ),
          ),
        ),
      );
      Color inkOf(String label) => tester
          .renderObject<RenderParagraph>(find.text(label))
          .text
          .style!
          .color!;
      final lit = find.ancestor(
        of: find.text('Chat'),
        matching: find.byType(NavRailButton),
      );
      final wash = Color.alphaBlend(
        tester
            .widget<Material>(
              find.descendant(of: lit, matching: find.byType(Material)).first,
            )
            .color!,
        bar,
      );
      expect(_contrast(inkOf('Chat'), wash), greaterThanOrEqualTo(4.5));
      expect(
        tester
            .widget<Icon>(find.descendant(of: lit, matching: find.byType(Icon)))
            .color,
        AppColors.accent(brightness),
      );
      expect(wash, isNot(bar), reason: 'the wash still marks the lit button');
      // The other labels stay grey.
      expect(inkOf('Draw'), AppColors.secondaryText(brightness));
      // ignore: avoid_print
      print(
        'XC43 $brightness: lit label ${_contrast(inkOf('Chat'), wash).toStringAsFixed(2)}:1',
      );
    });
  }
}
