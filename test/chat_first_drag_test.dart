import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// A first mouse drag in a freshly drawn reply selects what it passes over,
/// and Copy copies it, where a list item opens with a block too (a list, a
/// quote, a code block). Such an item's text joined the reply's selection
/// on a frame nothing asked for, so until the app drew one for another
/// reason the drag selected nothing and Copy copied nothing; a list item
/// opening with three lists was left out of Select all as well.
///
/// The reply is drawn as the app draws it: a frame only while one is asked
/// for ([WidgetTester.pumpAndSettle]).
void main() {
  String? copied;
  setUp(() => copied = null);

  /// [data] in a reply 800 px wide, drawn until no frame is asked for.
  Future<void> show(
    WidgetTester tester,
    String data, {
    String locale = 'en',
  }) async {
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
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nHost(
        locale: Locale(locale),
        Scaffold(
          body: SingleChildScrollView(
            child: AppMarkdown(data: data, fontSize: 16),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Where the text [at] characters into [word] is drawn, in the innermost
  /// text holding it.
  Offset place(WidgetTester tester, String word, int at) {
    final paragraph = tester.allRenderObjects
        .whereType<RenderParagraph>()
        .lastWhere((p) => p.text.toPlainText().contains(word));
    final offset = paragraph.text.toPlainText().indexOf(word) + at;
    return paragraph.localToGlobal(
      paragraph.getOffsetForCaret(TextPosition(offset: offset), Rect.zero) +
          const Offset(0, 6),
    );
  }

  /// Ctrl+[keys], one after the other.
  Future<void> press(WidgetTester tester, List<LogicalKeyboardKey> keys) async {
    for (final key in keys) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }
  }

  /// A mouse drag from [from] to [to], then Copy.
  Future<void> dragAndCopy(WidgetTester tester, Offset from, Offset to) async {
    final gesture = await tester.startGesture(
      from,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(Offset.lerp(from, to, 0.5)!);
    await tester.pump();
    await gesture.moveTo(to);
    await tester.pump();
    await gesture.up();
    await gesture.removePointer();
    await tester.pumpAndSettle();
    await press(tester, [LogicalKeyboardKey.keyC]);
  }

  // What each drag copies: the text from the first word's second character
  // to the last word's fourth (the second, in Chinese).
  for (final (what, locale, data, from, to, expected) in [
    (
      'a list that opens its item',
      'en',
      '- - Open the menu and choose Settings',
      ('Open', 1),
      ('Settings', 3),
      'pen the menu and choose Set',
    ),
    (
      'a numbered list that opens its item',
      'en',
      '1. 1. Open the menu and choose Settings',
      ('Open', 1),
      ('Settings', 3),
      'pen the menu and choose Set',
    ),
    (
      'a quote that opens its item',
      'en',
      '1. > Quoted at the start of the item',
      ('Quoted', 1),
      ('item', 3),
      'uoted at the start of the ite',
    ),
    (
      'a code block that opens its item',
      'en',
      '- ```\n  final total = price * count;\n  ```',
      ('final', 1),
      ('count', 3),
      'inal total = price * cou',
    ),
    (
      'a list that opens its item',
      'zh',
      '- - 打开菜单，选择设置',
      ('打开', 1),
      ('设置', 1),
      '开菜单，选择设',
    ),
    // Drawn on frames the app asks for itself: a guard.
    (
      'a list of one level',
      'en',
      '- alpha\n- item 1 b\n- item 2 c',
      ('alpha', 1),
      ('item 2', 3),
      'lpha\n• item 1 b\n• ite',
    ),
  ]) {
    testWidgets('a first drag in $what copies what it passed over, '
        '$locale', (tester) async {
      await show(tester, data, locale: locale);
      await dragAndCopy(
        tester,
        place(tester, from.$1, from.$2),
        place(tester, to.$1, to.$2),
      );
      expect(copied, expected);
    });
  }

  testWidgets('Select all takes the text of an item three lists open', (
    tester,
  ) async {
    await show(tester, '- - - Three lists open this line\n\nAfter.');
    final at = place(tester, 'After', 1);
    final gesture = await tester.startGesture(
      at,
      kind: PointerDeviceKind.mouse,
    );
    await gesture.up();
    await gesture.removePointer();
    await tester.pumpAndSettle();
    await press(tester, [LogicalKeyboardKey.keyA, LogicalKeyboardKey.keyC]);
    expect(copied, contains('Three lists open this line\n'));
    expect(copied, endsWith('\nAfter.'));
  });
}
