/// Shared machinery for the shape detectors in `ui_copy_shape_*.dart`.
///
/// Each shape asks the same two questions — "does the value of this NAME reach a
/// rendering position?" and "where does this bracket pair end?" — so both live
/// here once. Crucially, the answer to the first comes from [UiCopyRule], the
/// SAME rule every argument position is judged by: a shape detector never invents
/// a second idea of what "rendered" means, it only finds values the base scan
/// cannot see and hands them to that rule.
library;

import 'dart_literal_scan.dart' show ScanResult;
import 'ui_copy_scanner.dart'
    show ScannedIdentifierArg, ScannedLiteral, UiCopyRule;

/// The enum facts a scan needs: which types are enums, and which fields/getters
/// are declared as one (or as a collection of one).
///
/// Derived from `lib/` for the whole-repo gate (see `ui_copy_lib_facts.dart`) and
/// written by hand in a self-test, so both judge a snippet identically.
class EnumFacts {
  const EnumFacts({this.types = const {}, this.members = const {}});

  /// Enum type names (`ImageQuality`, `ReasoningEffort`).
  final Set<String> types;

  /// Field/getter/parameter name → the enum it is declared as
  /// (`reasoningEffort` → `ReasoningEffort`, `qualities` → `ImageQuality`).
  final Map<String, String> members;

  bool isEnumValued(String name) => types.contains(members[name]);
}

/// A pure-identifier argument judged as if the value it carries were written
/// there as a literal — the one bridge every shape crosses to reach [UiCopyRule].
ScannedLiteral asLiteral(ScannedIdentifierArg use) => ScannedLiteral(
  text: use.name,
  offset: use.offset,
  callee: use.callee,
  argName: use.argName,
  positional: use.positional,
  matchedAgainst: false,
);

/// Whether the value of [name] reaches a rendering position between [from] and
/// [to] (the whole file by default).
bool rendersBetween(
  String name,
  UiCopyRule rule,
  ScanResult scan, {
  int from = 0,
  int to = 1 << 30,
}) => scan.identifierArgs.any(
  (use) =>
      use.name == name &&
      use.offset >= from &&
      use.offset <= to &&
      rule.renders(asLiteral(use)),
);

/// The span of the bracket pair starting at [at], or null when it never closes.
(int, int)? spanOf(String source, int at, String open, String close) {
  var depth = 0;
  for (var i = at; i < source.length; i++) {
    final c = source[i];
    if (c == open) {
      depth++;
    } else if (c == close) {
      depth--;
      if (depth == 0) return (at, i);
    }
  }
  return null;
}

/// Splits [text] on its top-level commas.
List<String> topLevelParts(String text) {
  final out = <String>[];
  final buf = StringBuffer();
  var depth = 0;
  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if ('{[(<'.contains(c)) {
      depth++;
    } else if ('}])>'.contains(c)) {
      depth--;
    } else if (c == ',' && depth == 0) {
      out.add(buf.toString());
      buf.clear();
      continue;
    }
    buf.write(c);
  }
  out.add(buf.toString());
  return out;
}

/// The last identifier in [text] — a parameter declaration's NAME
/// (`required String label` → `label`).
String? lastIdentifier(String text) =>
    RegExp(r'[\w$]+').allMatches(text).lastOrNull?.group(0);
