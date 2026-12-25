import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:buddy/ui/widgets/quiet_notice.dart';
import 'package:buddy/ui/widgets/search_box.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

void main() {
  for (final dark in [false, true]) {
    testWidgets('notice text keeps AA contrast in ${dark ? 'dark' : 'light'}', (
      tester,
    ) async {
      await tester.pumpWidget(
        l10nHost(
          const QuietNotice(
            text: 'Important qualifier',
            icon: Icons.keyboard_outlined,
          ),
          scaffold: true,
          theme: dark ? AppTheme.dark() : AppTheme.light(),
        ),
      );
      final text = tester.widget<Text>(find.text('Important qualifier'));
      final box = tester.widget<DecoratedBox>(
        find.descendant(
          of: find.byType(QuietNotice),
          matching: find.byType(DecoratedBox),
        ),
      );
      final foreground = text.style!.color!.computeLuminance();
      final background = (box.decoration as BoxDecoration).color!
          .computeLuminance();
      final contrast = foreground > background
          ? (foreground + .05) / (background + .05)
          : (background + .05) / (foreground + .05);
      expect(contrast, greaterThanOrEqualTo(4.5));
    });
  }

  testWidgets('quiet notices expose their text without acting as a control', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      l10nHost(
        const QuietNotice(
          text: 'Private conversation',
          icon: Icons.visibility_off,
        ),
        scaffold: true,
        theme: AppTheme.dark(),
      ),
    );
    final node = tester.getSemantics(find.text('Private conversation'));
    expect(node.label, contains('Private conversation'));
    expect(node.flagsCollection.isButton, isFalse);
    expect(node.flagsCollection.isLiveRegion, isFalse);
    semantics.dispose();
  });

  testWidgets('history search remains editable and reports query changes', (
    tester,
  ) async {
    final controller = TextEditingController(text: 'old query');
    addTearDown(controller.dispose);
    final queries = <String>[];
    await tester.pumpWidget(
      l10nHost(
        HistorySearchField(controller: controller, onChanged: queries.add),
        scaffold: true,
        theme: AppTheme.light(),
      ),
    );
    await tester.enterText(find.byType(TextField), 'new query');
    await tester.pump();
    expect(controller.text, 'new query');
    expect(queries, ['new query']);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
      isTrue,
    );
  });

  testWidgets('history search is the app\'s 36 px search box at the default '
      'size and grows with larger text instead of cutting it (XC-40; owner, '
      '2026-12-01, BD-SEARCH-HEIGHT C)', (tester) async {
    final controller = TextEditingController(text: 'Shopping trip');
    addTearDown(controller.dispose);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final scale in [1.0, 2.0]) {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      await tester.pumpWidget(
        l10nHost(
          Align(
            alignment: Alignment.topCenter,
            child: HistorySearchField(
              controller: controller,
              onChanged: (_) {},
            ),
          ),
          scaffold: true,
          theme: AppTheme.light(),
        ),
      );
      final field = tester.getRect(find.byType(HistorySearchField));
      final line = tester.getRect(find.byType(EditableText));
      if (scale == 1.0) expect(field.height, SearchBox.height);
      // The whole line shows, with a little room above and below it.
      expect(line.top - field.top, greaterThanOrEqualTo(4), reason: '$scale');
      expect(field.bottom - line.bottom, greaterThanOrEqualTo(4));
    }
  });
}
