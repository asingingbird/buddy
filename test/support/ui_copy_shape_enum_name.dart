/// Shape 3: an **enum `.name` in a visible position** — `Text(q.name)`,
/// `Text(state.effort?.name ?? x)`, `Tooltip(message: '${s.gender.name} · $d')`.
///
/// `.name` is the Dart identifier, which is also the value sent to the provider
/// and persisted with the setting, so rendering it prints `medium` on a Chinese
/// screen beside a picker that says 中 — and no literal appears anywhere for a
/// literal scan to find.
///
/// Two positions carry it, and each needs its own reading of the source:
///
///  * a bare ARGUMENT (`Text(q.name)`), decided by SUBSTITUTION: the occurrence
///    is replaced by a same-length string literal and the file re-scanned, so the
///    shape is judged by exactly the rule every argument is judged by — which is
///    why `q.name == 'high'` is not a hit (the rule's compared-literal exemption)
///    and `setString(k, q.name)` is not either (not a rendering call).
///  * INSIDE an interpolated display literal
///    (`Tooltip(message: '${g.name[0].toUpperCase()}…')`), which substitution
///    cannot reach: the scanner reports an interpolated literal WHOLE, with the
///    `${…}` left as written, so the masked chain sits inside a literal nobody
///    looks into. The speaker pills leaked "Female" that way for a whole wave.
///    Here the enclosing literal is judged by the same rule, and its TEXT is then
///    read for an enum `.name`.
///
/// Both are gated on the receiver being enum-typed, so a provider's or a city's
/// `.name` — data the user typed — is untouched.
library;

import 'dart_literal_scan.dart' show scanSource;
import 'ui_copy_scanner.dart' show ScannedLiteral, UiCopyRule;
import 'ui_copy_shape_support.dart';

/// A dotted chain ending in `.name`, through `?.` or `.`.
final _dotName = RegExp(r'\b([\w$]+(?:\s*\??\.\s*[\w$]+)*?)\s*\??\.\s*name\b');

/// `x.name` reads that render, where `x` is enum-typed.
Iterable<ScannedLiteral> enumNameHits(
  String source,
  UiCopyRule rule,
  EnumFacts enums,
) {
  if (enums.types.isEmpty) return const [];
  final locals = _enumLocals(source, enums);
  final literals = scanSource(source).literals;
  bool enumValued(String receiver) {
    final chain = receiver.split(RegExp(r'\s*\??\.\s*'));
    // A BARE receiver (`q.name`) must be established from THIS file — declared
    // as an enum, or bound by iterating one. The member map is repo-wide and
    // keyed by name alone, so trusting it for a bare local would make every
    // `for (final c in cities) Text(c.name)` a false hit the moment some other
    // file happens to declare a `UnitCategory c`. A DOTTED receiver
    // (`state.effort`, `s.gender`) names a field, which the map does identify
    // unambiguously enough to use.
    return chain.length > 1
        ? enums.isEnumValued(chain.last)
        : locals.contains(chain.last);
  }

  return [
    ..._argumentHits(source, rule, literals, enumValued),
    ..._interpolatedHits(rule, literals, enumValued),
  ];
}

/// `.name` in an ARGUMENT position, decided by substituting a same-length string
/// literal and re-running the base rule over the result.
///
/// Occurrences inside a string literal are skipped: masking them would rewrite
/// the literal's own body (and, for the brace-less `'$s.gender.name'` form, split
/// it), and they are covered by [_interpolatedHits] instead.
Iterable<ScannedLiteral> _argumentHits(
  String source,
  UiCopyRule rule,
  List<ScannedLiteral> literals,
  bool Function(String receiver) enumValued,
) {
  final inLiteral = _literalSpans(literals);
  final masked = StringBuffer();
  final spans = <(int, String)>[];
  var last = 0;
  for (final m in _dotName.allMatches(source)) {
    if (inLiteral.any((s) => m.start >= s.$1 && m.start < s.$2)) continue;
    if (!enumValued(m.group(1)!)) continue;
    // Same length as the source it replaces, so every later literal keeps its
    // offset and the two scans line up.
    masked
      ..write(source.substring(last, m.start))
      ..write("'${'A' * (m.end - m.start - 2)}'");
    last = m.end;
    spans.add((m.start, m.group(0)!));
  }
  if (spans.isEmpty) return const [];
  masked.write(source.substring(last));
  final byOffset = {
    for (final lit in scanSource(masked.toString()).literals) lit.offset: lit,
  };
  return [
    for (final (offset, text) in spans)
      if (byOffset[offset] case final lit?)
        if (rule.renders(lit)) _at(text, offset, lit),
  ];
}

/// `.name` interpolated INTO a literal that the base rule says renders.
Iterable<ScannedLiteral> _interpolatedHits(
  UiCopyRule rule,
  List<ScannedLiteral> literals,
  bool Function(String receiver) enumValued,
) => [
  for (final lit in literals)
    if (rule.renders(lit))
      for (final m in _dotName.allMatches(lit.text))
        if (enumValued(m.group(1)!)) _at(m.group(0)!, lit.offset, lit),
];

/// The hit for [text] at [offset], carrying the rendering position [lit] sits in.
ScannedLiteral _at(String text, int offset, ScannedLiteral lit) =>
    ScannedLiteral(
      text: text,
      offset: offset,
      callee: lit.callee,
      argName: lit.argName,
      positional: lit.positional,
      matchedAgainst: false,
    );

/// The `[start, end)` span of each scanned literal, quotes included.
///
/// Every literal the scanner records is single-line, in one quote on each side
/// (see `scanSource`), so its end follows from its body's length.
List<(int, int)> _literalSpans(List<ScannedLiteral> literals) => [
  for (final lit in literals) (lit.offset, lit.offset + lit.text.length + 2),
];

/// Locals in [source] bound to an enum value: declared with an enum type,
/// iterated over `EnumType.values` or over an enum-valued FIELD
/// (`caps.qualities`), or bound as the parameter of a `.map(…)` over one.
///
/// A bare collection name is deliberately NOT enough — see the note in
/// [enumNameHits].
Set<String> _enumLocals(String source, EnumFacts enums) {
  final names = enums.types.join('|');
  final out = <String>{
    for (final m in RegExp(
      '\\b(?:$names)\\??\\s+([\\w\$]+)',
    ).allMatches(source))
      m.group(1)!,
  };
  for (final m in RegExp(
    'for\\s*\\(\\s*(?:final|var|const)?\\s*([\\w\$]+)\\s+in\\s+'
    '(?:(?:$names)\\.values|[\\w\$]+\\s*\\??\\.\\s*([\\w\$]+))',
  ).allMatches(source)) {
    final field = m.group(2);
    if (field == null || enums.isEnumValued(field)) out.add(m.group(1)!);
  }
  for (final m in RegExp(
    r'\.\s*([\w$]+)\s*\.\s*map\s*(?:<[^>]*>)?\s*\(\s*\(?\s*([\w$]+)',
  ).allMatches(source)) {
    if (enums.isEnumValued(m.group(1)!)) out.add(m.group(2)!);
  }
  return out;
}
