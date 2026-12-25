import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/side_app.dart';

/// REG-267 line 14: beside the rail, a tap in the strip under a far-side
/// inset (an iPhone on its side, 59 px each side; Android's 48 px bar on the
/// right) closes an open picker, as it did before the page's overlay ended
/// at the inset (CHAT-37.1 A), instead of going past it to the page.
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  Finder menu() => find.byWidgetPredicate(
    (widget) => widget is Material && widget.elevation == 8,
  );

  for (final inset in const [
    FakeViewPadding(left: 59, right: 59, bottom: 21),
    FakeViewPadding(top: 24, right: threeButtonBar),
  ]) {
    testWidgets('a tap under the far-side inset (${inset.right.toInt()} px) '
        'closes Translate\'s language picker', (tester) async {
      const size = Size(852, 393);
      final c = await pumpApp(tester, size: size, padding: inset);
      await go(tester, c, '/translate');
      final pill = find.byType(MenuPickerField<TranslateLang?>).first;
      final page = tester.renderObject(
        find.ancestor(of: pill, matching: find.byType(Scaffold)).first,
      );
      final strip = Offset(size.width - inset.right / 2, size.height / 2);
      bool pageHit() =>
          tester.hitTestOnBinding(strip).path.any((e) => e.target == page);
      // With nothing open the strip's touches reach the page under the bar.
      expect(pageHit(), isTrue);

      await tester.tap(pill);
      await tester.pumpAndSettle();
      expect(menu(), findsOneWidget);
      expect(pageHit(), isFalse);

      await tester.tapAt(strip);
      await tester.pumpAndSettle();
      expect(menu(), findsNothing);
      expect(pageHit(), isTrue);
      expect(tester.takeException(), isNull);
    });
  }
}
