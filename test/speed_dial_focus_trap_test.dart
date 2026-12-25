import 'package:buddy/ui/widgets/speed_dial_button.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/tooltip_finder.dart';

/// The owner's APP-30.2 A (2026-11-25): while the round +'s ways are open,
/// Tab and Shift+Tab go round the three ways and the × only, as in a menu,
/// never to the dimmed page under them; Escape, Back, a tap outside or a
/// way closes them, and the focus goes back to the +. A screen reader still
/// reaches the ways.
void main() {
  late List<String> ran;
  setUp(() => ran = []);

  const ways = {'Import', 'Workshop', 'From scratch', 'Close'};

  /// A page like Settings › Agents: a Back button and a search field in the
  /// top bar, the page's own button, and the round + at its foot.
  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
    addTearDown(
      () => FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.automatic,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          appBar: AppBar(
            leading: const BackButton(),
            title: const TextField(
              decoration: InputDecoration(hintText: 'Search'),
            ),
          ),
          body: Center(
            child: TextButton(onPressed: () {}, child: const Text('An agent')),
          ),
          floatingActionButton: SpeedDialButton(
            tooltip: 'New agent',
            actions: [
              for (final (icon, label) in [
                (Icons.file_open_outlined, 'Import'),
                (Icons.handyman_outlined, 'Workshop'),
                (Icons.edit_outlined, 'From scratch'),
              ])
                SpeedDialAction(
                  icon: icon,
                  label: label,
                  onPressed: () => ran.add(label),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// What has the focus: the tooltip of the button it is in, else the
  /// widget it is on.
  String focused() {
    final context = FocusManager.instance.primaryFocus!.context!;
    final tooltip = context.findAncestorWidgetOfExactType<Tooltip>();
    return tooltip?.message ?? context.widget.toString();
  }

  /// Opens the ways from the keyboard, the + focused first.
  Future<void> openFromKeyboard(WidgetTester tester) async {
    Focus.of(
      tester.element(
        find.descendant(
          of: find.descendant(
            of: findTooltip('New agent'),
            matching: find.byType(FloatingActionButton),
          ),
          matching: find.byType(Icon),
        ),
      ),
    ).requestFocus();
    await tester.pump();
    expect(focused(), 'New agent');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(focused(), 'Import');
  }

  for (final shift in [false, true]) {
    testWidgets('${shift ? 'Shift+Tab' : 'Tab'} goes round the three ways '
        'and the × only', (tester) async {
      await pump(tester);
      await openFromKeyboard(tester);
      final seen = <String>[];
      for (var i = 0; i < 10; i++) {
        if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump();
        seen.add(focused());
      }
      expect(seen.toSet(), ways, reason: '$seen');
      expect(
        seen.take(4),
        shift
            ? ['Close', 'From scratch', 'Workshop', 'Import']
            : ['Workshop', 'From scratch', 'Close', 'Import'],
      );
    });
  }

  for (final (how, closeThem)
      in <(String, Future<void> Function(WidgetTester))>[
        (
          'Escape',
          (tester) async {
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          },
        ),
        (
          'Back',
          (tester) async {
            await tester.binding.handlePopRoute();
          },
        ),
        (
          'a tap outside',
          (tester) async {
            await tester.tapAt(const Offset(200, 400));
          },
        ),
        (
          'the ×',
          (tester) async {
            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.pump();
            expect(focused(), 'Close');
            await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          },
        ),
        (
          'a way',
          (tester) async {
            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          },
        ),
      ]) {
    testWidgets('$how closes them, and the focus goes back to the +', (
      tester,
    ) async {
      await pump(tester);
      await openFromKeyboard(tester);
      await closeThem(tester);
      await tester.pumpAndSettle();
      expect(findTooltip('Import'), findsNothing);
      expect(focused(), 'New agent');
      expect(ran, how == 'a way' ? ['Workshop'] : isEmpty);
      // Tab goes on from the + into the page again.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(ways.contains(focused()), isFalse);
    });
  }
  // A screen reader still reaches each way: speed_dial_button_test's 'a
  // screen reader hears one button, its name and whether it is open, and
  // each way by name'.
}
