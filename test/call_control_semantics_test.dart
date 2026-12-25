import 'dart:ui' show Tristate;

import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/returning_user_db.dart';
import 'support/semantics_stops.dart';

/// A call with a conversation, which [listen] puts in Listening; it starts
/// nothing.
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

  void listen() => state = state.copyWith(phase: CallPhase.listening);

  @override
  Future<void> start({String language = 'en'}) async {}
}

/// Each of Call's controls, its icon (listening, unmuted) and its name.
const _controls = [
  (Icons.call_end, 'End'),
  (Icons.mic_none, 'Mute'),
  (Icons.replay, 'Redo'),
  (Icons.tune, 'Options'),
];

final _tile = find.byWidgetPredicate(
  (widget) => widget.runtimeType.toString() == '_ControlTile',
);

/// [node]'s rect in the view's coordinates.
Rect _globalRect(SemanticsNode node) {
  var rect = node.rect;
  for (SemanticsNode? n = node; n != null; n = n.parent) {
    final transform = n.transform;
    if (transform != null) rect = MatrixUtils.transformRect(transform, rect);
  }
  return rect;
}

/// K3 (CALL-31 line 1, 2026-11-11): with TalkBack, each of Call's controls
/// (End, Mute, Redo, Options) was followed by a second stop that said only
/// "Unlabelled", and a touch on a control's icon landed there: the square's
/// ink had a tap of its own. Each control is one named stop.
void main() {
  Future<void> pumpListeningCall(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.localesTestValue = const [Locale('en')];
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
    (container.read(callProvider.notifier) as _Call).listen();
    // Listening animates the circle without end: pump frames, not settle.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  for (final (name, size) in const [
    ('captioned (411×914)', Size(411, 914)),
    ('icon-only (568×320)', Size(568, 320)),
  ]) {
    testWidgets('K3: $name, each Call control is one named stop, and a touch '
        'on its icon finds it', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpListeningCall(tester, size);
      final tiles = [
        for (final (icon, _) in _controls)
          tester.getRect(find.ancestor(of: find.byIcon(icon), matching: _tile)),
      ];
      for (final (i, (icon, label)) in _controls.indexed) {
        // What a touch on the icon finds.
        final node = tester.getSemantics(find.byIcon(icon));
        final data = node.getSemanticsData();
        expect(spokenName(node), label, reason: '$icon: ${data.label}');
        expect(data.flagsCollection.isButton, isTrue, reason: label);
        if (label != 'Redo') {
          expect(data.hasAction(SemanticsAction.tap), isTrue, reason: label);
        }
        // And within the tile, no other stop that taps.
        final tapping = semanticsStops(tester).where(
          (n) =>
              n.getSemanticsData().hasAction(SemanticsAction.tap) &&
              tiles[i].overlaps(_globalRect(n)) &&
              tiles[i].inflate(1).contains(_globalRect(n).center),
        );
        expect(
          [for (final n in tapping) spokenName(n)],
          [label],
          reason: '$label: one stop that taps, and it is named',
        );
      }
      semantics.dispose();
    });
  }

  /// CALL-39.9: with a keyboard, Tab onto a control focuses its square's ink;
  /// a desktop screen reader (Narrator, VoiceOver on a Mac, Orca) and
  /// TalkBack with a keyboard follow the semantics node that reports focus,
  /// which is the control's named node.
  for (final (name, size) in const [
    ('captioned (411×914)', Size(411, 914)),
    ('icon-only (568×320)', Size(568, 320)),
  ]) {
    testWidgets('CALL-39.9: $name, Tab onto a Call control focuses its named '
        'node', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpListeningCall(tester, size);
      final owner = tester.binding.renderViews.first.owner!.semanticsOwner!;
      // Redo has nothing to redo in this call, so Tab passes it by.
      for (final (icon, label) in _controls.where((c) => c.$2 != 'Redo')) {
        final ink = find.descendant(
          of: find.ancestor(of: find.byIcon(icon), matching: _tile),
          matching: find.byType(InkWell),
        );
        expect(ink, findsOneWidget);
        // As Tab does: the next focusable control until this one has focus.
        var tabs = 0;
        while (Focus.maybeOf(
              tester.element(find.byIcon(icon)),
            )?.hasPrimaryFocus !=
            true) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump(const Duration(milliseconds: 50));
          expect(++tabs, lessThan(60), reason: 'Tab reaches $label');
        }
        final focused = <SemanticsNode>[];
        void visit(SemanticsNode n) {
          if (n.getSemanticsData().flagsCollection.isFocused ==
              Tristate.isTrue) {
            focused.add(n);
          }
          n.visitChildren((child) {
            visit(child);
            return true;
          });
        }

        visit(owner.rootSemanticsNode!);
        expect(
          [for (final n in focused) spokenName(n)],
          [label],
          reason: '$label: one focused node, and it is the named control',
        );
        expect(
          focused.single.getSemanticsData().flagsCollection.isButton,
          isTrue,
        );
      }
      semantics.dispose();
    });
  }
}
