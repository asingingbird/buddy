/// The facts about `lib/` the whole-repo copy gate derives once: every widget
/// class, and every enum plus the fields declared as one.
///
/// Derived rather than listed. The app declares 200+ widgets and 60+ enums, and a
/// hand-kept list stops covering the next one silently — which is the failure
/// mode this gate exists to prevent. Cached per process, because the gate and the
/// targeted display-field test both read them.
library;

import 'dart:io';

import 'ui_copy_scanner.dart' show widgetClassesIn;
import 'ui_copy_shapes.dart' show EnumFacts;

/// Every `.dart` file under `lib/`, excluding the generated translation catalog
/// (which holds the English template by definition).
Iterable<File> libSources() => [
  for (final f in Directory('lib').listSync(recursive: true))
    if (f is File &&
        f.path.endsWith('.dart') &&
        !f.path.startsWith('lib/l10n/'))
      f,
];

/// Every widget class declared anywhere under `lib/`.
Set<String> libWidgetClasses() => _facts().widgets;

/// Every enum under `lib/`, and every field/getter/parameter declared as one.
EnumFacts libEnumFacts() => _facts().enums;

class _LibFacts {
  const _LibFacts(this.widgets, this.enums);
  final Set<String> widgets;
  final EnumFacts enums;
}

_LibFacts? _cached;

final _enumDecl = RegExp(r'\benum\s+([A-Z][\w$]*)');

_LibFacts _facts() {
  final cached = _cached;
  if (cached != null) return cached;
  final sources = [for (final f in libSources()) f.readAsStringSync()];
  final widgets = <String>{};
  final types = <String>{};
  for (final s in sources) {
    widgets.addAll(widgetClassesIn(s));
    types.addAll(_enumDecl.allMatches(s).map((m) => m.group(1)!));
  }
  final members = <String, String>{};
  if (types.isNotEmpty) {
    final names = types.join('|');
    // `final ImageQuality quality;`, `List<ImageQuality> qualities`,
    // `ReasoningEffort? effort,` — the declaration forms a field, getter or
    // parameter takes. Matching the DECLARATION (not the use) is what keeps a
    // provider's or a city's `name` out of the enum set.
    final decl = RegExp(
      '\\b(?:(?:List|Set|Iterable)\\s*<\\s*($names)\\s*>|($names))'
      '\\??\\s+([\\w\$]+)\\s*[;=,){]',
    );
    for (final s in sources) {
      for (final m in decl.allMatches(s)) {
        members[m.group(3)!] = m.group(1) ?? m.group(2)!;
      }
    }
  }
  return _cached = _LibFacts(
    widgets,
    EnumFacts(types: types, members: members),
  );
}
