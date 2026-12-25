import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// APP-21 line 1: APP-10's decision (owner, 2026-10-28) is a 360×480 minimum
/// for Buddy's own area, as the Windows runner applies it (client size,
/// `win32_window.cpp`). AppKit's `minSize` is the window frame's minimum,
/// title bar included, so on a Mac the content shrank to about 360×452
/// points; `contentMinSize` is the content's. The runner can't be run here,
/// so the test reads it, as the other macOS runner tests do.
void main() {
  test('APP-21.1 the macOS window keeps 360×480 points of content, not of '
      'frame', () {
    final swift = File(
      'macos/Runner/MainFlutterWindow.swift',
    ).readAsStringSync();
    expect(
      swift,
      contains('self.contentMinSize = NSSize(width: 360, height: 480)'),
    );
    expect(
      RegExp(r'(?<![A-Za-z])minSize\s*=').hasMatch(swift),
      isFalse,
      reason: 'a frame minimum counts the title bar',
    );
  });
}
