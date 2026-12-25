// The layer rule (DESIGN.md §4) in the four History drawers:
// Chat's, Draw's, Call's and the Workshop's. Each is opened in the whole app
// shell with real fonts at 1920×1080, 1280×800 and on a 390×844 phone, and
// its gaps are measured on the visible boxes: the title row (its title and
// New button), the search field's fill and the first row's highlight.
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_tab.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/ui/widgets/history_drawer_page.dart';
import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:buddy/ui/widgets/whole_words_text.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/layer_rule_app.dart';
import 'support/tooltip_finder.dart';

/// A call screen that never starts a call: History is what is measured.
class _Call extends CallController {
  @override
  CallState build() => const CallState();

  @override
  Future<void> start({String language = 'en'}) async {}
}

const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg==';

/// Each drawer's rows, newer first: the titles of two saved chats, Workshop
/// sessions, Draw sessions and calls, the first one saved later.
const _rows = {
  'Chat': ('Train questions', 'Boat questions'),
  'Draw': ('A kite over the hill', 'A boat on the lake'),
  'Call': ('Market talk', 'Travel talk'),
  'Workshop': ('Cooking agent', 'Travel agent'),
};

/// Two saved chats, Workshop sessions, Draw sessions and calls, the older of
/// each saved first.
Future<void> _seed(ProviderContainer container) async {
  final sessions = container.read(sessionRepoProvider);
  for (final (id, kind, title, at) in [
    ('c1', SessionKind.chat, _rows['Chat']!.$2, 1),
    ('c2', SessionKind.chat, _rows['Chat']!.$1, 2),
    ('w1', SessionKind.workshop, _rows['Workshop']!.$2, 1),
    ('w2', SessionKind.workshop, _rows['Workshop']!.$1, 2),
  ]) {
    await sessions.upsertSession(
      SessionRow(
        id: id,
        kind: kind,
        title: title,
        defaultModelRef: 'p1/m1',
        createdAt: at,
        updatedAt: at,
      ),
    );
    await sessions.insertMessage(
      StoredMessage(
        id: '$id-0',
        sessionId: id,
        createdAt: 0,
        message: const Message(
          role: Role.user,
          parts: [TextPart('How long does a ferry to the island take?')],
        ),
      ),
    );
  }
  final db = container.read(appDatabaseProvider);
  await db.customStatement(
    'INSERT INTO attachments (id, path, mime, bytes, created_at, ref_count) '
    "VALUES ('f1', 'data:image/png;base64,$_png', 'image/png', 1, 0, 4)",
  );
  for (final (id, prompt, at) in [
    ('d1', _rows['Draw']!.$2, 0),
    ('d2', _rows['Draw']!.$1, 1000),
  ]) {
    await container
        .read(drawingsRepoProvider)
        .insert(
          Drawing(
            id: 'att0.$id',
            sessionId: id,
            prompt: prompt,
            modelRef: 'p1/m2',
            attachmentId: 'f1',
            createdAt: at,
            request: {'prompt': prompt, 'n': 1},
          ),
        );
  }
  final calls = container.read(callRepoProvider);
  for (final (id, title, at) in [
    ('s1', _rows['Call']!.$2, 1000),
    ('s2', _rows['Call']!.$1, 2000),
  ]) {
    await calls.saveSession(
      sessionId: id,
      language: 'en',
      turns: [CallTurn(id: 'u-$id', role: Role.user, text: 'Hello there')],
    );
    await calls.setTitle(id, title);
    await db.customStatement(
      'UPDATE call_sessions SET updated_at = $at WHERE id = ?',
      [id],
    );
  }
}

void main() {
  setUpAll(setUpLayerFonts);

  for (final win in layerWindows) {
    group('${win.name}:', () {
      for (final (name, route) in [
        ('Chat', '/'),
        ('Draw', '/draw'),
        ('Call', '/call'),
        ('Workshop', '/workshop'),
      ]) {
        testWidgets('$name History: Search 8 under the title row, the first '
            'row 16 under Search, 16 px sides, the 36 px field, newest on '
            'top', (tester) async {
          final app = await pumpLayerApp(
            tester,
            win,
            overrides: [callProvider.overrideWith(_Call.new)],
            seed: _seed,
          );
          await app.go(tester, route);
          if (name == 'Workshop') {
            app.container
                .read(workshopTabProvider.notifier)
                .open(const WorkshopRequest(sessionId: 'w1'));
            await settleLayerApp(tester);
          }
          await tester.tap(findTooltip('History').first);
          await settleLayerApp(tester);

          final page = find.byType(HistoryDrawerPage);
          final drawer = rectOf(tester, page);
          final title = rectOf(
            tester,
            find.descendant(of: page, matching: find.byType(WholeWordsText)),
          );
          final action = rectOf(
            tester,
            find.descendant(of: page, matching: find.byType(IconButton)),
          );
          final search = rectOf(
            tester,
            find.descendant(
              of: page,
              matching: find.byType(HistorySearchField),
            ),
          );
          final list = find.descendant(
            of: page,
            matching: find.byType(ListView),
          );
          final row = rectOf(
            tester,
            find.descendant(of: list, matching: find.byType(InkWell)),
          );
          final scroll = tester.state<ScrollableState>(
            find.descendant(of: list, matching: find.byType(Scrollable)).first,
          );
          final titleRow = title.expandToInclude(action);
          expectLayerGaps(
            '$name History ${win.name}',
            {
              'title row->search': search.top - titleRow.bottom,
              'search->row': row.top - search.bottom,
              'title start': title.left - drawer.left,
              'search start': search.left - drawer.left,
              'search end': drawer.right - search.right,
              'row start': row.left - drawer.left,
              'row end': drawer.right - row.right,
              'search height': search.height,
              'down': scroll.axisDirection == AxisDirection.down ? 1 : 0,
            },
            {
              'title row->search': 8,
              'search->row': 16,
              'title start': 16,
              'search start': 16,
              'search end': 16,
              'row start': 16,
              'row end': 16,
              'search height': HistorySearchField.minHeight,
              'down': 1,
            },
          );
          double topOf(String title) => tester
              .getRect(
                find
                    .descendant(
                      of: list,
                      matching: find.textContaining(title, findRichText: true),
                    )
                    .first,
              )
              .top;
          final (newer, older) = _rows[name]!;
          expect(topOf(newer), lessThan(topOf(older)), reason: name);
          await app.dispose(tester);
        });
      }
    });
  }
}
