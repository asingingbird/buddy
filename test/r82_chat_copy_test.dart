import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// CHAT-38 line 4: a selection across a reply's blocks copies them on lines
/// of their own, as they are drawn, not run together.
void main() {
  Future<String?> dragAndCopy(
    WidgetTester tester,
    String data, {
    required String from,
    required String to,
    String locale = 'en',
    bool collapsible = false,
  }) async {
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
        locale: Locale(locale),
        Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: AppMarkdown(
              data: data,
              fontSize: 16,
              collapsibleCodeBlocks: collapsible,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final start =
        tester.getTopLeft(find.textContaining(from).first) + const Offset(1, 6);
    final end =
        tester.getTopRight(find.textContaining(to).last) + const Offset(-1, 6);
    final gesture = await tester.startGesture(
      start,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(end);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    return copied;
  }

  for (final collapsible in [false, true]) {
    for (final (locale, first, last) in [
      ('en', 'Alpha paragraph', 'Omega paragraph'),
      ('zh', 'Alpha 第一段', 'Omega 最后一段'),
    ]) {
      testWidgets('a paragraph, a code block and a paragraph, $locale, '
          'collapsible $collapsible', (tester) async {
        final copied = await dragAndCopy(
          tester,
          '$first\n\n```dart\nfinal x = 1;\nfinal y = 2;\n```\n\n$last',
          from: first,
          to: last,
          locale: locale,
          collapsible: collapsible,
        );
        // The code block's language name is the header's label, not part
        // of the reply: left out (owner, 2026-11-18, CHAT-38.4 A).
        expect(copied, '$first\nfinal x = 1;\nfinal y = 2;\n$last');
      });
    }
  }

  testWidgets('a paragraph with inline code and a link stays one line', (
    tester,
  ) async {
    final copied = await dragAndCopy(
      tester,
      'Run `flutter test` before [the guide](https://example.com) says so.'
      '\n\nNext paragraph',
      from: 'Run',
      to: 'Next paragraph',
    );
    expect(copied, isNotNull);
    expect(copied!.split('\n'), hasLength(2));
    expect(copied.split('\n').last, 'Next paragraph');
  });

  testWidgets('a heading and a paragraph keep their lines', (tester) async {
    final copied = await dragAndCopy(
      tester,
      '## Plan\n\nShip it on Friday.',
      from: 'Plan',
      to: 'Ship it on Friday.',
    );
    expect(copied, 'Plan\nShip it on Friday.');
  });
}
