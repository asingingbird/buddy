import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// The image list must key its cards by entry id.
///
/// The cards carry per-entry state that decides their HEIGHT — a decoded image
/// aspect ratio — plus a show-original toggle. Unkeyed, Flutter matches children
/// by position, so removing or inserting an entry hands one card's state to a
/// different image: the list then jumps or skips as the estimated scroll extents
/// are corrected mid-scroll, and the toggle appears to move between cards.
///
/// The first two cases show the framework behaviour the fix relies on, with
/// a stand-in card; the last checks Translate's own list (text and picture
/// cards are built by the same list, with the same key).
void main() {
  testWidgets('unkeyed cards hand their state to the wrong entry', (
    tester,
  ) async {
    var entries = ['a', 'b', 'c'];

    Widget build() => MaterialApp(
      home: Scaffold(
        body: ListView(children: [for (final e in entries) _Card(label: e)]),
      ),
    );

    await tester.pumpWidget(build());
    // Mark the SECOND card, as a user toggling "show original" would.
    _stateOf(tester, 'b').marked = true;

    // Delete the first entry: 'b' moves into slot 0.
    entries = ['b', 'c'];
    await tester.pumpWidget(build());

    expect(
      _stateOf(tester, 'b').marked,
      isFalse,
      reason: 'position matching moved the mark off its entry',
    );
    expect(
      _stateOf(tester, 'c').marked,
      isTrue,
      reason: "and onto its neighbour — the bug's signature",
    );
  });

  testWidgets('keyed by entry id, state follows its own entry', (tester) async {
    var entries = ['a', 'b', 'c'];

    Widget build() => MaterialApp(
      home: Scaffold(
        body: ListView(
          children: [
            for (final e in entries) _Card(key: ValueKey(e), label: e),
          ],
        ),
      ),
    );

    await tester.pumpWidget(build());
    _stateOf(tester, 'b').marked = true;

    entries = ['b', 'c'];
    await tester.pumpWidget(build());

    expect(
      _stateOf(tester, 'b').marked,
      isTrue,
      reason: 'the mark must travel with entry b',
    );
    expect(_stateOf(tester, 'c').marked, isFalse);
  });

  testWidgets("Translate's list: a card keeps its own state when an earlier "
      'card goes', (tester) async {
    tester.view.physicalSize = const Size(1200, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    // The saved history loads first; the cards are set once it has.
    await tester.runAsync(
      () => container
          .read(settingsRepoProvider)
          .setString(
            'translate.history',
            '[{"id":"loaded","src":"Loaded","tgt":""}]',
          ),
    );
    final ctl = container.read(translateControllerProvider.notifier);
    await tester.runAsync(() async {
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (DateTime.now().isBefore(deadline) &&
          ctl.state.entries.first.id != 'loaded') {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    ctl.state = ctl.state.copyWith(
      entries: const [
        TranslationEntry(id: 'a', source: 'Alpha', order: 1000),
        TranslationEntry(id: 'b', source: 'Beta', order: 2000),
        TranslationEntry(id: 'c', source: 'Gamma', order: 3000),
        TranslationEntry(id: 'blank'),
      ],
      imageEntries: const [],
    );
    await tester.pumpWidget(
      l10nProviderHost(container, const TranslateScreen()),
    );
    await tester.pump();

    /// The state of card [id]'s source field.
    State fieldOf(String id) => tester.state(
      find
          .descendant(
            of: find.byKey(ValueKey(id)),
            matching: find.byType(EditableText),
          )
          .first,
    );
    final b = fieldOf('b');
    final c = fieldOf('c');

    ctl.state = ctl.state.copyWith(
      entries: [
        for (final entry in ctl.state.entries)
          if (entry.id != 'a') entry,
      ],
    );
    await tester.pump();

    expect(find.byKey(const ValueKey('a')), findsNothing);
    expect(
      identical(fieldOf('b'), b),
      isTrue,
      reason: "card b keeps its own field's state, not card a's",
    );
    expect(identical(fieldOf('c'), c), isTrue);

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      container.dispose();
      await db.close();
    });
  });
}

_CardState _stateOf(WidgetTester tester, String label) =>
    tester.state<_CardState>(find.widgetWithText(_Card, label));

/// Stands in for the image card: stateful, and its state is what would drive
/// the card's height.
class _Card extends StatefulWidget {
  const _Card({super.key, required this.label});
  final String label;

  @override
  State<_Card> createState() => _CardState();
}

class _CardState extends State<_Card> {
  bool marked = false;

  @override
  Widget build(BuildContext context) => Text(widget.label);
}
