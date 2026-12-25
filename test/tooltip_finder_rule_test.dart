import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Since the move to material_ui (2026-11-25) the tests find tooltips with
/// test/support/tooltip_finder.dart's `findTooltip`, as flutter_test's own
/// finder never finds a material_ui tooltip excluded from semantics, and give
/// their apps `appLocalizationsDelegates`, as the generated list serves the
/// framework's Material strings. Two calls the move missed, each split over
/// two lines by dart format, stayed on the old finder; this keeps any more
/// from coming back.
void main() {
  /// Every Dart file under test/, its comments blanked out (line breaks
  /// kept), so a note about the old finder is not a use of it.
  Map<String, String> sources() => {
    for (final entity in Directory('test').listSync(recursive: true))
      if (entity is File && entity.path.endsWith('.dart'))
        entity.path.replaceAll(r'\', '/'): entity
            .readAsStringSync()
            .replaceAllMapped(
              RegExp(r'/\*[\s\S]*?\*/'),
              (m) => '\n' * '\n'.allMatches(m[0]!).length,
            )
            .replaceAll(RegExp(r'//.*'), ''),
  };

  /// Each place in [sources] that [pattern] matches, as path:line.
  List<String> uses(Map<String, String> sources, RegExp pattern) => [
    for (final MapEntry(key: path, value: text) in sources.entries)
      for (final match in pattern.allMatches(text))
        '$path:${'\n'.allMatches(text.substring(0, match.start)).length + 1}',
  ]..sort();

  test('tests find tooltips through findTooltip, not the framework finder', () {
    // A call on find, however dart format splits it; a helper of a file's
    // own, such as `_byTooltip(`, has no dot before it.
    final found = uses(
      sources(),
      RegExp(r'\.\s*byTooltip\s*\('),
    )..removeWhere((use) => use.startsWith('test/support/tooltip_finder.dart'));
    expect(found, isEmpty, reason: 'use findTooltip at $found');
  });

  test("tests don't use the generated localization delegates", () {
    // Spelled in two parts so this file is not a use of it.
    const generated =
        'AppLocalizations'
        '.localizationsDelegates';
    final found = uses(sources(), RegExp(RegExp.escape(generated)));
    expect(found, isEmpty, reason: 'use appLocalizationsDelegates at $found');
  });
}
