import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// PLAT-35 line 3: `make help` prints `dart run tool/run.dart help` first,
/// then the targets only make has, under "… (make only):" headings. bump
/// and psl were listed there though run.dart runs both, so a developer
/// without make, whom the Makefile's header sends to run.dart, read that
/// the release's version bump and Public Suffix refresh needed make.
void main() {
  /// The task names in run.dart's `_tasks`, the list its help prints.
  Set<String> runDartTasks() {
    final source = File('tool/run.dart').readAsLinesSync();
    final start = source.indexWhere((l) => l.startsWith('const _tasks = '));
    expect(start, isNot(-1));
    return {
      for (final line in source.skip(start + 1).takeWhile((l) => l != '};'))
        if (RegExp(r"^  '([a-z0-9-]+)':").firstMatch(line) case final m?) m[1]!,
    };
  }

  /// The names `make help` echoes under each heading, by heading.
  Map<String, List<String>> makeHelpSections() {
    final lines = File('Makefile').readAsLinesSync();
    final start = lines.indexWhere((l) => l.startsWith('help:'));
    expect(start, isNot(-1));
    final sections = <String, List<String>>{};
    String? heading;
    for (final line
        in lines.skip(start + 1).takeWhile((l) => l.startsWith('\t'))) {
      final echoed = RegExp(r'^\t@echo "(.*)"$').firstMatch(line)?[1];
      if (echoed == null) continue;
      if (!echoed.startsWith(' ')) {
        heading = echoed;
        sections[heading] = [];
      } else if (heading != null) {
        sections[heading]!.add(echoed.trim().split(RegExp(r'\s+')).first);
      }
    }
    return sections;
  }

  test('no target listed as make only is a run.dart task', () {
    final tasks = runDartTasks();
    expect(tasks, containsAll(['bump', 'psl', 'icons', 'test']));
    final makeOnly = {
      for (final MapEntry(key: heading, value: names)
          in makeHelpSections().entries)
        if (heading.contains('(make only)')) heading: names,
    };
    expect(makeOnly, isNotEmpty);
    final makefile = File('Makefile').readAsStringSync();
    for (final MapEntry(key: heading, value: names) in makeOnly.entries) {
      expect(names, isNotEmpty, reason: heading);
      expect(
        names.where(tasks.contains),
        isEmpty,
        reason: '$heading lists tasks `dart run tool/run.dart` runs too',
      );
      // Each is a target of its own, named as make knows it.
      for (final name in names) {
        expect(
          RegExp(
            '^${RegExp.escape(name)}:',
            multiLine: true,
          ).hasMatch(makefile),
          isTrue,
          reason: '$heading lists $name, which is no Makefile target',
        );
      }
    }
  });

  // PLAT-44 line 16: run-macos wrote its build log to the fixed
  // /tmp/buddy_build.log, which two checkouts building at once share (one
  // could pass the build check on the other's line) and which another
  // account could plant as a link. No recipe names a fixed /tmp path.
  test('no make recipe writes to a fixed /tmp path', () {
    final recipes = File(
      'Makefile',
    ).readAsLinesSync().where((l) => l.startsWith('\t'));
    expect(recipes.where((l) => l.contains('/tmp/')), isEmpty);
    final runMacos = File('Makefile').readAsStringSync();
    expect(runMacos, contains('LOG=build/macos_build.log'));
    expect(runMacos, contains('''grep -q 'Built build/macos' "\$\$LOG"'''));
  });
}
