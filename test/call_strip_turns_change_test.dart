import 'package:buddy/app/app.dart';
import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// CALL-39.7 (CALL-34's rule): in a window too short for the latest line
/// and what follows it, Call's strip shows the latest words' last line. It
/// did when the list was built or the window's height changed, but not when
/// the turns changed under a list that follows: a shorter call opened from
/// History over a longer one, a window that only gets wider, Redo, the
/// learner's turn replacing the tips. The list stayed at its old end, on
/// Hear again, Report or padding, with no Scroll to latest message. Only a
/// reader who scrolled below the latest words keeps that place.

const _shortLatest = 'Lovely! What did you like most there?';
const _longLatest = 'And what did you buy at the market that day?';
const _said = 'I really liked the old paintings.';

const _short = [
  CallTurn(
    id: 's1',
    role: Role.assistant,
    text: 'Hi! What would you like to talk about today?',
  ),
  CallTurn(id: 's2', role: Role.user, text: 'My trip to the museum.'),
  CallTurn(
    id: 's3',
    role: Role.assistant,
    text: _shortLatest,
    modelRef: 'p1::m1',
  ),
];

final _long = [
  for (var i = 0; i < 6; i++) ...[
    CallTurn(
      id: 'la$i',
      role: Role.assistant,
      text:
          'Turn $i of the long call. Tell me more about what you did there '
          'and who you met along the way.',
      modelRef: 'p1::m1',
    ),
    CallTurn(
      id: 'lu$i',
      role: Role.user,
      text: 'I went to the market and met my friend number $i.',
    ),
  ],
  const CallTurn(
    id: 'lz',
    role: Role.assistant,
    text: _longLatest,
    modelRef: 'p1::m1',
  ),
];

/// The real controller (History's loadSession included) with the call's
/// first turns set by the test; it starts nothing.
class _Call extends CallController {
  static List<CallTurn> initial = const [];

  @override
  CallState build() => super.build().copyWith(turns: initial);

  @override
  Future<void> start({String language = 'en'}) async {}

  /// Tips shown at the end while it is the learner's turn.
  void showTips() => state = state.copyWith(
    phase: CallPhase.listening,
    hints: const ['I really liked the…', 'The best part was…'],
  );

  /// The learner's turn committed: the tips go, the turn joins the list.
  void commitTurn() => state = state.copyWith(
    phase: CallPhase.thinking,
    hints: const [],
    turns: [
      ...state.turns,
      const CallTurn(id: 'u-new', role: Role.user, text: _said),
    ],
  );

  /// What Redo does to the turns: the last exchange struck through.
  void strikeLast() {
    final turns = [...state.turns];
    for (var i = turns.length - 2; i < turns.length; i++) {
      turns[i] = turns[i].copyWith(cancelled: true);
    }
    state = state.copyWith(turns: turns);
  }
}

