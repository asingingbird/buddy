/// The three shapes of leaked display copy that an ARGUMENT-position scan cannot
/// see, gathered behind one call.
///
/// Each detector lives in its own file next to this one — one file per shape, so
/// the reasoning for a shape sits with its code — and every one of them decides
/// "does this render?" with the SAME [UiCopyRule] the base scan uses:
///
///  * `ui_copy_shape_builder.dart` — a private widget builder's rendered slot
///    (`_metaRow(theme, 'Size', v)`).
///  * `ui_copy_shape_record.dart` — a record literal whose destructured label is
///    rendered (`const options = [('en', 'English')]` + `Text(label)`).
///  * `ui_copy_shape_enum_name.dart` — an enum's `.name` in a visible position
///    (`Text(q.name)`), which prints the wire value on a translated screen.
library;

import 'dart_literal_scan.dart' show scanSource;
import 'ui_copy_scanner.dart' show ScannedLiteral, UiCopyRule;
import 'ui_copy_shape_builder.dart';
import 'ui_copy_shape_enum_name.dart';
import 'ui_copy_shape_record.dart';
import 'ui_copy_shape_support.dart';

export 'ui_copy_shape_builder.dart' show privateBuilderHits;
export 'ui_copy_shape_enum_name.dart' show enumNameHits;
export 'ui_copy_shape_record.dart' show recordLabelHits;
export 'ui_copy_shape_support.dart' show EnumFacts;

/// Every leak in [source] these three shapes cover.
Iterable<ScannedLiteral> shapeHits(
  String source,
  UiCopyRule rule, {
  EnumFacts enums = const EnumFacts(),
}) {
  final scan = scanSource(source);
  return [
    ...privateBuilderHits(source, rule, scan),
    ...recordLabelHits(source, rule, scan),
    ...enumNameHits(source, rule, enums),
  ];
}
