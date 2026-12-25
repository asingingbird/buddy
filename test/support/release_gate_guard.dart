import '../../tool/verify.dart' show verificationCommands;

const _runner = 'dart run tool/verify.dart';

/// The shared runner's commands as steps with the runner step's own controls,
/// one per working directory, one command per line.
Iterable<Map<dynamic, dynamic>> _runnerSteps(Map<dynamic, dynamic> step) sync* {
  final byDirectory = <String?, List<String>>{};
  for (final command in verificationCommands) {
    byDirectory
        .putIfAbsent(command.workingDirectory, () => [])
        .add('${command.executable} ${command.arguments.join(' ')}');
  }
  for (final entry in byDirectory.entries) {
    yield {
      ...step,
      'run': entry.value.join('\n'),
      'working-directory': entry.key ?? step['working-directory'],
    };
  }
}

/// Expand the shared runner so the lockfile guard still sees each dependency
/// directory and its analyze/tests, rather than trusting an opaque invocation.
Iterable<Map<dynamic, dynamic>> releaseGateSteps(
  Map<dynamic, dynamic> job,
) sync* {
  for (final step
      in (job['steps'] as List<dynamic>).cast<Map<dynamic, dynamic>>()) {
    if (step['run'] == _runner) {
      yield* _runnerSteps(step);
    } else {
      yield step;
    }
  }
}

/// always(), failure() and cancelled(): an `if` calling one runs its job even
/// when a job it needs failed (success() is the default).
final _statusCheck = RegExp(r'\b(?:always|failure|cancelled)\s*\(');

/// A present command is not a gate when it is skipped, allowed to fail, or
/// executed in a different directory. Report all discrepancies for diagnostics.
List<String> releaseGateFailures(
  Map<dynamic, dynamic> ci,
  Map<dynamic, dynamic> release,
) {
  final failures = <String>[];
  final verify = release['verify'] as Map<dynamic, dynamic>;
  for (final field in ['if', 'continue-on-error']) {
    if (verify.containsKey(field)) failures.add('verify has $field');
  }
  // A job that needs verify, itself or through another job, must not run
  // after verify failed. The summary only reports the build's result, and
  // fails unless it succeeded, so it runs always().
  List<dynamic> needs(Object? job) =>
      switch ((release[job] as Map<dynamic, dynamic>?)?['needs']) {
        final String one => [one],
        final List<dynamic> many => many,
        _ => const [],
      };
  bool needsVerify(Object? job, Set<Object?> seen) =>
      seen.add(job) &&
      needs(job).any((need) => need == 'verify' || needsVerify(need, seen));
  for (final MapEntry(key: name, value: job) in release.entries) {
    final condition = (job as Map<dynamic, dynamic>)['if'];
    if (name != 'summary' &&
        condition is String &&
        _statusCheck.hasMatch(condition) &&
        needsVerify(name, {})) {
      failures.add('$name can run after verify failed: if: $condition');
    }
  }
  // A step of verify matches only as a whole: a line of a longer script can
  // be skipped, or its failure ignored, by the lines around it. Only the
  // shared runner's commands, which stop at the first failure, match by line.
  final steps = (verify['steps'] as List<dynamic>)
      .cast<Map<dynamic, dynamic>>();
  final runnerSteps = [
    for (final step in steps)
      if (step['run'] == _runner) ..._runnerSteps(step),
  ];
  for (final gate
      in (ci['build'] as Map<dynamic, dynamic>)['needs'] as List<dynamic>) {
    final gateJob = ci[gate] as Map<dynamic, dynamic>;
    for (final step
        in (gateJob['steps'] as List<dynamic>).cast<Map<dynamic, dynamic>>()) {
      final sourceRun = step['run'];
      if (sourceRun is! String) continue;
      // A gate is its command and the environment it runs in: the same
      // tests in another time zone are another gate (PLAT-35 line 2).
      final env = _env(gateJob, step);
      // CI's test jobs each run a share of the files, which together are
      // verify's one `flutter test`; a test step with an env of its own runs
      // chosen files again in it, so verify runs it as written.
      final run = sourceRun.contains('flutter test') && env.isEmpty
          ? 'flutter test'
          : sourceRun.trim();
      final matches = [
        for (final candidate in steps)
          if (candidate['run'] case final String script
              when script.trim() == run &&
                  _sameEnv(_env(verify, candidate), env))
            candidate,
        for (final candidate in runnerSteps)
          if ((candidate['run'] as String)
                  .split('\n')
                  .map((line) => line.trim())
                  .contains(run) &&
              _sameEnv(_env(verify, candidate), env))
            candidate,
      ];
      if (matches.isEmpty) {
        failures.add(
          'verify misses $gate: $run'
          '${env.isEmpty ? '' : ' (env ${_describe(env)})'}',
        );
        continue;
      }
      if (!matches.any(
        (candidate) =>
            !candidate.containsKey('if') &&
            !candidate.containsKey('continue-on-error') &&
            candidate['working-directory'] == step['working-directory'],
      )) {
        failures.add('verify disables or relocates $gate: $run');
      }
    }
  }
  return failures;
}

