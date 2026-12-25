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

const _latest = 'Lovely! What did you like most there?';

/// CALL-36 line 6 (owner, 2026-11-11): under Android's real bars (a taller
/// status bar, gesture navigation's bottom inset, a cutout at the side) the
/// shortest windows left Call's transcript less than a line once CALL-34's
/// gaps were gone, and the narrowest wrapped the icon-only controls into a
/// second row and overflowed. There the circle moves to the conversation's
/// right, drawn no taller than the strip, and the conversation runs down to
/// the controls, which close their gaps from 24 to 8 px rather than wrap.
void main() {
  // Some of these windows are below Buddy's least window, which the app now
  // covers with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
  // with the view off they keep testing the screens' own layout there.
  setUp(() => debugMinimumSizeGateEnabled = false);
  tearDown(() => debugMinimumSizeGateEnabled = true);

  /// Call through the real router and shell at [route] in a [size] window
  /// with Android's bars as the view's [insets], at OS text [scale], in the
  /// OS language [locale].
  Future<void> pumpCall(
    WidgetTester tester, {
    required String route,
    required Size size,
    required FakeViewPadding insets,
    required double scale,
    required Locale locale,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = insets;
    tester.view.viewPadding = insets;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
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
    container.read(routerProvider).go(route);
    await tester.pumpAndSettle();
  }

  /// The body under Call's top bar, inside the view's insets.
  Rect body(WidgetTester tester) {
    final scaffold = find
        .descendant(
          of: find.byType(CallScreen),
          matching: find.byType(Scaffold),
        )
        .first;
    final bar = find.descendant(of: scaffold, matching: find.byType(AppBar));
    final rect = tester.getRect(scaffold);
    final insets = tester.view.padding;
    return Rect.fromLTRB(
      rect.left,
      tester.getRect(bar).bottom,
      rect.right,
      rect.bottom,
    ).intersect(
      Rect.fromLTRB(
        insets.left,
        insets.top,
        tester.view.physicalSize.width - insets.right,
        tester.view.physicalSize.height - insets.bottom,
      ),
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

  /// The glyph boxes of the last line of [text] on screen.
  List<Rect> lastLine(WidgetTester tester, String text) {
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
    return lines[lines.keys.reduce((a, b) => a > b ? a : b)]!;
  }

  // Each window, the text scales at which the circle sits beside the
  // conversation (with the gaps gone the strip would still be shorter than a
  // line), and the circle's size there.
  for (final locale in const [Locale('en'), Locale('zh')]) {
    for (final (name, route, size, insets, besideAt, circle) in const [
      (
        'a 360×300 split under a 35 px status bar',
        '/call',
        Size(360, 300),
        FakeViewPadding(top: 35),
        [1.0, 2.0],
        72.0,
      ),
      (
        '568×320 on its side under a 28 px status bar with a 24 px gesture '
            'bar',
        '/call',
        Size(568, 320),
        FakeViewPadding(top: 28, bottom: 24),
        [1.0, 2.0],
        72.0,
      ),
      // Opened from Tools, as on the emulator, whose bar has no Call there.
      // Its 263 px bar has no room for six buttons, so New and Tips share the
      // title's row, 48 px tall, and the circle sits beside the conversation
      // at ×1 too (owner, 2026-11-11, CALL-37).
      (
        'a 295×320 split with a 32 px cutout on its left',
        '/tools/call',
        Size(295, 320),
        FakeViewPadding(left: 32),
        [1.0, 2.0],
        72.0,
      ),
      // The strip is 66 px, so the circle is drawn 66 px.
      (
        'a 320×278 split under a 32 px status bar',
        '/call',
        Size(320, 278),
        FakeViewPadding(top: 32),
        [1.0, 2.0],
        66.0,
      ),
    ]) {
      for (final scale in const [1.0, 2.0]) {
        final beside = besideAt.contains(scale);
        testWidgets('CALL-36.6: in $name at ×${scale.toInt()} Call shows the '
            'latest words\' last line whole, the circle '
            '${beside ? 'beside' : 'under'} it and the controls in one row, '
            'and nothing overflows (${locale.languageCode})', (tester) async {
          await pumpCall(
            tester,
            route: route,
            size: size,
            insets: insets,
            scale: scale,
            locale: locale,
          );
          expect(tester.takeException(), isNull);
          final room = body(tester);
          final transcript = viewport(tester);
          final line = lastLine(tester, _latest);
          expect(
            line.every(
              (glyph) =>
                  glyph.top >= transcript.top - 0.01 &&
                  glyph.bottom <= transcript.bottom + 0.01 &&
                  glyph.left >= room.left - 0.01 &&
                  glyph.right <= transcript.right + 0.01,
            ),
            isTrue,
            reason:
                'the last line of the tutor\'s latest words shows whole in '
                'the transcript $transcript: $line',
          );
          final disc = tester.getRect(_circle);
          if (beside) {
            // At the conversation's right, as tall as the strip allows.
            expect(disc.width, moreOrLessEquals(circle, epsilon: 0.5));
            expect(disc.height, moreOrLessEquals(circle, epsilon: 0.5));
            expect(disc.left, greaterThanOrEqualTo(transcript.right));
            expect(disc.right, lessThanOrEqualTo(room.right + 0.01));
            expect(disc.top, greaterThanOrEqualTo(transcript.top - 0.01));
            expect(disc.bottom, lessThanOrEqualTo(transcript.bottom + 0.01));
          } else {
            expect(disc.size, const Size.square(72));
            expect(disc.top, greaterThanOrEqualTo(transcript.bottom - 0.01));
          }
          // The four controls in one row under both, inside the body.
          final squares = [
            for (final icon in _controlIcons) tester.getRect(_square(icon)),
          ];
          for (final square in squares) {
            expect(square.size, const Size.square(40));
            expect(square.top, squares.first.top, reason: 'one row');
            expect(square.top, greaterThanOrEqualTo(transcript.bottom));
            expect(square.top, greaterThanOrEqualTo(disc.bottom - 0.01));
            expect(square.left, greaterThanOrEqualTo(room.left));
            expect(square.right, lessThanOrEqualTo(room.right));
            expect(square.bottom, lessThanOrEqualTo(room.bottom + 0.01));
          }
        });
      }
    }
  }
}
