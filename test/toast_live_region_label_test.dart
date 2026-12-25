import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/widgets/fade_toast.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// REG-241: TalkBack and VoiceOver speak a live region from that node's OWN
/// label. Android sends the live-region change only when the node is a live
/// region and its label changed (an empty label arrives as null, so nothing
/// changes), and iOS announces `node.label`. Since APP-19 line 5 the toast's
/// message scrolls, and a scroll view's semantics is a node boundary, so the
/// message became a grandchild and the live region's own label was empty:
/// no toast was spoken. The live region now carries the message itself, the
/// message is read once (not again on the scroll node), and Dismiss and the
/// actions stay stops of their own.
SemanticsNode _root(WidgetTester tester) =>
    tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!;

List<SemanticsNode> _all(SemanticsNode node) {
  final out = <SemanticsNode>[node];
  node.visitChildren((c) {
    out.addAll(_all(c));
    return true;
  });
  return out;
}

SemanticsNode? _liveRegion(WidgetTester tester) {
  final live = _all(
    _root(tester),
  ).where((n) => n.getSemanticsData().flagsCollection.isLiveRegion).toList();
  expect(live.length, lessThanOrEqualTo(1), reason: 'one toast at a time');
  return live.isEmpty ? null : live.single;
}

const _long =
    'No voice-input model installed. Download one in Voice & speech to '
    'dictate here, or choose a cloud speech provider; until then the '
    'microphone stays off and nothing you say is sent anywhere.';

void main() {
  late BuildContext ctx;

  Future<void> pumpHost(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    double scale = 1,
    double keyboard = 0,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      l10nHost(
        Builder(
          builder: (context) {
            ctx = context;
            return const SizedBox.expand();
          },
        ),
        scaffold: true,
      ),
    );
  }

  void show(String message, {String? action}) => showFadeToast(
    Overlay.of(ctx),
    message: message,
    level: NotificationLevel.info,
    action: action == null
        ? null
        : ToastAction(label: action, onPressed: () {}),
  );

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
  }

  /// The live region's own label is [message], no other node reads the
  /// message again, and Dismiss (and [action]) are nodes of their own under
  /// the live region.
  void expectSpoken(WidgetTester tester, String message, {String? action}) {
    final live = _liveRegion(tester);
    expect(live, isNotNull);
    expect(live!.getSemanticsData().label, message);
    final others = _all(
      _root(tester),
    ).where((n) => n != live && n.getSemanticsData().label.contains(message));
    expect(others, isEmpty, reason: 'the message is read once');
    final under = _all(live).skip(1).map((n) => n.getSemanticsData());
    expect(
      under.where(
        (d) =>
            d.tooltip == 'Dismiss' &&
            d.flagsCollection.isButton &&
            d.hasAction(SemanticsAction.tap),
      ),
      hasLength(1),
      reason: 'Dismiss is its own stop',
    );
    if (action != null) {
      expect(
        under.where(
          (d) =>
              d.label == action &&
              d.flagsCollection.isButton &&
              d.hasAction(SemanticsAction.tap),
        ),
        hasLength(1),
        reason: '$action is its own stop',
      );
    }
  }

  for (final (message, action) in [
    ('Saved', null),
    ('Item deleted', 'Undo'),
    ('Could not save the setting.', null),
  ]) {
    testWidgets('REG-241: "$message" is the live region\'s own label', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await pumpHost(tester);
      show(message, action: action);
      await settle(tester);
      expectSpoken(tester, message, action: action);
      hideFadeToast();
      await tester.pumpAndSettle();
      semantics.dispose();
    });
  }

  testWidgets('REG-241: a long message that scrolls is spoken whole, on a '
      'phone on its side with the keyboard up at OS text ×2', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpHost(tester, size: const Size(568, 320), scale: 2, keyboard: 160);
    show(_long, action: 'Undo');
    await settle(tester);
    // The message does scroll here (APP-19 line 5's layout is kept).
    final scroll = tester.widget<SingleChildScrollView>(
      find.descendant(
        of: find.byType(Overlay),
        matching: find.byType(SingleChildScrollView),
      ),
    );
    expect(scroll.controller!.position.maxScrollExtent, greaterThan(0));
    expectSpoken(tester, _long, action: 'Undo');
    hideFadeToast();
    await tester.pumpAndSettle();
    semantics.dispose();
  });

  testWidgets('REG-241: a toast that replaces another is announced with its '
      'own message', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpHost(tester);
    show('Saved');
    await settle(tester);
    expectSpoken(tester, 'Saved');
    show('Item deleted', action: 'Undo');
    await settle(tester);
    await tester.pumpAndSettle();
    expectSpoken(tester, 'Item deleted', action: 'Undo');
    hideFadeToast();
    await tester.pumpAndSettle();
    semantics.dispose();
  });
}
