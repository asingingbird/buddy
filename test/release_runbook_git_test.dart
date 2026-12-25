import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// PLAT-35 line 4: the owner's rule since 2026-11-26 is that every commit is
/// made with `TZ=UTC`, as a commit or annotated tag otherwise records the
/// owner's zone, and the push check refuses one that isn't in UTC. The
/// release and hotfix steps of docs/RELEASE.md committed, tagged and merged
/// without it, so the release commit was refused at push after its tag
/// already pointed at it.
void main() {
  /// The git commands of docs/RELEASE.md's bash blocks that write a commit
  /// or a tag with a time: a commit, a merge, a cherry-pick, a revert, a
  /// rebase or an am, and an annotated or signed tag (a lightweight tag
  /// records no time).
  List<String> timedGitCommands() {
    final runbook = File('docs/RELEASE.md').readAsStringSync();
    final commands = <String>[];
    for (final block in RegExp(r'```bash\n([\s\S]*?)```').allMatches(runbook)) {
      for (final line in block[1]!.split('\n')) {
        final code = line.split(RegExp(r'\s#')).first.trim();
        if (code.startsWith('#')) continue;
        for (final command in code.split(RegExp(r'&&|\|\||;'))) {
          final words = command.trim().split(RegExp(r'\s+'));
          final git = words.indexOf('git');
          if (git == -1 || git + 1 >= words.length) continue;
          final sub = words[git + 1];
          final rest = words.skip(git + 2);
          final writes =
              const {
                'commit',
                'merge',
                'cherry-pick',
                'revert',
                'rebase',
                'am',
              }.contains(sub) ||
              (sub == 'tag' &&
                  rest.any(
                    (w) => RegExp(
                      r'^(?:-[a-zA-Z]*[asmu]|--(?:annotate|sign|message|local-user)\b)',
                    ).hasMatch(w),
                  ));
          if (writes) commands.add(command.trim());
        }
      }
    }
    return commands;
  }

  test('every commit, merge and annotated tag the runbook makes is in UTC', () {
    final commands = timedGitCommands();
    // §2's release commit and tag, §9.3's hotfix commit, tag and merge.
    expect(commands.length, greaterThanOrEqualTo(5), reason: '$commands');
    expect(
      commands.where((c) => !c.startsWith('TZ=UTC git ')),
      isEmpty,
      reason: 'each runs as `TZ=UTC git …`',
    );
  });

  test('the release steps say why', () {
    final text = File(
      'docs/RELEASE.md',
    ).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    expect(
      text,
      contains(
        'Commit, tag and merge with `TZ=UTC` in front, as here and in §9.3: '
        'a commit or annotated tag otherwise records your time zone, and the '
        'pre-push check refuses one that isn\'t in UTC (owner, 2026-11-26).',
      ),
    );
  });
}