/// The variables [step] runs with that its job and the step itself set (the
/// workflow's own `env`, the same in both workflows, aside).
Map<String, String> _env(
  Map<dynamic, dynamic> job,
  Map<dynamic, dynamic> step,
) => {
  for (final scope in [job['env'], step['env']])
    if (scope is Map)
      for (final MapEntry(:key, :value) in scope.entries) '$key': '$value',
};

bool _sameEnv(Map<String, String> a, Map<String, String> b) =>
    a.length == b.length && a.entries.every((e) => b[e.key] == e.value);

String _describe(Map<String, String> env) =>
    [for (final MapEntry(:key, :value) in env.entries) '$key=$value'].join(' ');

/// `dart run`, `dart test` and the `flutter` commands but the enforcing
/// `pub get`: each resolves packages itself when they aren't yet.
final _resolvesPackages = RegExp(
  r'(?:^|[\s;&|(])(?:dart\s+(?:run|test)\b|'
  r'flutter\s+(?:test|build|analyze|run|gen-l10n|pub(?!\s+get\s+--enforce-lockfile\b))\b)',
);
final _enforcesLockfile = RegExp(
  r'^(?:dart|flutter) pub get --enforce-lockfile$',
);

/// In a fresh checkout (no package config) a command that resolves packages
/// itself runs a plain `pub get`, which rewrites a stale pubspec.lock instead
/// of failing on it. So in each job a step of its own, never skipped or
/// allowed to fail, must enforce the lock in the same directory before the
/// first such command; the shared runner's enforce comes after its own
/// `dart run` has resolved. Lists the jobs where it doesn't.
List<String> lockfileOrderFailures(Map<dynamic, dynamic> jobs) {
  final failures = <String>[];
  for (final MapEntry(key: name, value: job) in jobs.entries) {
    final enforced = <String>{};
    for (final step
        in ((job as Map<dynamic, dynamic>)['steps'] as List<dynamic>? ??
                const [])
            .cast<Map<dynamic, dynamic>>()) {
      final run = step['run'];
      if (run is! String) continue;
      final directory = step['working-directory'] as String? ?? '.';
      if (_enforcesLockfile.hasMatch(run.trim()) &&
          !step.containsKey('if') &&
          !step.containsKey('continue-on-error')) {
        enforced.add(directory);
      } else if (!enforced.contains(directory) &&
          _resolvesPackages.hasMatch(run)) {
        final command = run
            .split('\n')
            .map((line) => line.trim())
            .firstWhere(_resolvesPackages.hasMatch, orElse: run.trim);
        failures.add(
          '$name resolves packages in $directory before it enforces the '
          'lockfile there: $command',
        );
        break;
      }
    }
  }
  return failures;
}
