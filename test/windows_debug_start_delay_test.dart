import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The Windows runner's start delay (owner, 2026-11-30, DELAYED-START A):
/// with BUDDY_START_DELAY_MS set, a Debug runner waits before the window is
/// created and again before Dart starts, so the device check "files opened
/// before Buddy is ready" (DC-110) can pile up second launches. It must not
/// exist in a Release runner. C++ cannot be run here, so this reads the
/// sources: the helper file is wholly inside `#ifdef _DEBUG`, and so is every
/// include and call of it.
void main() {
  final runner = Directory('windows/runner');
  final header = File('windows/runner/debug_start_delay.h');

  /// The lines of [source] that are inside an `#ifdef _DEBUG` block.
  List<String> inDebug(String source) {
    final inside = <String>[];
    var depth = 0;
    var debugDepth = 0;
    for (final line in source.split('\n')) {
      final t = line.trim();
      if (t.startsWith('#if')) {
        depth++;
        if (t == '#ifdef _DEBUG') debugDepth = depth;
      } else if (t.startsWith('#endif')) {
        if (depth == debugDepth) debugDepth = 0;
        depth--;
      } else if (debugDepth != 0) {
        inside.add(line);
      }
    }
    return inside;
  }

  test('every mention of the delay is inside #ifdef _DEBUG', () {
    var mentions = 0;
    for (final file in runner.listSync().whereType<File>()) {
      if (file.path.endsWith('debug_start_delay.h')) continue;
      final source = file.readAsStringSync();
      final guarded = inDebug(source).join('\n');
      for (final line in source.split('\n')) {
        if (line.contains('SleepForDebugStartDelay') ||
            line.contains('debug_start_delay.h') ||
            line.contains('BUDDY_START_DELAY_MS')) {
          mentions++;
          expect(
            guarded.contains(line),
            isTrue,
            reason: '${file.path} has "${line.trim()}" outside #ifdef _DEBUG',
          );
        }
      }
    }
    expect(mentions, 4, reason: 'two includes and two calls');
  });

  test('the helper file is wholly inside #ifdef _DEBUG', () {
    final source = header.readAsStringSync();
    final guarded = inDebug(source).join('\n');
    expect(guarded, contains('BUDDY_START_DELAY_MS'));
    expect(guarded, contains('Sleep('));
    expect(source.indexOf('#ifdef _DEBUG'), lessThan(source.indexOf('Sleep(')));
    // Nothing but the include guard and comments outside the block.
    final outside = source
        .replaceAll(guarded, '')
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty && !l.startsWith('//'))
        .toList();
    expect(outside, [
      '#ifndef RUNNER_DEBUG_START_DELAY_H_',
      '#define RUNNER_DEBUG_START_DELAY_H_',
      '#ifdef _DEBUG',
      '#endif  // _DEBUG',
      '#endif  // RUNNER_DEBUG_START_DELAY_H_',
    ]);
  });

  test('the delay sits before the window and before Dart starts', () {
    final main = File('windows/runner/main.cpp').readAsStringSync();
    expect(
      main.indexOf('SleepForDebugStartDelay'),
      lessThan(main.indexOf('FlutterWindow window(project)')),
    );
    final window = File('windows/runner/flutter_window.cpp').readAsStringSync();
    expect(
      window.indexOf('SleepForDebugStartDelay'),
      lessThan(window.indexOf('make_unique<flutter::FlutterViewController>')),
    );
  });
}
