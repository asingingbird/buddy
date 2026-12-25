import 'package:buddy/ui/widgets/app_text_area.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// Review 2026-11-23: a read-only text area (the OCR tool's text, Translate's
/// text sheet) is one Text per line, and Flutter joins selected Text widgets
/// with nothing between them, so a copy across lines ran them together.
void main() {
  testWidgets('a selection across lines is copied with its line breaks, a '
      'blank line as a blank line', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    const text = 'Milk 2.50\nEggs 3.10\n\nTotal 5.60';
    await tester.pumpWidget(
      l10nHost(
        const Padding(
          padding: EdgeInsets.all(16),
          child: AppTextArea.readOnly(text, readOnlyScrollable: false),
        ),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    final gesture = await tester.startGesture(
      tester.getTopLeft(find.byType(RichText).first) + const Offset(2, 6),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveBy(const Offset(20, 0));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    for (final key in [LogicalKeyboardKey.keyA, LogicalKeyboardKey.keyC]) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }
    expect(copied, text);
  });
}
