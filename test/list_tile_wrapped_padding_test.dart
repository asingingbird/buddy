import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// A ListTile does not pad its text --- it positions title and subtitle against
/// fixed baselines inside a fixed row height, and what looks like padding is
/// the leftover space. When a subtitle wraps far enough to outgrow that height
/// the tile switches to sizing itself as its text plus `minVerticalPadding` at
/// each edge, so at zero the text sits flush against the row's edges.
///
/// That is invisible on a wide screen and appears on a narrow one, which is
/// where these measure.
/// The floor the theme sets, so this fails if someone lowers it back.
const double _minGap = AppSpacing.sm;

void main() {
  const longSubtitle =
      'Include your provider, speech and search keys, so a restore works '
      'without re-entering them. Requires a strong passphrase — anyone with '
      'the file and that passphrase can use the keys.';

  Future<void> pump(
    WidgetTester tester, {
    required double width,
    required Widget tile,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Center(
            child: SizedBox(width: width, child: tile),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The gap between the tile's top edge and the first line of text, and
  /// between the last line and the bottom edge.
  (double, double) gaps(WidgetTester tester) {
    final tile = tester.getRect(find.byType(ListTile).first);
    final title = tester.getRect(find.text('API keys'));
    final subtitle = tester.getRect(find.text(longSubtitle));
    return (title.top - tile.top, tile.bottom - subtitle.bottom);
  }

  testWidgets('a wrapped subtitle does not touch the row edges', (
    tester,
  ) async {
    await pump(
      tester,
      width: 240,
      tile: const ListTile(
        title: Text('API keys'),
        subtitle: Text(longSubtitle),
      ),
    );

    final (top, bottom) = gaps(tester);
    expect(top, greaterThanOrEqualTo(_minGap));
    expect(bottom, greaterThanOrEqualTo(_minGap));
  });

  testWidgets('the same holds for a checkbox row', (tester) async {
    // The shape the backup screen actually uses.
    await pump(
      tester,
      width: 240,
      tile: CheckboxListTile(
        title: const Text('API keys'),
        subtitle: const Text(longSubtitle),
        value: true,
        onChanged: (_) {},
      ),
    );

    final (top, bottom) = gaps(tester);
    expect(top, greaterThanOrEqualTo(_minGap));
    expect(bottom, greaterThanOrEqualTo(_minGap));
  });

  testWidgets('a row that does not wrap keeps its height', (tester) async {
    // The padding must not be bought by inflating every dense row in the app:
    // these keep the fixed row height and never reach the padded branch.
    await pump(
      tester,
      width: 360,
      tile: const ListTile(title: Text('Dark mode')),
    );
    expect(tester.getSize(find.byType(ListTile)).height, 56.0);

    await pump(
      tester,
      width: 360,
      tile: const ListTile(
        title: Text('Providers'),
        subtitle: Text('Models and tags'),
      ),
    );
    expect(tester.getSize(find.byType(ListTile)).height, 72.0);
  });

  testWidgets('a compact dense row keeps its height', (tester) async {
    // visualDensity interacts with the padded branch, so the screens that opt
    // into compact rows are pinned too.
    await pump(
      tester,
      width: 360,
      tile: const ListTile(
        visualDensity: VisualDensity.compact,
        title: Text('Vision'),
        subtitle: Text('Reads images'),
      ),
    );
    expect(tester.getSize(find.byType(ListTile)).height, 64.0);
  });
}
