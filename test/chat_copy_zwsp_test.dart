import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// CHAT-51 line 4: a copy from a Chinese reply holds no zero-width spaces,
/// which the CJK emphasis repair writes beside a bold span.
void main() {
  const reply = '我们比较了**三款**手机。\n\n它们的**重量**很轻。';

  Future<String?> copy(WidgetTester tester, {required bool all}) async {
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
    tester.view.physicalSize = const Size(600, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nHost(
        locale: const Locale('zh'),
        const Scaffold(
          body: Padding(
            padding: EdgeInsets.all(16),
            child: AppMarkdown(data: reply, fontSize: 16),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final first = find.textContaining('我们比较了').first;
    final gesture = await tester.startGesture(
      tester.getTopLeft(first) + const Offset(1, 6),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    if (all) {
      await gesture.up();
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    } else {
      await gesture.moveTo(
        tester.getTopRight(find.textContaining('很轻').last) +
            const Offset(-1, 6),
      );
      await tester.pump();
      await gesture.up();
    }
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    return copied;
  }

  for (final all in [false, true]) {
    testWidgets('a zh reply with bold copies without U+200B, '
        '${all ? 'select all' : 'drag'}', (tester) async {
      final copied = await copy(tester, all: all);
      expect(copied, '我们比较了三款手机。\n它们的重量很轻。');
    });
  }
}
