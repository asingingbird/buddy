/// Shape 1: a **private widget builder** called with a literal in a slot it
/// renders — `_metaRow(theme, 'Size', value)` or `_metaRow(t, label: 'Size')`.
///
/// The base rule counts a display parameter only on a widget CLASS, and a
/// positional argument only in a call it knows renders. A private helper is
/// neither, so a literal handed to one reads exactly like a data argument — which
/// is how four English labels sat in a details sheet through every earlier wave,
/// in both the positional and the named spelling.
///
/// Judged by following the helper's PARAMETER into its body: only a slot whose
/// value actually reaches a rendering position counts, so a `kind`/`tag`
/// argument that merely picks an icon stays data.
library;

import 'dart_literal_scan.dart' show ScanResult, scanSource;
import 'ui_copy_scanner.dart' show ScannedLiteral, UiCopyRule;
import 'ui_copy_shape_support.dart';

final _builderDecl = RegExp(r'\bWidget\s+(_\w+)\s*\(');

/// Literals passed to a private widget builder in a slot that builder renders.
Iterable<ScannedLiteral> privateBuilderHits(
  String source,
  UiCopyRule rule, [
  ScanResult? scan,
]) {
  final result = scan ?? scanSource(source);
  final rendered = _renderedSlots(source, rule, result);
  return [
    for (final lit in result.literals)
      if (rendered[lit.callee] case final slots?)
        if (slots.contains(lit.argName ?? lit.positional)) lit,
  ];
}

/// For each private widget builder in [source], the slots whose value reaches a
/// rendering position in its body — a positional parameter's INDEX, or a named
/// parameter's NAME.
Map<String, Set<Object>> _renderedSlots(
  String source,
  UiCopyRule rule,
  ScanResult scan,
) {
  final out = <String, Set<Object>>{};
  for (final decl in _builderDecl.allMatches(source)) {
    final params = spanOf(source, decl.end - 1, '(', ')');
    if (params == null) continue;
    final list = source.substring(params.$1 + 1, params.$2);
    // A parameter name is only visible inside its own helper, so bounding the
    // body at the next builder declaration is enough.
    final after = _builderDecl.firstMatch(source.substring(params.$2));
    final bodyEnd = after == null ? source.length : params.$2 + after.start;
    bool renders(String name) =>
        rendersBetween(name, rule, scan, from: params.$2, to: bodyEnd);

    final slots = <Object>{};
    final positional = _positionalNames(list);
    for (var k = 0; k < positional.length; k++) {
      if (renders(positional[k])) slots.add(k);
    }
    for (final name in _namedParamNames(list)) {
      if (renders(name)) slots.add(name);
    }
    if (slots.isNotEmpty) out[decl.group(1)!] = slots;
  }
  return out;
}

/// The names of a parameter list's POSITIONAL parameters, in order.
List<String> _positionalNames(String params) => [
  for (final part in topLevelParts(params))
    if (RegExp(r'^[^{\[]*$').hasMatch(part)) ?lastIdentifier(part),
];

/// The names of a parameter list's NAMED parameters (`{required String label}`).
List<String> _namedParamNames(String params) {
  final at = params.indexOf('{');
  if (at == -1) return const [];
  final group = spanOf(params, at, '{', '}');
  if (group == null) return const [];
  return [
    for (final part in topLevelParts(params.substring(group.$1 + 1, group.$2)))
      ?lastIdentifier(part),
  ];
}
