import 'dart:ui' show Tristate;

import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/semantics_stops.dart';

List<SemanticsData> _allNodes(WidgetTester tester) =>
    semanticsStops(tester).map((n) => n.getSemanticsData()).toList();

void main() {
  // XC-45 line 23: TalkBack stopped on a nameless "off. Switch" on top of
  // Chat's and Draw's Search button, then on "Search. Button": the toggled
  // state and the name sat on two nodes.
  for (final open in [false, true]) {
    testWidgets('Search is one stop with its name and on/off state '
        '(open: $open)', (tester) async {
      final semantics = tester.ensureSemantics();
      final controller = FollowingListController();
      controller.searchOpen.value = open;
      // As when a conversation's list is built: Search is disabled while
      // none is (XC-70.17 A).
      controller.searchable.value = true;
      await tester.pumpWidget(
        l10nHost(
          Center(child: FollowingListSearchButton(controller: controller)),
          scaffold: true,
        ),
      );
      final toggles = _allNodes(
        tester,
      ).where((d) => d.flagsCollection.isToggled != Tristate.none).toList();
      expect(toggles, hasLength(1));
      final node = toggles.single;
      expect('${node.label}${node.tooltip}', 'Search');
      expect(node.flagsCollection.isButton, isTrue);
      expect(node.flagsCollection.isToggled.toBoolOrNull(), open);
      expect(node.hasAction(SemanticsAction.tap), isTrue);
      // The name is not a second stop beside the state.
      expect(
        _allNodes(
          tester,
        ).where((d) => d.label == 'Search' || d.tooltip == 'Search'),
        hasLength(1),
      );
      semantics.dispose();
    });
  }

  // The same wrapper on a message chip (a code block's Search toggle): it
  // already reads as one stop, and must stay so.
  for (final active in [false, true]) {
    testWidgets('a toggle chip is one stop with its name and state '
        '(active: $active)', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(
        l10nHost(
          Center(
            child: MessageActionButton(
              icon: Icons.search,
              label: 'Search',
              onPressed: () {},
              active: active,
            ),
          ),
          scaffold: true,
        ),
      );
      final toggles = _allNodes(
        tester,
      ).where((d) => d.flagsCollection.isToggled != Tristate.none).toList();
      expect(toggles, hasLength(1));
      final node = toggles.single;
      expect('${node.label}${node.tooltip}', 'Search');
      expect(node.flagsCollection.isButton, isTrue);
      expect(node.flagsCollection.isToggled.toBoolOrNull(), active);
      expect(node.hasAction(SemanticsAction.tap), isTrue);
      semantics.dispose();
    });
  }
}
