import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/ui/widgets/following_list_view.dart'
    show ScrollToBottomButton;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

final _en = AppLocalizationsEn();

/// Scribe holding [entries] as they are.
class _Scribe extends ScribeController {
  _Scribe(this.entries);
  final List<ScribeEntry> entries;
  @override
  ScribeState build() => ScribeState(entries: entries);
}

/// Notes, every other one open on its result (its mode, its Summarize
/// button, its Copy, Read, Save and Report), the others folded.
List<ScribeEntry> _notes(int count) => [
  for (var i = 0; i < count; i++)
    ScribeEntry(
      id: 'n$i',
      title: 'Note $i',
      titleEdited: true,
      input: 'Notes from meeting $i: the ferry leaves at nine.',
      output: i.isEven ? 'The ferry leaves at **nine**.' : '',
      phase: i.isEven ? ScribePhase.done : ScribePhase.idle,
      mode: ScribeMode.format,
      expanded: i.isEven,
    ),
];

/// Every control a Scribe card or the list's + draws: the arrow must never
/// cover one (owner, 2026-11-27, TOOLS-50.3 A).
final _controls = find.byWidgetPredicate(
  (w) =>
      w is IconButton ||
      w is ButtonStyleButton ||
      w is SegmentedButton ||
      w.runtimeType.toString() == 'CopyButton' ||
      w.runtimeType.toString() == 'TranslateReadAloud' ||
      w.runtimeType.toString() == 'SaveToFileButton' ||
      w.runtimeType.toString() == 'MessageActionButton',
);

void main() {
  late AppDatabase db;
  late ProviderContainer c;

  Future<void> pump(WidgetTester tester, int notes) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    db = AppDatabase(NativeDatabase.memory());
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        scribeControllerProvider.overrideWith(() => _Scribe(_notes(notes))),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      await tester.runAsync(db.close);
    });
    await tester.pumpWidget(l10nProviderHost(c, const ScribeScreen()));
    await tester.pumpAndSettle();
  }

  ScrollableState list(WidgetTester tester) =>
      tester.state<ScrollableState>(find.byType(Scrollable).first);

  final arrow = find.byType(ScrollToBottomButton);

  /// The arrow at rest, or null where it doesn't show.
  Future<Rect?> arrowAt(WidgetTester tester, double offset) async {
    list(tester).position.jumpTo(offset);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    return arrow.hitTestable().evaluate().isEmpty
        ? null
        : tester.getRect(arrow);
  }

  // TOOLS-50.3 A (owner, 2026-11-27): Translate's and the OCR tool's Scroll
  // to bottom, on Scribe's notes.
  testWidgets('Scroll to bottom shows away from the end, never over a '
      "card's control or the +, and takes the list to the newest note and "
      'the +', (tester) async {
    await pump(tester, 10);
    // Scribe opens at its top (LAYOUT-1 A), far from its end.
    expect(list(tester).position.pixels, 0);
    expect(arrow.hitTestable(), findsOneWidget);
    expect(findTooltip(_en.translateScrollToBottom), findsOneWidget);
    expect(list(tester).position.maxScrollExtent, greaterThan(1000));
    final view = tester.getRect(find.byType(Scrollable).first);
    var checked = 0;
    var centred = 0;
    // Step down the list to its end (laid out as it goes, so its end is
    // read at each step).
    for (var offset = 0.0; ; offset += 37) {
      final at = await arrowAt(tester, offset);
      final position = list(tester).position;
      final (pixels, max) = (position.pixels, position.maxScrollExtent);
      if (max - pixels > 50) {
        expect(at, isNotNull, reason: 'at $pixels of $max');
      } else {
        expect(at, isNull, reason: 'at $pixels of $max');
        if (pixels >= max) break;
        continue;
      }
      for (final control in _controls.hitTestable().evaluate()) {
        final rect = tester.getRect(
          find.byElementPredicate((e) => e == control),
        );
        expect(
          rect.overlaps(at!),
          isFalse,
          reason: '${control.widget.runtimeType} $rect under $at at $pixels',
        );
      }
      checked++;
      // Where nothing is under it there, centred 16 px above the foot.
      if ((at!.center.dx - view.center.dx).abs() < 0.5 &&
          (view.bottom - 16 - at.bottom).abs() < 0.5) {
        centred++;
      }
    }
    expect(checked, greaterThan(20));
    expect(centred, greaterThan(0));

    // Back at the top, a press goes to the newest note and the +.
    expect(await arrowAt(tester, 0), isNotNull);
    await tester.tap(arrow);
    // It holds the list at its end, frame by frame, as the notes there are
    // laid out and the end moves.
    await tester.pump();
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 30));
    }
    expect(list(tester).position.pixels, list(tester).position.maxScrollExtent);
    expect(arrow, findsNothing);
    expect(findTooltip(_en.actionAdd).hitTestable(), findsOneWidget);
    expect(find.text('Note 9').hitTestable(), findsOneWidget);
  });

  testWidgets('a list that fits shows no arrow', (tester) async {
    await pump(tester, 1);
    expect(arrow, findsNothing);
  });
}
