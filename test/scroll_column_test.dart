import 'package:buddy/ui/widgets/scroll_column.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// A form of a few children, one of them tall (a long skill's instructions),
/// scrolls with a length that never changes: a list lays out only the
/// children near the view and guesses the rest from their average height, so
/// its scrollbar jumped near the tall child's end.
void main() {
  Widget form() => MaterialApp(
    home: Scaffold(
      body: ScrollColumn(
        padding: const EdgeInsets.all(16),
        children: [
          for (var i = 0; i < 4; i++) const SizedBox(height: 56),
          const SizedBox(height: 3000),
          for (var i = 0; i < 6; i++) const SizedBox(height: 40),
        ],
      ),
    ),
  );

  testWidgets('the scroll length is exact from top to bottom', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(form());
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position;
    // 4 × 56 + 3000 + 6 × 40, the padding, less the 800 px view.
    const exact = 224 + 3000 + 240 + 32 - 800.0;
    final seen = <double>{position.maxScrollExtent};
    while (position.pixels < position.maxScrollExtent) {
      await tester.drag(find.byType(Scrollable), const Offset(0, -150));
      await tester.pump();
      seen.add(position.maxScrollExtent);
    }
    expect(seen, {exact});
  });

  testWidgets('children fill the width, as a list\'s do', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 300,
            child: ScrollColumn(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: const [SizedBox(height: 20, key: Key('row'))],
            ),
          ),
        ),
      ),
    );
    expect(tester.getSize(find.byKey(const Key('row'))).width, 268);
  });
}
