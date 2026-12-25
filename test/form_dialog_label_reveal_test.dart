import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/form_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';

// SET-46 line 4 (twenty-first review): a field brought back into a
// FormDialog's body shows with the 8 px above it, where its floating label
// sits, as the whole-dialog reveal does.
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  final typing = find.ancestor(
    of: find.byWidgetPredicate(
      (w) => w is EditableText && w.focusNode.hasFocus,
    ),
    matching: find.byType(TextField),
  );

  for (final scale in [1.0, 2.0]) {
    testWidgets('a field scrolled away and brought back by the keyboard '
        'shows 8 px of room above it (text ×$scale)', (tester) async {
      addTearDown(tester.view.reset);
      tester.view.physicalSize = const Size(600, 520);
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => FormDialog(
                      title: 'Rename',
                      onSubmit: () {},
                      submitLabel: 'Save',
                      cancelLabel: 'Cancel',
                      children: [
                        for (var i = 0; i < 14; i++) ...[
                          TextField(
                            autofocus: i == 2,
                            decoration: InputDecoration(
                              labelText: 'Name ${i + 1}',
                            ),
                          ),
                          const SizedBox(height: 8),
                        ],
                      ],
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(typing, findsOneWidget);
      // Scroll the body so the focused field is above its view.
      final scroll = find
          .ancestor(of: typing, matching: find.byType(Scrollable))
          .last;
      final state = tester.state<ScrollableState>(scroll);
      state.position.jumpTo(state.position.maxScrollExtent);
      await tester.pumpAndSettle();
      final view = tester.getRect(scroll);
      expect(tester.getRect(typing).bottom, lessThan(view.top));
      // A little keyboard comes up: the body brings the field back.
      tester.view.viewInsets = const FakeViewPadding(bottom: 40);
      await tester.pumpAndSettle();
      final shown = tester.getRect(scroll);
      final field = tester.getRect(typing);
      expect(field.top, greaterThanOrEqualTo(shown.top + 8 - 0.01));
      expect(field.bottom, lessThanOrEqualTo(shown.bottom + 0.01));
      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pumpAndSettle();
    });
  }
}
