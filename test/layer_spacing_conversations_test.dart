import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/changes_pane.dart';
import 'package:buddy/features/agents/workshop/workshop_tab.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/ui/widgets/text_search.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:scroll_to_index/scroll_to_index.dart';

import 'support/layer_spacing_app.dart';
import 'support/tooltip_finder.dart';

/// The layer rule (DESIGN.md §4) in Chat, Draw, Call and the Workshop: the
/// first message 16 px under the top bar, measured on what it draws (its
/// fill or its first line, not its row's box; REG-312.6 A); an open Search
/// bar 8 px under it and the first message 16 px under Search; in the Workshop under 900 px
/// its Conversation/Changes tabs take the top bar's place (their own gap
/// below the model stays the owner's, 2026-11-17), and its Changes tab's
/// Profile/Skills tabs sit 8 px under them and the first card 16 px under
/// those, everything 16 px in from the sides (Call's transcript keeps its
/// 40, CALL-36.6). Lists run oldest first, from the top.
void main() {
  setUpAll(setUpLayerApp);

  const png =
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg==';

  /// A chat, a Workshop session (with an agent proposed in its reply when
  /// [proposal]) and a drawing.
  Future<void> seed(
    ProviderContainer c,
    AppDatabase db, {
    bool proposal = false,
  }) async {
    final sessions = c.read(sessionRepoProvider);
    for (final (id, kind) in [
      ('c1', SessionKind.chat),
      ('w1', SessionKind.workshop),
    ]) {
      await sessions.upsertSession(
        SessionRow(
          id: id,
          kind: kind,
          title: 'Ferries',
          defaultModelRef: 'p1/m1',
          createdAt: 1,
          updatedAt: 1,
        ),
      );
      for (final (i, role, text) in const [
        (0, Role.user, 'How long does a ferry to the island take?'),
        (1, Role.assistant, 'About forty minutes, every hour from the pier.'),
      ]) {
        await sessions.insertMessage(
          StoredMessage(
            id: '$id-$i',
            sessionId: id,
            createdAt: i,
            message: Message(
              role: role,
              parts: [
                TextPart(text),
                if (proposal && kind == SessionKind.workshop && i == 1)
                  const ProposalPart(
                    id: 'w1-p1',
                    summary: 'A guide who knows the ferries.',
                    document: {
                      'format': 'buddy.agent/2',
                      'agent': {
                        'identity': {'name': 'Ferry guide'},
                        'instructions': 'Answer with the timetable.',
                      },
                    },
                  ),
              ],
            ),
          ),
        );
      }
    }
    await db.customStatement(
      'INSERT INTO attachments (id, path, mime, bytes, created_at, ref_count) '
      "VALUES ('f1', 'data:image/png;base64,$png', 'image/png', 1, 0, 4)",
    );
    await c
        .read(drawingsRepoProvider)
        .insert(
          Drawing(
            id: 'a1.0',
            sessionId: 'd1',
            prompt: 'A boat on the lake',
            modelRef: 'p1/m2',
            attachmentId: 'f1',
            createdAt: 0,
            request: const {'prompt': 'A boat on the lake', 'n': 1},
          ),
        );
  }

  final rows = find.byType(AutoScrollTag);

  /// The first row of the conversation, checked to be the oldest, at the top
  /// of a list that runs down.
  Rect firstRow(WidgetTester tester) {
    final first = topmost(tester, rows);
    final tag = rows.evaluate().firstWhere(
      (e) => tester.getRect(find.byElementPredicate((x) => x == e)) == first,
    );
    expect((tag.widget as AutoScrollTag).index, 0, reason: 'oldest first');
    expect(
      scrollableOf(
        tester,
        find.byElementPredicate((x) => x == tag),
      ).axisDirection,
      AxisDirection.down,
      reason: 'the list runs from the top',
    );
    return first;
  }

  /// What the first row draws first: its topmost fill (a prompt bubble's)
  /// or line of text, not its box, whose own top margin draws nothing (the
  /// layer rule measures what is drawn; owner, 2026-11-25, REG-312.6 A).
  Rect firstDrawn(WidgetTester tester) {
    final first = firstRow(tester);
    final tag = find.byElementPredicate(
      (e) =>
          e.widget is AutoScrollTag &&
          tester.getRect(find.byElementPredicate((x) => x == e)) == first,
    );
    return topmost(
      tester,
      find.descendant(
        of: tag,
        matching: find.byWidgetPredicate(
          (w) =>
              (w is DecoratedBox &&
                  w.decoration is BoxDecoration &&
                  ((w.decoration as BoxDecoration).color?.a ?? 0) > 0) ||
              w is RichText ||
              w is EditableText,
        ),
      ),
    );
  }

  /// The Search field's outline.
  Rect searchField(WidgetTester tester) => tester.getRect(
    find.descendant(
      of: find.byType(FindBar),
      matching: find.byType(InputDecorator),
    ),
  );

  /// Checks a conversation under [above] (the top bar, or the Workshop's
  /// tabs' outline) in [page], with Search closed and then open.
  Future<void> checkConversation(
    WidgetTester tester, {
    required Rect Function() above,
    required Rect Function() page,
    double side = 16,
  }) async {
    expectGap(above(), firstDrawn(tester), 16, 'first message');
    expectSides(page(), firstRow(tester), side, 'first message');
    await tester.tap(findTooltip('Search').first);
    await settleLayerApp(tester);
    final field = searchField(tester);
    expectGap(above(), field, 8, 'Search');
    expectSides(page(), field, side, 'Search', right: false);
    expectGap(field, firstDrawn(tester), 16, 'first message under Search');
  }

  for (final win in layerWindows) {
    testWidgets('Chat (${win.name})', (tester) async {
      final app = await pumpLayerApp(tester, win, '/', seed: seed);
      await completeInLayerApp(
        tester,
        app.container.read(chatControllerProvider.notifier).openSession('c1'),
      );
      await settleLayerApp(tester);
      await checkConversation(
        tester,
        above: () => topBarRect(tester),
        page: () => topBarRect(tester),
      );
      await closeLayerApp(tester, app);
    });

    testWidgets('Draw (${win.name})', (tester) async {
      final app = await pumpLayerApp(tester, win, '/draw', seed: seed);
      // Its rows show once the drawing is read, before the model it used
      // is restored.
      await completeInLayerApp(
        tester,
        app.container.read(drawControllerProvider.notifier).openSession('d1'),
        shown: () => rows.evaluate().isNotEmpty,
      );
      await settleLayerApp(tester);
      await checkConversation(
        tester,
        above: () => topBarRect(tester),
        page: () => topBarRect(tester),
      );
      await closeLayerApp(tester, app);
    });

    testWidgets('Call (${win.name})', (tester) async {
      final app = await pumpLayerApp(
        tester,
        win,
        '/call',
        overrides: [callProvider.overrideWith(_Call.new)],
      );
      // Call's transcript keeps its 24 px and the list's 16 (CALL-36.6).
      await checkConversation(
        tester,
        above: () => topBarRect(tester),
        page: () => topBarRect(tester),
        side: 40,
      );
      await closeLayerApp(tester, app);
    });

    testWidgets('Workshop conversation (${win.name})', (tester) async {
      final app = await pumpLayerApp(tester, win, '/workshop', seed: seed);
      app.container
          .read(workshopTabProvider.notifier)
          .open(const WorkshopRequest(sessionId: 'w1'));
      await settleLayerApp(tester);
      final tabs = find.byType(SegmentedButton<bool>);
      // The tabs only under 900 px; wider, Changes is beside the
      // conversation.
      expect(tabs, win.phone ? findsOneWidget : findsNothing);
      // Beside Changes where the window splits.
      final changes = find.byType(ChangesPane);
      final split = changes.evaluate().isNotEmpty;
      expect(split, !win.phone);
      await checkConversation(
        tester,
        above: () =>
            win.phone ? segmentedOutline(tester, tabs) : topBarRect(tester),
        page: () {
          final bar = topBarRect(tester);
          if (!split) return bar;
          // The conversation's side, left of the 1 px divider.
          return Rect.fromLTRB(
            bar.left,
            bar.top,
            tester.getRect(changes).left - 1,
            bar.bottom,
          );
        },
      );
      await closeLayerApp(tester, app);
    });

    testWidgets('Workshop Changes with a proposal (${win.name})', (
      tester,
    ) async {
      final app = await pumpLayerApp(
        tester,
        win,
        '/workshop',
        seed: (c, db) => seed(c, db, proposal: true),
      );
      app.container
          .read(workshopTabProvider.notifier)
          .open(const WorkshopRequest(sessionId: 'w1'));
      await settleLayerApp(tester);
      if (win.phone) {
        await tester.tap(find.text('Changes'));
        await settleLayerApp(tester);
      }
      final pane = tester.getRect(find.byType(ChangesPane));
      // From the top: Conversation/Changes (under 900 px), Profile/Skills.
      final tabs = find.byType(SegmentedButton<bool>).evaluate().toList()
        ..sort(
          (a, b) => tester
              .getRect(find.byElementPredicate((x) => x == a))
              .top
              .compareTo(
                tester.getRect(find.byElementPredicate((x) => x == b)).top,
              ),
        );
      expect(tabs, hasLength(win.phone ? 2 : 1));
      Rect outline(Element e) =>
          segmentedOutline(tester, find.byElementPredicate((x) => x == e));
      final above = win.phone ? outline(tabs.first) : topBarRect(tester);
      final profile = outline(tabs.last);
      expectGap(above, profile, 8, 'Profile/Skills tabs');
      expectSides(pane, profile, 16, 'Profile/Skills tabs');
      final card = topmost(
        tester,
        find.descendant(
          of: find.byType(ChangesPane),
          matching: find.byType(SettingsCard),
        ),
      );
      expectGap(profile, card, 16, 'first card');
      expectSides(pane, card, 16, 'first card');
      await closeLayerApp(tester, app);
    });
  }
}

class _Call extends CallController {
  @override
  CallState build() => CallState(
    turns: [
      CallTurn(id: 't0', role: Role.user, text: 'Can we talk about travel?'),
      CallTurn(
        id: 't1',
        role: Role.assistant,
        text: 'Of course! Where would you like to go this summer?',
      ),
    ],
  );

  @override
  Future<void> start({String language = 'en'}) async {}
}
