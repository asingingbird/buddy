import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    "the vendored pasteboard's Windows clipboard path reader retains 260+ "
    'Unicode characters',
    () async {
      final root = await Directory.systemTemp.createTemp('buddy-clip-path-');
      addTearDown(() => root.delete(recursive: true));
      final executable = '${root.path}/clipboard_path_test';
      final build = await Process.run('c++', [
        '-std=c++17',
        '-fsanitize=address,undefined',
        '-fno-omit-frame-pointer',
        'packages/pasteboard/windows/test/clipboard_path_test.cpp',
        '-o',
        executable,
      ]);
      expect(build.exitCode, 0, reason: '${build.stdout}\n${build.stderr}');
      final result = await Process.run(executable, []);
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      expect(result.stdout, contains('All copied paths retained'));
    },
    skip: !Platform.isLinux
        ? 'Portable ASan regression uses the Linux C++ toolchain; an actual '
              'Explorer copy remains a Windows check.'
        : false,
  );

  // PLAT-37: upstream's CreateBMPFile left the DIB section selected into a
  // memory DC it never deleted (made from a desktop window DC it never
  // released), so the image read's DeleteObject(dst_hbitmap) failed and every
  // clipboard picture read kept its whole pixel buffer until Buddy quit.
  // Windows can't run here, so this reads the source: whatever CreateBMPFile
  // takes it gives back after its last use, and the bitmap is in no DC when
  // GetDIBits reads it (GetDIBits requires that) or when the caller deletes it.
  test('the Windows picture read gives back every GDI object it takes', () {
    final plugin = File(
      'packages/pasteboard/windows/pasteboard_plugin.cpp',
    ).readAsStringSync();
    final bmp = _codeOf(_body(plugin, 'void CreateBMPFile('));
    final read = bmp.indexOf('GetDIBits(');
    final lastUse = bmp.lastIndexOf('WriteFile(');
    expect(read, greaterThan(0));
    expect(lastUse, greaterThan(read));
    expect(
      bmp,
      isNot(contains('GetWindowDC(')),
      reason: 'a window DC taken for one call is never released',
    );
    for (final (take, give) in [
      ('GetDC(', 'ReleaseDC('),
      ('CreateCompatibleDC(', 'DeleteDC('),
      ('CreateBitmapInfoStruct(', 'LocalFree('),
    ]) {
      final taken = RegExp(RegExp.escape(take)).allMatches(bmp).length;
      final given = RegExp(RegExp.escape(give)).allMatches(bmp).toList();
      expect(given.length, taken, reason: 'each $take needs one $give');
      for (final g in given) {
        expect(g.start, greaterThan(read), reason: '$give after GetDIBits');
      }
    }
    expect(
      bmp.lastIndexOf('LocalFree('),
      greaterThan(lastUse),
      reason: 'the BITMAPINFO is written to the file before it is freed',
    );
    expect(
      RegExp(r'SelectObject\([^;]*hBMP').hasMatch(bmp),
      isFalse,
      reason:
          'a bitmap selected into a DC cannot be read by GetDIBits or deleted '
          "by the caller's DeleteObject",
    );

    final image = _codeOf(
      _body(plugin, 'if (method_call.method_name() == "image")'),
    );
    final made = image.indexOf('CreateHBitmapXRGB8888(');
    final deleted = image.indexOf('DeleteObject(dst_hbitmap)');
    expect(made, greaterThan(0));
    expect(deleted, greaterThan(image.indexOf('CreateBMPFile(')));
    final between = image.substring(made, deleted);
    expect(
      RegExp(r'SelectObject\(\w+, dst_hbitmap\)').allMatches(between).length,
      RegExp(r'SelectObject\(\w+, old_hbitmap\)').allMatches(between).length,
      reason: 'dst_hbitmap is selected back out before it is deleted',
    );
  });

  test('every Windows path read goes through the sized reader', () {
    final plugin = File(
      'packages/pasteboard/windows/pasteboard_plugin.cpp',
    ).readAsStringSync();
    // Upstream read each copied path into a MAX_PATH buffer given a byte
    // count; any DragQueryFile call with a buffer must be the reader's.
    expect(plugin, isNot(contains('TCHAR filename[MAX_PATH]')));
    expect(plugin, contains('pasteboard::ReadClipboardPath('));
    expect(
      RegExp(r'DragQueryFileW?\(').allMatches(plugin).length,
      2,
      reason: 'the count query and the one inside the reader',
    );
  });
}

/// The braces-balanced block that starts at [signature].
String _body(String source, String signature) {
  final start = source.indexOf(signature);
  if (start < 0) throw StateError('no $signature');
  final open = source.indexOf('{', start);
  var depth = 0;
  for (var i = open; i < source.length; i++) {
    if (source[i] == '{') depth++;
    if (source[i] == '}' && --depth == 0) return source.substring(open, i + 1);
  }
  throw StateError('unbalanced $signature');
}

/// [code] without its `//` comments, so a call named in a comment is no call.
String _codeOf(String code) =>
    code.split('\n').map((l) => l.replaceFirst(RegExp(r'//.*'), '')).join('\n');
