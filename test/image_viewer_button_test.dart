import 'package:buddy/ui/widgets/image_viewer_button.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// REG-233.15 (owner, 2026-11-08, A): an image's focus outline shows only in
/// keyboard highlight mode, as PanelDropdown's does: a touch hides it while the
/// image keeps focus, and the next key brings it back.
void main() {
  testWidgets('a touch hides the focus outline and the next key brings it '
      'back', (tester) async {
    var opened = 0;
    await tester.pumpWidget(
      l10nHost(
        Column(
          children: [
            ImageViewerButton(
              onOpen: () => opened++,
              child: const SizedBox(width: 100, height: 100),
            ),
          ],
        ),
        scaffold: true,
      ),
    );
    final box = find.descendant(
      of: find.byType(ImageViewerButton),
      matching: find.byType(DecoratedBox),
    );
    BoxBorder? outline() =>
        (tester.widget<DecoratedBox>(box).decoration as BoxDecoration).border;
    bool focused() => Focus.of(tester.element(box)).hasFocus;

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(focused(), isTrue);
    expect(outline(), isNotNull, reason: 'Tab reaches the image and marks it');

    // A finger on the empty space below: touch mode, and the focus stays.
    final finger = await tester.startGesture(
      const Offset(200, 400),
      kind: PointerDeviceKind.touch,
    );
    await finger.up();
    await tester.pump();
    expect(FocusManager.instance.highlightMode, FocusHighlightMode.touch);
    expect(focused(), isTrue);
    expect(outline(), isNull);

    await tester.sendKeyEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(outline(), isNotNull, reason: 'the next key brings it back');

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(opened, 1, reason: 'Enter still opens the viewer');
  });
}
