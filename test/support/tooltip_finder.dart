import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Tooltip;

/// `find.byTooltip` for Buddy's tooltips, which come from material_ui since
/// the move to Flutter 3.50 (2026-11-25). Use this, not `find.byTooltip`.
///
/// flutter_test finds a tooltip through the [RawTooltip] it builds, and reads
/// the Tooltip itself only when there is no such semantics tooltip (one
/// excluded from semantics, as a labelled button's is, or one with no
/// message). That Tooltip is the framework's own, which material_ui's is
/// not, so `find.byTooltip` never found a material_ui tooltip excluded from
/// semantics. This matches the same way, against material_ui's Tooltip.
Finder findTooltip(Pattern message, {bool skipOffstage = true}) {
  bool matches(String text) =>
      message is RegExp ? message.hasMatch(text) : text == message;
  return find.byWidgetPredicate((widget) {
    if (widget is Tooltip) {
      final text = widget.message ?? widget.richMessage!.toPlainText();
      if ((widget.excludeFromSemantics ?? false) || text.isEmpty) {
        return matches(text);
      }
    }
    return widget is RawTooltip && matches(widget.semanticsTooltip ?? '');
  }, skipOffstage: skipOffstage);
}
