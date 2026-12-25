import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'REG158 Windows drop path reader retains 260+ Unicode characters',
    () async {
      final root = await Directory.systemTemp.createTemp('buddy-drop-path-');
      addTearDown(() => root.delete(recursive: true));
      final executable = '${root.path}/drop_path_test';
      final build = await Process.run('c++', [
        '-std=c++17',
        '-fsanitize=address,undefined',
        '-fno-omit-frame-pointer',
        'packages/desktop_drop/windows/test/drop_path_test.cpp',
        '-o',
        executable,
      ]);
      expect(build.exitCode, 0, reason: '${build.stdout}\n${build.stderr}');
      final result = await Process.run(executable, []);
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      expect(result.stdout, contains('All drop paths retained'));
    },
    skip: !Platform.isLinux
        ? 'Portable ASan regression uses the Linux C++ toolchain; actual Explorer drop remains a Windows check.'
        : false,
  );
}
