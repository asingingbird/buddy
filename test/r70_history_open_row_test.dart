import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_history_controller.dart';
import 'package:buddy/features/draw/draw_history_drawer.dart';
import 'package:buddy/features/sessions/history_drawer.dart';
import 'package:buddy/features/sessions/sessions_controller.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/history_drawer_page.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart' show TestSpeech;
import 'support/l10n_host.dart';

final _now = DateTime.now();

/// The rows' ages; the second row is the open one.
const _ages = [Duration.zero, Duration(hours: 3), Duration(days: 2)];

int _at(Duration age) => _now.subtract(age).millisecondsSinceEpoch;

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState();
  @override
  String get currentSessionId => 's1';
}

class _Sessions extends SessionsController {
  @override
  Future<List<SessionRow>> build() async => [
    for (final (i, age) in _ages.indexed)
      SessionRow(
        id: 's$i',
        title: 'Visit $i',
        createdAt: _at(age),
        updatedAt: _at(age),
      ),
  ];
}

class _Draw extends DrawController {
  @override
  DrawState build() => const DrawState();
  @override
  String get currentSessionId => 'd1';
}

class _DrawHistory extends DrawHistoryController {
  @override
  Future<List<DrawSessionEntry>> build() async => [
    for (final (i, age) in _ages.indexed)
      DrawSessionEntry(
        sessionId: 'd$i',
        title: 'Visit $i',
        imageCount: 1,
        updatedAt: _at(age),
        thumbnailId: '',
      ),
  ];
}

class _Call extends CallController {
  @override
  CallState build() => const CallState();
  @override
  Future<void> start({String language = 'en'}) async {}
  @override
  String? get currentSessionId => 'c1';
}

/// UNC-319 A (owner, 2026-11-15): in the History drawers of Chat, Draw and
/// Call, the open row's detail line ("3h ago", "1 image · 3h ago",
/// "EN · 3h ago") is drawn in the option-text grey on its accent wash, 4.5:1
/// or more; every other row keeps the secondary grey.
void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> open(
    WidgetTester tester,
    Widget screen,
    List<Override> overrides,
    Brightness brightness,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db), ...overrides],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        screen,
        theme: brightness == Brightness.light
            ? AppTheme.light()
            : AppTheme.dark(),
      ),
    );
    await tester.pump();
    tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
    for (
      var i = 0;
      i < 50 && find.byType(HistoryDetailLine).evaluate().length < 3;
      i++
    ) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
  }

  /// The colours each row's detail line is drawn in, row by row.
  List<Set<Color?>> detailColours(WidgetTester tester) {
    final lines = find.byType(HistoryDetailLine);
    expect(lines, findsNWidgets(3));
    return [
      for (final line in lines.evaluate())
        {
          for (final p in tester.renderObjectList<RenderParagraph>(
            find.descendant(
              of: find.byWidget(line.widget),
              matching: find.byType(RichText),
            ),
          ))
            p.text.style?.color,
        },
    ];
  }

  void expectOpenRowOptionGrey(WidgetTester tester, Brightness b) {
    final option = AppColors.optionText(b);
    final secondary = AppColors.secondaryText(b);
    expect(option, isNot(secondary));
    expect(detailColours(tester), [
      {secondary},
      {option},
      {secondary},
    ]);
  }

  for (final b in Brightness.values) {
    testWidgets('Chat History: the open row\'s time is in the option grey '
        '(${b.name})', (tester) async {
      await open(tester, const Scaffold(drawer: HistoryDrawer()), [
        chatControllerProvider.overrideWith(_Chat.new),
        sessionsControllerProvider.overrideWith(_Sessions.new),
      ], b);
      expectOpenRowOptionGrey(tester, b);
    });

    testWidgets('Draw History: the open row\'s line is in the option grey '
        '(${b.name})', (tester) async {
      await open(tester, const Scaffold(drawer: DrawHistoryDrawer()), [
        drawControllerProvider.overrideWith(_Draw.new),
        drawHistoryProvider.overrideWith(_DrawHistory.new),
      ], b);
      expectOpenRowOptionGrey(tester, b);
    });

    testWidgets('Call History: the open row\'s line is in the option grey '
        '(${b.name})', (tester) async {
      final speech = TestSpeech(db);
      addTearDown(speech.events.close);
      await tester.runAsync(() async {
        for (final (i, age) in _ages.indexed) {
          await CallRepo(db).saveSession(
            sessionId: 'c$i',
            language: 'en',
            turns: [CallTurn(id: 'c$i-u', role: Role.user, text: 'Hello')],
          );
          await db.customStatement(
            'UPDATE call_sessions SET updated_at = ? WHERE id = ?',
            [_at(age), 'c$i'],
          );
        }
      });
      await open(tester, const CallScreen(), [
        callProvider.overrideWith(_Call.new),
        speechServiceProvider.overrideWithValue(speech),
      ], b);
      expectOpenRowOptionGrey(tester, b);
    });
  }
}
