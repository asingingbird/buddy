// Cross-platform developer task runner (Windows/macOS/Linux).
//
// A `make`-free entry point so contributors without GNU Make + Unix tools
// (notably on Windows) can run the common tasks. Wraps `flutter` / `dart`,
// which are already required for the project.
//
// Usage:
//   dart run tool/run.dart <task> [args...]
//   dart run tool/run.dart help
//
// Tasks: `help` lists every task with its description (the `_tasks` map
// below).
import 'dart:io';

const _tasks = <String, String>{
  'analyze': 'Static analysis (flutter analyze)',
  'test': 'Run the test suite (flutter test)',
  'gate': 'Run the §2.5 secret-boundary gate',
  'release-gate':
      'Check release metadata, version alignment, Flatpak metainfo, and Public Suffix List freshness',
  'bump':
      'Bump the release version after ownership checks (<patch|minor|major|x.y.z>)',
  'psl':
      'Refresh the bundled Public Suffix List from publicsuffix.org (each release)',
  'inspect-backup': 'Report what a backup holds, no key values (<file.bbk>)',
  'gen': 'build_runner codegen (drift, etc.)',
  'l10n': 'Regenerate localizations (flutter gen-l10n)',
  'icons': 'Regenerate launcher icons',
  'run': 'Run the app (optional: run <device>, e.g. run windows)',
  'build': 'Build a target (build <macos|windows|linux|apk|...>)',
  'devices': 'List connected devices',
  'doctor': 'flutter doctor',
  'clean': 'flutter clean',
  'reset': 'clean + flutter pub get',
  'outdated': 'Show packages behind their latest release',
  'upgrade': 'Upgrade the SDK + deps (within pubspec constraints), then verify',
  'upgrade-major': 'Upgrade deps PAST pubspec constraints (edits pubspec.yaml)',
};

Future<int> _sh(String exe, List<String> args) async {
  stdout.writeln('\$ $exe ${args.join(' ')}');
  final p = await Process.start(
    exe,
    args,
    mode: ProcessStartMode.inheritStdio,
    runInShell: true,
  );
  return p.exitCode;
}

/// build_runner codegen (Drift `*.g.dart`, etc.). Shared by the `gen` task and
/// used as a prerequisite by `run`/`build` since generated code is gitignored.
Future<int> _gen() => _sh('dart', [
  'run',
  'build_runner',
  'build',
  '--delete-conflicting-outputs',
]);

/// Upgrades the SDK, then the packages, then proves the result still builds.
///
/// The SDK step is install-method aware: `flutter upgrade` only works on a git
/// checkout, so a Homebrew-cask SDK (the usual macOS setup) is upgraded through
/// brew instead — on a cask `flutter upgrade` fails with "not a git clone".
///
/// [major] passes `--major-versions`, which REWRITES the constraints in
/// pubspec.yaml. The default stays within them, so a routine upgrade can't
/// silently jump a major version.
Future<int> _upgrade({required bool major}) async {
  if (!major) {
    stdout.writeln('\n=== Flutter SDK ===');
    if (await _brewOwnsFlutter()) {
      stdout.writeln(
        '(homebrew cask — flutter upgrade does not work on a non-git SDK)',
      );
      final u = await _sh('brew', ['update']);
      if (u != 0) return u;
      final g = await _sh('brew', ['upgrade', '--cask', 'flutter']);
      if (g != 0) return g;
    } else {
      final f = await _sh('flutter', ['upgrade']);
      if (f != 0) return f;
    }
    final pinned = await _checkCiFlutterPin();
    if (pinned != 0) return pinned;
  } else {
    stdout.writeln(
      'This rewrites version constraints in pubspec.yaml. Review `git diff`.',
    );
  }

  stdout.writeln('\n=== Dart/Flutter packages ===');
  final p = await _sh('flutter', [
    'pub',
    'upgrade',
    if (major) '--major-versions',
  ]);
  if (p != 0) return p;

  // An SDK bump invalidates the native/Xcode build caches, but `flutter build`
  // still reports success while silently reusing a stale compiled Dart payload —
  // so `make run-macos`'s freshness guard then refuses to launch. Clear the
  // caches here rather than leaving the next build in that state.
  if (!major) {
    stdout.writeln('\n=== Clearing build caches (the SDK changed) ===');
    final c = await _sh('flutter', ['clean']);
    if (c != 0) return c;
    final pg = await _sh('flutter', ['pub', 'get']);
    if (pg != 0) return pg;
  }

  // Share CI's complete gate sequence, including regeneration after clean.
  stdout.writeln('\n=== Verifying ===');
  final a = await _sh('dart', ['run', 'tool/verify.dart']);
  if (a != 0) return a;
  final t = await _sh('flutter', ['test']);
  if (t != 0) return t;

  stdout.writeln(
    major
        ? '\nUpgraded. Review the pubspec.yaml diff.'
        : '\nUpgraded. Run `outdated` to see what still needs a constraint bump.',
  );
  return 0;
}

const _ciWorkflows = [
  '.github/workflows/ci.yml',
  '.github/workflows/release.yml',
];

