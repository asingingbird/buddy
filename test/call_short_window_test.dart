import 'package:buddy/app/app.dart';
import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/returning_user_db.dart';

/// A call with a conversation the test sets; it starts nothing.
class _Call extends CallController {
  @override
  CallState build() => const CallState(
    turns: [
      CallTurn(
        id: 'a1',
        role: Role.assistant,
        text: 'Hi! What would you like to talk about today?',
      ),
      CallTurn(id: 'u1', role: Role.user, text: 'My trip to the museum.'),
      CallTurn(
        id: 'a2',
        role: Role.assistant,
        text: 'Lovely! What did you like most there?',
      ),
    ],
  );

  @override
  Future<void> start({String language = 'en'}) async {}
}

final _circle = find.byWidgetPredicate(
  (widget) => widget.runtimeType.toString() == '_PhaseIndicator',
);

const _controlIcons = [
  Icons.call_end,
  Icons.mic_none,
  Icons.replay,
  Icons.tune,
];

Finder _square(IconData icon) =>
    find.ancestor(of: find.byIcon(icon), matching: find.byType(InkWell)).first;

/// CALL-34 (owner, 2026-11-10): when Call's body leaves the conversation less
/// than three lines, the gap under the circle and the padding under the
/// controls give way, down to none, before anything else; the circle and the
/// controls keep their size, and a roomy window doesn't change. What shows
/// of the conversation is a whole line of the latest words, not the Hear
/// again and padding after them, which are a scroll down.
void main() {
  // Some of these windows are below Buddy's least window, which the app now
  // covers with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
  // with the view off they keep testing the screens' own layout there.
  setUp(() => debugMinimumSizeGateEnabled = false);
  tearDown(() => debugMinimumSizeGateEnabled = true);

  /// Call through the real router and shell in a [size] window, under a
  /// status bar [statusBar] px tall, in the OS language [locale].
  Future<void> pumpCall(
    WidgetTester tester, {
    required Size size,
    required double statusBar,
    required Locale locale,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = FakeViewPadding(top: statusBar);
    tester.view.viewPadding = FakeViewPadding(top: statusBar);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.localesTestValue = [locale];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    FlutterSecureStorage.setMockInitialValues({});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        callProvider.overrideWith(_Call.new),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    container.read(routerProvider).go('/call');
    await tester.pumpAndSettle();
  }

  /// The body under Call's top bar.
  Rect body(WidgetTester tester) {
    final scaffold = find
        .descendant(
          of: find.byType(CallScreen),
          matching: find.byType(Scaffold),
        )
        .first;
    final bar = find.descendant(of: scaffold, matching: find.byType(AppBar));
    final rect = tester.getRect(scaffold);
    return Rect.fromLTRB(
      rect.left,
      tester.getRect(bar).bottom,
      rect.right,
      rect.bottom,
    );
  }

  /// The transcript's viewport: what of the conversation shows.
  Rect viewport(WidgetTester tester) => tester.getRect(
    find
        .descendant(
          of: find.byType(FollowingListView<CallTurn>),
          matching: find.byType(Scrollable),
        )
        .first,
  );

  /// The glyph boxes of [text] on screen, a list of boxes per line, top to
  /// bottom.
  List<List<Rect>> glyphLines(WidgetTester tester, String text) {
    RenderEditable? editable;
    void visit(RenderObject o) {
      if (o is RenderEditable) {
        editable ??= o;
        return;
      }
      o.visitChildren(visit);
    }

    visit(tester.renderObject(find.text(text)));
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
    return [for (final top in lines.keys.toList()..sort()) lines[top]!];
  }

  /// Whether the transcript shows a whole line of [text]: every glyph box of
  /// one of its lines inside the viewport.
  bool showsWholeLine(WidgetTester tester, String text) {
    final view = viewport(tester);
    return glyphLines(tester, text).any(
      (line) => line.every(
        (glyph) =>
            glyph.top >= view.top - 0.01 && glyph.bottom <= view.bottom + 0.01,
      ),
    );
  }

  const latest = 'Lovely! What did you like most there?';

  for (final locale in const [Locale('en'), Locale('zh')]) {
    for (final (name, size, statusBar) in const [
      ('568×320 under a status bar', Size(568, 320), 24.0),
      ('568×320 without a status bar', Size(568, 320), 0.0),
      ('a 360×300 split screen', Size(360, 300), 24.0),
    ]) {
      testWidgets('CALL-34: in $name Call shows a whole line of the tutor\'s '
          'latest words, the circle and the controls, and nothing '
          'overflows (${locale.languageCode})', (tester) async {
        await pumpCall(
          tester,
          size: size,
          statusBar: statusBar,
          locale: locale,
        );
        expect(tester.takeException(), isNull);
        final room = body(tester);
        final transcript = viewport(tester);
        expect(
          showsWholeLine(tester, latest),
          isTrue,
          reason:
              'a whole line of the tutor\'s latest words shows in the '
              'transcript $transcript, not just its Hear again and padding: '
              '${glyphLines(tester, latest)}',
        );
        expect(tester.getSize(_circle), const Size.square(72));
        final circle = tester.getRect(_circle);
        expect(circle.top, greaterThanOrEqualTo(transcript.bottom - 0.01));
        for (final icon in _controlIcons) {
          final square = tester.getRect(_square(icon));
          expect(square.size, const Size.square(40), reason: '$icon');
          expect(square.top, greaterThanOrEqualTo(circle.bottom));
          expect(
            square.bottom,
            lessThanOrEqualTo(room.bottom),
            reason: '$icon',
          );
        }
      });
    }

    testWidgets('CALL-34: in a 360×300 split screen what comes after the '
        'latest words is a scroll down, and the list stays there '
        '(${locale.languageCode})', (tester) async {
      await pumpCall(
        tester,
        size: const Size(360, 300),
        statusBar: 24,
        locale: locale,
      );
      final scrollable = find
          .descendant(
            of: find.byType(FollowingListView<CallTurn>),
            matching: find.byType(Scrollable),
          )
          .first;
      final list = tester.state<ScrollableState>(scrollable).position;
      expect(list.pixels, lessThan(list.maxScrollExtent));
      await tester.drag(scrollable, const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(list.pixels, list.maxScrollExtent);
      // The screen building again (as a live call does) doesn't take the
      // list back up, nor offer Scroll to latest message there.
      tester.element(find.byType(CallScreen)).markNeedsBuild();
      await tester.pumpAndSettle();
      expect(list.pixels, list.maxScrollExtent);
      expect(find.byType(ScrollToBottomButton), findsNothing);
      expect(
        tester.getRect(find.byType(CallBubble).last).bottom,
        lessThanOrEqualTo(viewport(tester).bottom),
      );
    });

    testWidgets('CALL-34: a roomy window keeps the 24 px under the circle and '
        'the 32 px under the controls (${locale.languageCode})', (
      tester,
    ) async {
      await pumpCall(
        tester,
        size: const Size(390, 844),
        statusBar: 24,
        locale: locale,
      );
      expect(tester.takeException(), isNull);
      final circle = tester.getRect(_circle);
      final controls = tester.getRect(
        find
            .ancestor(
              of: find.byIcon(Icons.call_end),
              matching: find.byType(Wrap),
            )
            .first,
      );
      expect(controls.top - circle.bottom, 24);
      expect(body(tester).bottom - controls.bottom, 32);
      // And the transcript still follows the list's very end, the latest
      // line's Hear again and all.
      final list = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(FollowingListView<CallTurn>),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      expect(list.pixels, list.maxScrollExtent);
      expect(
        tester.getRect(find.byType(CallBubble).last).bottom,
        lessThanOrEqualTo(viewport(tester).bottom),
      );
    });
  }
}