void main() {
  // Some of these windows are below Buddy's least window, which the app now
  // covers with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
  // with the view off they keep testing the screens' own layout there.
  setUp(() => debugMinimumSizeGateEnabled = false);
  tearDown(() => debugMinimumSizeGateEnabled = true);
  late ProviderContainer container;
  late WidgetTester t;

  _Call call() => container.read(callProvider.notifier) as _Call;

  void window(Size size) {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    t.view.padding = const FakeViewPadding(top: 24);
    t.view.viewPadding = const FakeViewPadding(top: 24);
  }

  Future<void> pumpCall(
    WidgetTester tester,
    Size size, {
    List<CallTurn> turns = const [],
    Future<void> Function()? before,
  }) async {
    t = tester;
    _Call.initial = turns;
    window(size);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    FlutterSecureStorage.setMockInitialValues({});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        callProvider.overrideWith(_Call.new),
      ],
    );
    addTearDown(container.dispose);
    if (before != null) await tester.runAsync(before);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    container.read(routerProvider).go('/call');
    await tester.pumpAndSettle();
  }

  Finder scrollable() => find
      .descendant(
        of: find.byType(FollowingListView<CallTurn>),
        matching: find.byType(Scrollable),
      )
      .first;

  ScrollPosition list() => t.state<ScrollableState>(scrollable()).position;

  /// The glyphs of [text]'s last line on screen.
  List<Rect> lastLine(String text) {
    RenderEditable? editable;
    void visit(RenderObject o) {
      if (o is RenderEditable) {
        editable ??= o;
        return;
      }
      o.visitChildren(visit);
    }

    visit(t.renderObject(find.text(text)));
    final lines = <double, List<Rect>>{};
    for (final box in editable!.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: text.length),
    )) {
      final rect = MatrixUtils.transformRect(
        editable!.getTransformTo(null),
        box.toRect(),
      );
      lines.putIfAbsent(rect.top.roundToDouble(), () => []).add(rect);
    }
    return lines[lines.keys.reduce((a, b) => a > b ? a : b)]!;
  }

  /// Whether the strip shows [text]'s last line whole, and why not.
  void expectShown(String text, String when) {
    final view = t.getRect(scrollable());
    final line = lastLine(text);
    expect(
      line.every(
        (g) => g.top >= view.top - 0.01 && g.bottom <= view.bottom + 0.01,
      ),
      isTrue,
      reason:
          '$when: the strip $view at ${list().pixels} of '
          '${list().maxScrollExtent}; the last line $line',
    );
  }

  for (final size in const [Size(568, 320), Size(360, 300)]) {
    final name = '${size.width.toInt()}×${size.height.toInt()}';
    testWidgets('CALL-39.7 $name: a shorter call opened from History over a '
        'longer one shows its latest words', (tester) async {
      await pumpCall(
        tester,
        size,
        before: () async {
          final repo = container.read(callRepoProvider);
          await repo.saveSession(sessionId: 'L', language: 'en', turns: _long);
          await repo.saveSession(sessionId: 'S', language: 'en', turns: _short);
          await repo.setTitle('L', 'Market day');
          await repo.setTitle('S', 'Museum visit');
        },
      );
      final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));
      Future<void> openFromHistory(String title) async {
        await tester.tap(findTooltip(l10n.chatHistory));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text(title, skipOffstage: false));
        await tester.pumpAndSettle();
        await tester.tap(find.text(title, skipOffstage: false));
        await tester.pumpAndSettle();
      }

      await openFromHistory('Market day');
      expectShown(_longLatest, 'the long call');
      await openFromHistory('Museum visit');
      expectShown(_shortLatest, 'the shorter call opened over it');
    });

    testWidgets('CALL-39.7 $name: a reader who scrolled below the latest '
        'words in one call follows the next call opened from History', (
      tester,
    ) async {
      await pumpCall(
        tester,
        size,
        before: () async {
          final repo = container.read(callRepoProvider);
          await repo.saveSession(sessionId: 'L', language: 'en', turns: _long);
          await repo.saveSession(sessionId: 'S', language: 'en', turns: _short);
          await repo.setTitle('L', 'Market day');
          await repo.setTitle('S', 'Museum visit');
        },
      );
      final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));
      Future<void> openFromHistory(String title) async {
        await tester.tap(findTooltip(l10n.chatHistory));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text(title, skipOffstage: false));
        await tester.pumpAndSettle();
        await tester.tap(find.text(title, skipOffstage: false));
        await tester.pumpAndSettle();
      }

      await openFromHistory('Market day');
      await tester.drag(scrollable(), const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(list().pixels, list().maxScrollExtent);
      await openFromHistory('Museum visit');
      expectShown(_shortLatest, 'the next call');
    });
  }

  testWidgets('CALL-39.7: a window that only gets wider (400×320 to 560×320) '
      'keeps the latest words in the strip', (tester) async {
    await pumpCall(tester, const Size(400, 320), turns: _long);
    expectShown(_longLatest, 'before');
    window(const Size(560, 320));
    await tester.pumpAndSettle();
    expectShown(_longLatest, 'wider');
  });

  testWidgets('CALL-39.7: Redo in 568×320 keeps the struck latest line in '
      'the strip', (tester) async {
    await pumpCall(tester, const Size(568, 320), turns: _short);
    expectShown(_shortLatest, 'before');
    call().strikeLast();
    await tester.pumpAndSettle();
    expectShown(_shortLatest, 'after Redo');
  });

  testWidgets('CALL-39.7: the learner\'s turn replacing the tips in 568×320 '
      'is shown', (tester) async {
    await pumpCall(tester, const Size(568, 320), turns: _short);
    call().showTips();
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    call().commitTurn();
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expectShown(_said, 'after the turn');
  });

  testWidgets('CALL-39.7: a reader who scrolled below the latest words keeps '
      'that place when the turns change', (tester) async {
    await pumpCall(tester, const Size(568, 320), turns: _short);
    await tester.drag(scrollable(), const Offset(0, -300));
    await tester.pumpAndSettle();
    final end = list().maxScrollExtent;
    expect(list().pixels, end);
    call().strikeLast();
    await tester.pumpAndSettle();
    // Where the reader left it, or the list's end if that moved up.
    expect(
      list().pixels,
      list().maxScrollExtent < end ? list().maxScrollExtent : end,
    );
  });
}
