import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_history_controller.dart';
import 'package:buddy/features/draw/draw_history_drawer.dart';
import 'package:buddy/features/sessions/history_drawer.dart';
import 'package:buddy/features/sessions/sessions_controller.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// XC-45.2: Chat's and Draw's History titles break only between words. On a
/// small phone a title's column is 80 px (Chat) or 66 px (Draw); a word wider
/// than that is drawn smaller to fit it rather than split ("Muse" / "um
/// visit"), as Lookup's headword (TOOLS-34.3) and Call's titles do.
const _titles = [
  'Museum visit',
  'Restaurant reservation',
  'Ordering coffee',
  '周末去博物馆参观',
];

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState();
  @override
  String get currentSessionId => 'none';
}

class _Sessions extends SessionsController {
  @override
  Future<List<SessionRow>> build() async => [
    for (final (i, title) in _titles.indexed)
      SessionRow(id: 's$i', title: title, createdAt: i, updatedAt: i),
  ];
}

class _Draw extends DrawController {
  @override
  DrawState build() => const DrawState();
}

class _DrawHistory extends DrawHistoryController {
  @override
  Future<List<DrawSessionEntry>> build() async => [
    for (final (i, title) in _titles.indexed)
      DrawSessionEntry(
        sessionId: 'd$i',
        title: title,
        imageCount: 1,
        updatedAt: i,
        thumbnailId: '',
      ),
  ];
}

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> chat(WidgetTester tester, Locale locale) async {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        chatControllerProvider.overrideWith(_Chat.new),
        sessionsControllerProvider.overrideWith(_Sessions.new),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const Scaffold(body: HistoryDrawer()),
        locale: locale,
        theme: AppTheme.light(),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> draw(WidgetTester tester, Locale locale) async {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        drawControllerProvider.overrideWith(_Draw.new),
      ],
    );
    final history = ProviderContainer(
      parent: container,
      overrides: [drawHistoryProvider.overrideWith(_DrawHistory.new)],
    );
    addTearDown(() {
      history.dispose();
      container.dispose();
    });
    await tester.pumpWidget(
      l10nProviderHost(
        history,
        const Scaffold(body: DrawHistoryDrawer()),
        locale: locale,
        theme: AppTheme.light(),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The tops of the lines [p] draws [start]..[end] of its text on.
  Set<double> lines(RenderParagraph p, int start, int end) => p
      .getBoxesForSelection(TextSelection(baseOffset: start, extentOffset: end))
      .map((box) => box.top)
      .toSet();

  // The test font draws every glyph a full em wide, about twice Roboto's
  // average, so OS text 0.55 and 1.1 measure English titles about as Roboto
  // does at the default text and at x2 (as chat_history_fix_test's CHAT-31.5
  // does); Chinese measures as on a device.
  for (final (drawer, open) in [('Chat', chat), ('Draw', draw)]) {
    for (final width in [320.0, 360.0]) {
      for (final (os, scale) in const [('x1', 0.55), ('x2', 1.1)]) {
        for (final locale in const [Locale('en'), Locale('zh')]) {
          testWidgets('XC-45.2 $drawer History titles keep their words whole '
              'at ${width.toInt()} px, OS text $os '
              '(${locale.languageCode})', (tester) async {
            // Tall enough that the list builds every row at OS text x2.
            tester.view.physicalSize = Size(width, 2400);
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.reset);
            tester.platformDispatcher.textScaleFactorTestValue = scale;
            addTearDown(
              tester.platformDispatcher.clearTextScaleFactorTestValue,
            );
            await open(tester, locale);
            for (final title in _titles) {
              final finder = find.text(title);
              final p = tester.renderObject<RenderParagraph>(finder);
              var start = 0;
              for (final word in title.split(' ')) {
                // Chinese may break between any two characters.
                if (!RegExp(r'[\u4e00-\u9fff]').hasMatch(word)) {
                  expect(
                    lines(p, start, start + word.length),
                    hasLength(1),
                    reason: '"$word" of "$title" is split',
                  );
                }
                start += word.length + 1;
              }
              // Drawn smaller only when a word is wider than the column;
              // Chinese never is.
              final drawn = tester.getRect(finder).width / p.size.width;
              final longest = p.getMinIntrinsicWidth(double.infinity);
              final column = tester
                  .getSize(
                    find
                        .ancestor(of: finder, matching: find.byType(Column))
                        .first,
                  )
                  .width;
              if (RegExp(r'[\u4e00-\u9fff]').hasMatch(title) ||
                  longest <= column) {
                expect(drawn, 1, reason: '"$title" keeps its size');
              } else {
                expect(drawn, lessThan(1), reason: '"$title" is drawn smaller');
                expect(longest * drawn, lessThanOrEqualTo(column + 0.01));
              }
            }
          });
        }
      }
    }
  }
}
