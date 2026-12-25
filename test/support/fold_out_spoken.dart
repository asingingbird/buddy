// SET-35.1: what a fold-out header that isn't an ExpansionTile says after a
// tap, read the way a screen reader gets it: Android's live-region node, and
// the announcements sent through SystemChannels.accessibility elsewhere.

import 'dart:ui' show Tristate;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Every announcement's words sent through [SystemChannels.accessibility]
/// from now until the test ends, in order.
List<String> recordAnnouncements(WidgetTester tester) {
  final said = <String>[];
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockDecodedMessageHandler<Object?>(
    SystemChannels.accessibility,
    (message) async {
      if (message case {
        'type': 'announce',
        'data': final Map<Object?, Object?> data,
      }) {
        said.add(data['message']! as String);
      }
      return null;
    },
  );
  addTearDown(
    () => messenger.setMockDecodedMessageHandler<Object?>(
      SystemChannels.accessibility,
      null,
    ),
  );
  return said;
}

/// The live-region nodes over [header]'s own node: its siblings with the
/// same box. An ExpansionTile has one on Android, labelled with its state.
List<SemanticsNode> liveRegionsOver(WidgetTester tester, Finder header) {
  final node = tester.getSemantics(header);
  final found = <SemanticsNode>[];
  node.parent?.visitChildren((sibling) {
    if (!identical(sibling, node) &&
        sibling.getSemanticsData().flagsCollection.isLiveRegion &&
        sibling.rect == node.rect &&
        sibling.transform == node.transform) {
      found.add(sibling);
    }
    return true;
  });
  return found;
}

/// Checks that [header] has one live-region node over it labelled [state],
/// which a screen reader can't focus, and that the header's own node doesn't
/// say the state in its name too (it says it once, from its hint).
void _expectLiveState(
  WidgetTester tester,
  Finder header, {
  required String state,
  required List<String> words,
  required String reason,
}) {
  final live = liveRegionsOver(tester, header);
  expect(live, hasLength(1), reason: '$reason: one live region');
  final data = live.single.getSemanticsData();
  expect(data.label, state, reason: '$reason: its label');
  expect(
    data.flagsCollection.isAccessibilityFocusBlocked,
    isTrue,
    reason: '$reason: not focusable on its own',
  );
  expect(
    data.flagsCollection.isFocused,
    Tristate.none,
    reason: '$reason: no input focus either',
  );
  expect(data.hasAction(SemanticsAction.tap), isFalse, reason: reason);
  final name = tester.getSemantics(header).getSemanticsData().label;
  for (final word in words) {
    expect(name, isNot(contains(word)), reason: "$reason: the header's name");
  }
}

/// Taps the closed [header] open and closed again, checking after each tap
/// that the new state is spoken as an ExpansionTile speaks it on
/// [defaultTargetPlatform]: Android through a live region over the header,
/// iOS by an announcement one second later, elsewhere by one at once.
/// [said] is [recordAnnouncements]' list; [settle] pumps after a tap.
Future<void> expectStateSpokenAfterTaps(
  WidgetTester tester,
  Finder header, {
  required String collapsed,
  required String expanded,
  required List<String> said,
  required Future<void> Function() settle,
  required String reason,
}) async {
  final words = [collapsed, expanded];
  final android = defaultTargetPlatform == TargetPlatform.android;
  if (android) {
    _expectLiveState(
      tester,
      header,
      state: collapsed,
      words: words,
      reason: '$reason, closed',
    );
  } else {
    expect(
      liveRegionsOver(tester, header),
      isEmpty,
      reason: '$reason: no live region off Android',
    );
  }
  for (final (state, step) in [(expanded, 'opened'), (collapsed, 'closed')]) {
    said.clear();
    await tester.tap(header);
    await tester.pump();
    final why = '$reason, $step';
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        _expectLiveState(
          tester,
          header,
          state: state,
          words: words,
          reason: why,
        );
      case TargetPlatform.iOS:
        expect(said, isEmpty, reason: '$why: not at once on iOS');
        await tester.pump(const Duration(milliseconds: 999));
        expect(said, isEmpty, reason: '$why: not before 1 s on iOS');
        await tester.pump(const Duration(milliseconds: 1));
        expect(said, [state], reason: '$why: after 1 s on iOS');
      case TargetPlatform.fuchsia ||
          TargetPlatform.linux ||
          TargetPlatform.macOS ||
          TargetPlatform.windows:
        expect(said, [state], reason: '$why: at once');
    }
    await settle();
    // Said once; Android's live region speaks it, so nothing is announced
    // there.
    expect(said, android ? isEmpty : [state], reason: '$why: said once');
  }
}
