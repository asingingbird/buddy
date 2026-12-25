import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

/// Every semantics node a screen reader can stop on, nameless ones included,
/// in tree order: a node that merges its descendants is one stop, so they are
/// not visited.
List<SemanticsNode> semanticsStops(WidgetTester tester) {
  final nodes = <SemanticsNode>[];
  void visit(SemanticsNode node) {
    nodes.add(node);
    if (node.mergeAllDescendantsIntoThisNode) return;
    node.visitChildren((child) {
      visit(child);
      return true;
    });
  }

  visit(semanticsOwner(tester).rootSemanticsNode!);
  return nodes;
}

/// The owner of the test view's semantics tree, to perform actions on a node.
SemanticsOwner semanticsOwner(WidgetTester tester) =>
    tester.binding.renderViews.first.owner!.semanticsOwner!;

/// What a screen reader names a node by: its label, or its tooltip when it
/// has none (Android's content description).
String spokenName(SemanticsNode node) {
  final data = node.getSemanticsData();
  return data.label.isNotEmpty ? data.label : data.tooltip;
}
