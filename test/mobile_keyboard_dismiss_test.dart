import 'dart:ui' show PointerDeviceKind;

import 'package:buddy/app/app.dart';
import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// A reply's text under the scope, as the app builds it; [extra] goes below.
Widget _replyApp({Widget extra = const SizedBox.shrink()}) => MaterialApp(
  localizationsDelegates: appLocalizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  builder: (context, child) => MobileKeyboardDismissScope(child: child!),
  home: Scaffold(
    body: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const AppMarkdown(data: 'alpha beta gamma delta', fontSize: 14),
          extra,
        ],
      ),
    ),
  ),
);

/// Records what is copied to the clipboard.
List<String> _mockClipboard(WidgetTester tester) {
  final copied = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      if (call.method == 'Clipboard.hasStrings') return {'value': false};
      return null;
    },
  );
  return copied;
}

Rect _replyRect(WidgetTester tester) =>
    tester.getRect(find.textContaining('alpha beta', findRichText: true).first);

/// Selects the reply's text from its start to [dx] px in, with the mouse.
Future<void> _mouseSelect(WidgetTester tester, double dx) async {
  final r = _replyRect(tester);
  final g = await tester.startGesture(
    Offset(r.left + 1, r.center.dy),
    kind: PointerDeviceKind.mouse,
  );
  await tester.pump();
  await g.moveTo(Offset(r.left + dx, r.center.dy));
  await tester.pump();
  await g.up();
  await g.removePointer();
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('mobile touch outside dismisses every EditableText focus', (
    tester,
  ) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MobileKeyboardDismissScope(child: child!),
        home: Scaffold(
          body: Column(
            children: [
              TextField(focusNode: focus, maxLines: 4),
              const Spacer(),
              TextButton(onPressed: () {}, child: const Text('Elsewhere')),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.byType(TextField));
    expect(focus.hasFocus, isTrue);

    await tester.tap(find.text('Elsewhere'), kind: PointerDeviceKind.mouse);
    await tester.pump();

    expect(focus.hasFocus, isFalse);
  });

  testWidgets('touching the active field keeps its focus', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MobileKeyboardDismissScope(child: child!),
        home: Scaffold(body: TextField(focusNode: focus)),
      ),
    );

    await tester.tap(find.byType(TextField));
    await tester.tap(find.byType(TextField));

    expect(focus.hasFocus, isTrue);
  });

  testWidgets('touching another field transfers focus without dismissal', (
    tester,
  ) async {
    final first = FocusNode();
    final second = FocusNode();
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MobileKeyboardDismissScope(child: child!),
        home: Scaffold(
          body: Column(
            children: [
              TextField(focusNode: first),
              TextField(focusNode: second),
            ],
          ),
        ),
      ),
    );

    await tester.tap(find.byType(TextField).first);
    await tester.tap(find.byType(TextField).last);

    expect(first.hasFocus, isFalse);
    expect(second.hasFocus, isTrue);
  });

  testWidgets(
    'tapping Select All on the selection toolbar keeps the field focused',
    (tester) async {
      final controller = TextEditingController(text: 'hello world');
      addTearDown(controller.dispose);
      final focus = FocusNode();
      addTearDown(focus.dispose);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) =>
              MobileKeyboardDismissScope(child: child!),
          home: Scaffold(
            body: TextField(controller: controller, focusNode: focus),
          ),
        ),
      );

      await tester.tap(find.byType(TextField));
      await tester.pump();
      expect(focus.hasFocus, isTrue);

      final editableState = tester.state<EditableTextState>(
        find.byType(EditableText),
      );
      // Place a collapsed cursor (as a long-press would) and show the
      // toolbar, so "Select all" is present on the menu.
      editableState.userUpdateTextEditingValue(
        controller.value.copyWith(
          selection: const TextSelection.collapsed(offset: 5),
        ),
        SelectionChangedCause.longPress,
      );
      editableState.showToolbar();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      final selectAll = find.byType(TextSelectionToolbarTextButton).first;
      expect(selectAll, findsOneWidget);

      // Down and up as separate steps (not tester.tap's atomic down+up): the
      // dismiss scope reacts on POINTER DOWN, so this is the only sequence
      // that can observe an unfocus racing the toolbar tap.
      final gesture = await tester.startGesture(
        tester.getCenter(selectAll),
        kind: PointerDeviceKind.touch,
      );
      await tester.pump();
      expect(
        focus.hasFocus,
        isTrue,
        reason:
            'tapping a selection-toolbar button must not unfocus the field '
            'on pointer down',
      );
      await gesture.up();
      await tester.pump();

      expect(
        focus.hasFocus,
        isTrue,
        reason: 'tapping a selection-toolbar button must not unfocus the field',
      );
      expect(controller.selection.baseOffset, 0);
      expect(controller.selection.extentOffset, controller.text.length);
    },
  );

  testWidgets('outside tap dismisses a field inside a dialog', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MobileKeyboardDismissScope(child: child!),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (context) => AlertDialog(
                  content: TextField(focusNode: focus, autofocus: true),
                  actions: [
                    TextButton(onPressed: () {}, child: const Text('Action')),
                  ],
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isTrue);

    await tester.tap(find.text('Action'), kind: PointerDeviceKind.touch);
    await tester.pump();

    expect(focus.hasFocus, isFalse);
  });

  testWidgets('selection toolbar action keeps the editable focused', (
    tester,
  ) async {
    final controller = TextEditingController(text: 'select this text');
    final focus = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MobileKeyboardDismissScope(child: child!),
        home: Scaffold(
          body: TextField(controller: controller, focusNode: focus),
        ),
      ),
    );
    await tester.tap(find.byType(TextField));
    controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: controller.text.length,
    );
    final editable = tester.state<EditableTextState>(find.byType(EditableText));
    editable.showToolbar();
    await tester.pumpAndSettle();

    expect(focus.hasFocus, isTrue);
    expect(find.text('Copy'), findsOneWidget);
    await tester.tap(find.text('Copy'), kind: PointerDeviceKind.touch);
    await tester.pump();

    expect(focus.hasFocus, isTrue);
  });

  // APP-31: on a computer the app is resumed, and a selection region that
  // loses the focus then clears its selection, so the scope must leave a
  // press on the focused region to the region.
  testWidgets(
    'a right-click on a reply\'s mouse selection offers Copy and copies it',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final copied = _mockClipboard(tester);
      await tester.pumpWidget(_replyApp());
      await tester.pumpAndSettle();
      await _mouseSelect(tester, 120);
      final r = _replyRect(tester);
      final right = await tester.startGesture(
        Offset(r.left + 40, r.center.dy),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await tester.pump();
      await right.up();
      await right.removePointer();
      await tester.pumpAndSettle();

      expect(find.text('Copy'), findsOneWidget);
      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();
      expect(copied, ['alpha be']);
    },
    variant: TargetPlatformVariant(const {
      TargetPlatform.linux,
      TargetPlatform.windows,
      TargetPlatform.macOS,
    }),
  );

  testWidgets('Shift+click extends a reply\'s mouse selection', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final copied = _mockClipboard(tester);
    await tester.pumpWidget(_replyApp());
    await tester.pumpAndSettle();
    await _mouseSelect(tester, 60);
    final r = _replyRect(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    final click = await tester.startGesture(
      Offset(r.left + 150, r.center.dy),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await click.up();
    await click.removePointer();
    await tester.pumpAndSettle(const Duration(milliseconds: 400));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(copied, ['alpha beta ']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a touch on a reply still takes a field\'s focus', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final field = FocusNode();
    addTearDown(field.dispose);
    await tester.pumpWidget(_replyApp(extra: TextField(focusNode: field)));
    await tester.tap(find.byType(TextField));
    await tester.pump();
    expect(field.hasFocus, isTrue);

    await tester.tap(
      find.textContaining('alpha beta', findRichText: true).first,
    );
    await tester.pumpAndSettle();

    expect(field.hasFocus, isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  // Only the region's own focus stays: a field outside it, or a control
  // inside it, still loses the focus to a press on a button in the region
  // (a button's tap doesn't hand the focus to the region).
  testWidgets('a press on a button in a reply takes a field\'s focus', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final field = FocusNode();
    addTearDown(field.dispose);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MobileKeyboardDismissScope(child: child!),
        home: Scaffold(
          body: Column(
            children: [
              SelectionArea(
                child: TextButton(onPressed: () {}, child: const Text('In')),
              ),
              TextField(focusNode: field),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.byType(TextField));
    await tester.pump();
    expect(field.hasFocus, isTrue);

    await tester.tap(find.text('In'));
    await tester.pump();

    expect(field.hasFocus, isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('a press on a reply\'s button takes another one\'s focus', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final first = FocusNode();
    addTearDown(first.dispose);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MobileKeyboardDismissScope(child: child!),
        home: Scaffold(
          body: SelectionArea(
            child: Column(
              children: [
                TextButton(
                  focusNode: first,
                  onPressed: () {},
                  child: const Text('First'),
                ),
                TextButton(onPressed: () {}, child: const Text('Second')),
              ],
            ),
          ),
        ),
      ),
    );
    first.requestFocus();
    await tester.pump();
    expect(first.hasFocus, isTrue);

    await tester.tap(find.text('Second'), kind: PointerDeviceKind.mouse);
    await tester.pump();

    expect(first.hasFocus, isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
}
