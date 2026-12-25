import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// PLAT-33 line 3: `dart run tool/run.dart icons`, the Makefile's stand-in
/// where make is missing, ran only flutter_launcher_icons, so it wrote
/// square Windows and Android legacy icons over the rounded ones `make icons`
/// leaves. It runs `make icons`' steps, in order, with dart and python3
/// faked here (no icon is written).
void main() {
  late Directory root;
  late File log;
  late String dart;

  setUp(() async {
    // The SDK's own VM, not flutter/bin/dart's wrapper script, so the fakes
    // below are the only dart and python3 on PATH.
    final wrapper = (await Process.run('bash', [
      '-c',
      'command -v dart',
    ])).stdout.toString().trim();
    final vm = File('${File(wrapper).parent.path}/cache/dart-sdk/bin/dart');
    dart = vm.existsSync() ? vm.path : wrapper;
    root = await Directory.systemTemp.createTemp('run-icons-');
    log = File('${root.path}/calls.log');
  });
  tearDown(() => root.delete(recursive: true));

  /// Runs the icons task with dart and python3 faked on PATH, each noting
  /// its call; [failing] exits 1.
  Future<ProcessResult> icons({String? failing}) async {
    final bin = await Directory('${root.path}/bin').create();
    for (final name in ['dart', 'python3']) {
      final fake = File('${bin.path}/$name');
      await fake.writeAsString(
        '#!/bin/sh\n'
        'echo "$name \$*" >> "${log.path}"\n'
        'exit ${name == failing ? 1 : 0}\n',
      );
      expect((await Process.run('chmod', ['+x', fake.path])).exitCode, 0);
    }
    return Process.run(
      dart,
      [File('tool/run.dart').absolute.path, 'icons'],
      workingDirectory: root.path,
      environment: {
        'PATH': '${bin.path}:/usr/bin:/bin',
        'HOME': Platform.environment['HOME'] ?? root.path,
      },
      includeParentEnvironment: false,
    );
  }

  /// The commands `make icons` runs: its recipe's lines that make echoes
  /// and runs (not its `@#` comments).
  List<String> makeIcons() {
    final lines = File('Makefile').readAsLinesSync();
    final start = lines.indexWhere((l) => l.startsWith('icons:'));
    expect(start, isNot(-1));
    return [
      for (final line
          in lines.skip(start + 1).takeWhile((l) => l.startsWith('\t')))
        if (!line.trim().startsWith('@')) line.trim(),
    ];
  }

  test('runs the steps of make icons, rounding after the icons', () async {
    final result = await icons();
    expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
    final steps = makeIcons();
    expect(steps, [
      'dart run flutter_launcher_icons -f flutter_launcher_icons.yaml',
      'python3 tool/gen_rounded_icons.py',
    ]);
    expect(await log.readAsLines(), steps);
  }, skip: !Platform.isLinux && !Platform.isMacOS);

  test('a failed icon step rounds nothing and fails the task', () async {
    final result = await icons(failing: 'dart');
    expect(result.exitCode, isNot(0));
    expect(await log.readAsLines(), [
      'dart run flutter_launcher_icons -f flutter_launcher_icons.yaml',
    ]);
  }, skip: !Platform.isLinux && !Platform.isMacOS);
}