/// CI and release build with the Flutter both workflows pin, so gates passed
/// under any other SDK (its resolver, formatter and analyzer) don't say CI
/// will pass. Stops, with what to change, unless the SDK is that one.
Future<int> _checkCiFlutterPin() async {
  final pins = {
    for (final path in _ciWorkflows)
      path: switch (File(path)) {
        final file when file.existsSync() => RegExp(
          r'''^\s*FLUTTER_VERSION:\s*["']?([^"'\s]+)''',
          multiLine: true,
        ).firstMatch(file.readAsStringSync())?.group(1),
        _ => null,
      },
  };
  final machine = await Process.run('flutter', [
    '--version',
    '--machine',
  ], runInShell: true);
  final installed = RegExp(
    r'"frameworkVersion"\s*:\s*"([^"]+)"',
  ).firstMatch('${machine.stdout}')?.group(1);
  if (installed != null && pins.values.every((pin) => pin == installed)) {
    return 0;
  }
  stderr.writeln(
    '\nFlutter is now ${installed ?? 'unknown'}, but CI and release pin '
    '${[for (final MapEntry(:key, :value) in pins.entries) '${value ?? 'none'} ($key)'].join(' and ')}, '
    'so the checks here would not be the ones CI runs. Stopped before the '
    'packages: set FLUTTER_VERSION in both workflows and the version '
    'README.md names to ${installed ?? 'this SDK\'s version'}, then run the '
    'upgrade again. To stay on the pinned SDK instead, go back to it and '
    'upgrade the packages by hand: make upgrade upgrades the SDK first.',
  );
  return 1;
}

/// Whether Homebrew installed the Flutter SDK (a cask, not a git checkout).
Future<bool> _brewOwnsFlutter() async {
  try {
    final which = await Process.run('brew', [
      'list',
      '--cask',
      'flutter',
    ], runInShell: true);
    return which.exitCode == 0;
  } catch (_) {
    return false; // no brew on PATH (Linux/Windows)
  }
}

Future<void> main(List<String> argv) async {
  exitCode = await _run(argv);
}

Future<int> _run(List<String> argv) async {
  final task = argv.isEmpty ? 'help' : argv.first;
  final rest = argv.skip(1).toList();

  Future<int> run;
  switch (task) {
    case 'analyze':
      run = _sh('flutter', ['analyze']);
    case 'test':
      run = _sh('flutter', ['test', ...rest]);
    case 'gate':
      run = _sh('dart', ['run', 'tool/check_secret_boundary.dart']);
    case 'release-gate':
      run = _sh('dart', [
        'run',
        'tool/check_release_metadata.dart',
        '--release',
        ...rest,
      ]);
    case 'bump':
      run = _sh('dart', ['run', 'tool/release/bump_version.dart', ...rest]);
    case 'psl':
      run = _sh('dart', [
        'run',
        'tool/release/update_public_suffix_list.dart',
        ...rest,
      ]);
    case 'inspect-backup':
      run = _sh('dart', ['run', 'tool/dev/inspect_backup.dart', ...rest]);
    case 'gen':
      run = _gen();
    case 'l10n':
      run = _sh('flutter', ['gen-l10n']);
    case 'icons':
      // As `make icons`: flutter_launcher_icons emits square icons from the
      // square master, then the Linux, Windows and Android legacy ones are
      // rounded to match the macOS look.
      final icons = await _sh('dart', [
        'run',
        'flutter_launcher_icons',
        '-f',
        'flutter_launcher_icons.yaml',
      ]);
      if (icons != 0) return icons;
      run = _sh(Platform.isWindows ? 'python' : 'python3', [
        'tool/gen_rounded_icons.py',
      ]);
    case 'run':
      // Generated code (*.g.dart) is gitignored, so ensure codegen has run
      // before launching — otherwise the Drift `part` files are missing and
      // the build fails with "Type not found" errors.
      final g = await _gen();
      if (g != 0) return g;
      run = _sh('flutter', [
        'run',
        if (rest.isNotEmpty) ...['-d', rest.first],
      ]);
    case 'build':
      if (rest.isEmpty) {
        stderr.writeln('build needs a target, e.g. `build windows`');
        return 2;
      }
      final gb = await _gen();
      if (gb != 0) return gb;
      run = _sh('flutter', ['build', ...rest]);
    case 'devices':
      run = _sh('flutter', ['devices']);
    case 'doctor':
      run = _sh('flutter', ['doctor']);
    case 'clean':
      run = _sh('flutter', ['clean']);
    case 'reset':
      final c = await _sh('flutter', ['clean']);
      run = c != 0 ? Future.value(c) : _sh('flutter', ['pub', 'get']);
    case 'outdated':
      run = _sh('flutter', ['pub', 'outdated']);
    case 'upgrade':
    case 'upgrade-major':
      run = _upgrade(major: task == 'upgrade-major');
    case 'help':
    case '--help':
    case '-h':
      _printHelp();
      return 0;
    default:
      stderr.writeln('Unknown task: $task\n');
      _printHelp();
      return 2;
  }
  return run;
}

void _printHelp() {
  stdout.writeln('Buddy task runner — dart run tool/run.dart <task>\n');
  _tasks.forEach((name, desc) {
    stdout.writeln('  ${name.padRight(10)} $desc');
  });
  stdout.writeln('\nExamples:');
  stdout.writeln('  dart run tool/run.dart test');
  stdout.writeln('  dart run tool/run.dart gate');
  stdout.writeln('  dart run tool/run.dart run windows');
}
