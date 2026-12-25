import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Why scrolling UP through translated images jumped while scrolling down was
/// smooth.
///
/// A `SliverList` only knows the height of children it has actually laid out.
/// For the rest it extrapolates from the average of the ones it has seen. When
/// scrolling up brings back a card that was disposed, its real height replaces
/// that guess — `maxScrollExtent` changes, and the content shifts under the
/// gesture just as the card finishes revealing.
///
/// Nothing about the card itself can fix that: the list has to have measured
/// every child. These show the framework's mechanism with plain SizedBoxes;
/// they run nothing of Translate's. Translate's list keeps a bounded
/// look-ahead instead (imageListCacheExtent, translate_scroll.dart), so that
/// off-screen cards can release their decoded pictures.
void main() {
  // Deliberately uneven, like tall screenshots mixed with wide banners.
  final heights = [600.0, 200.0, 900.0, 150.0, 700.0, 250.0, 800.0];

  /// Scrolls up in small steps, collecting maxScrollExtent after each.
  Future<List<double>> extentsWhileScrollingUp(
    WidgetTester tester, {
    double? cacheExtent,
  }) async {
    final c = ScrollController();
    addTearDown(c.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 400,
            child: ListView.builder(
              controller: c,
              scrollCacheExtent: cacheExtent == null
                  ? null
                  : ScrollCacheExtent.pixels(cacheExtent),
              itemCount: heights.length,
              itemBuilder: (_, i) =>
                  SizedBox(height: heights[i], child: Text('item $i')),
            ),
          ),
        ),
      ),
    );

    // Far enough down that the cards above are disposed, then crawl back up.
    c.jumpTo(2500);
    await tester.pump();

    final seen = <double>[c.position.maxScrollExtent];
    for (var i = 0; i < 6; i++) {
      c.jumpTo(c.offset - 120);
      await tester.pump();
      seen.add(c.position.maxScrollExtent);
    }
    return seen;
  }

  testWidgets('with a small cache the scroll extent drifts on the way up', (
    tester,
  ) async {
    // Reproduces the bug, so the assertion below is load-bearing rather than
    // trivially true.
    final seen = await extentsWhileScrollingUp(tester, cacheExtent: 250);

    expect(
      seen.toSet().length,
      greaterThan(1),
      reason: 'a moving extent is exactly what the user sees as a jump',
    );
  });

  testWidgets('laying out every child keeps the extent exact', (tester) async {
    final seen = await extentsWhileScrollingUp(tester, cacheExtent: 100000);

    expect(
      seen.toSet().length,
      1,
      reason: 'nothing is estimated, so nothing needs correcting',
    );
    // The true total: every child's height, minus the viewport.
    final total = heights.reduce((a, b) => a + b);
    expect(seen.first, total - 400);
  });
}
