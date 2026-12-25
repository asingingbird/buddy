import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Why scrolling UP through translated images jumped while scrolling down was
/// smooth.
///
/// The card read its bytes with `FutureBuilder(future: store.bytesOf(...))`
/// built inline. That is a NEW future on every rebuild, so the builder resets to
/// `waiting` and — because the loading branch was an unsized spinner — the card
/// briefly loses its height.
///
/// Scrolling down only reveals cards the viewport has never measured, so nothing
/// changes underneath the gesture. Scrolling up re-enters cards the list has
/// already sized: each one collapsed and re-expanded, SliverList rewrote its
/// extent estimates mid-gesture, and the view skipped past the image being
/// scrolled to.
///
/// These show the two framework properties the fix relies on, with a
/// stand-in card; they run nothing of Translate's. The fix itself is
/// TranslateImageCard's held read (`_bytes`, translate_image_card.dart).
void main() {
  testWidgets('a future rebuilt inline resets to waiting on every rebuild', (
    tester,
  ) async {
    var built = 0;
    late StateSetter setOuter;

    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            setOuter = setState;
            return FutureBuilder<int>(
              // The bug: a fresh future each build.
              future: Future.value(++built),
              builder: (context, snap) => Text(
                snap.connectionState == ConnectionState.done
                    ? 'ready'
                    : 'waiting',
              ),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('ready'), findsOneWidget);

    setOuter(() {});
    await tester.pump(); // the frame right after the rebuild

    expect(
      find.text('waiting'),
      findsOneWidget,
      reason: 'this momentary un-sized frame is what moved the scroll extent',
    );
  });

  testWidgets('a future held across rebuilds stays resolved', (tester) async {
    final held = Future.value(1);
    late StateSetter setOuter;

    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            setOuter = setState;
            return FutureBuilder<int>(
              future: held,
              builder: (context, snap) => Text(
                snap.connectionState == ConnectionState.done
                    ? 'ready'
                    : 'waiting',
              ),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    setOuter(() {});
    await tester.pump();

    expect(
      find.text('ready'),
      findsOneWidget,
      reason: 'the card must keep its height across a rebuild',
    );
  });

  testWidgets('a sized placeholder keeps the height a spinner would lose', (
    tester,
  ) async {
    // The second half: even on a genuine first load, the loading branch has to
    // reserve the height the image will take, or the list re-estimates when it
    // arrives.
    Widget card({required bool loading}) => Center(
      child: SizedBox(
        width: 200,
        child: loading
            ? const AspectRatio(
                aspectRatio: 2,
                child: Center(child: Text('load')),
              )
            : const AspectRatio(aspectRatio: 2, child: Text('img')),
      ),
    );

    await tester.pumpWidget(MaterialApp(home: card(loading: true)));
    final whileLoading = tester.getSize(find.byType(AspectRatio));

    await tester.pumpWidget(MaterialApp(home: card(loading: false)));
    final loaded = tester.getSize(find.byType(AspectRatio));

    expect(
      whileLoading,
      loaded,
      reason: 'the card must not change height when the image arrives',
    );
  });
}
