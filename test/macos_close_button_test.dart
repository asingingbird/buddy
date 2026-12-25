import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Device check 967 (2026-11-28, UNC-114 and UNC-198): on macOS 27 the red
/// close button closed Buddy's window without asking, although a reply was
/// streaming, and left Buddy running with no window: AppKit's terminate after
/// the last window asked Dart, which opened "Quit Buddy?" in the closed window
/// and refused every later quit while that question stayed open. The button
/// never sent `performClose(_:)`, which the window overrode to ask (on the
/// recovery screen it quit as fast as ⌘Q, 7.67 s against 7.73 s, one two-second
/// ask instead of two, device check 954). AppKit asks the window delegate's
/// `windowShouldClose(_:)` for every user close, the button included, as
/// Flutter's own windows rely on (FlutterWindowController.mm). The runner
/// can't be run here, so the test reads it, as the other macOS runner tests
/// do; the Dart side of the same exchange is in quit_while_busy_test.dart.
void main() {
  // The code only: a commented-out line does not count.
  final swift = File(
    'macos/Runner/MainFlutterWindow.swift',
  ).readAsStringSync().replaceAll(RegExp('//.*'), '');

  /// The body of the first `func <name>(` in [source], braces balanced.
  String body(String source, String name) {
    final start = source.indexOf(RegExp('func $name\\('));
    expect(start, isNot(-1), reason: '$name is missing');
    final open = source.indexOf('{', start);
    var depth = 0;
    for (var i = open; i < source.length; i++) {
      if (source[i] == '{') depth++;
      if (source[i] == '}' && --depth == 0) {
        return source.substring(open + 1, i);
      }
    }
    fail('$name never closes');
  }

  test('967 the window has a delegate from awakeFromNib, which the window '
      'keeps', () {
    final awake = body(swift, 'awakeFromNib');
    final assigned = RegExp(
      r'self\.delegate\s*=\s*(\w+)',
    ).firstMatch(awake)?.group(1);
    expect(assigned, isNotNull, reason: 'the close button asks the delegate');
    // NSWindow.delegate is weak: a delegate made inline would be gone at once.
    expect(
      swift,
      matches(RegExp('private let $assigned = \\w+\\(\\)')),
      reason: 'the window holds its delegate',
    );
  });

  test('967 the delegate asks Dart before any user close and quits once the '
      'window closes', () {
    final type = RegExp(
      r'class (\w+): NSObject, NSWindowDelegate',
    ).firstMatch(swift)?.group(1);
    expect(type, isNotNull);
    expect(swift, contains('= $type()'));

    final shouldClose = body(swift, 'windowShouldClose');
    expect(
      swift,
      contains('func windowShouldClose(_ sender: NSWindow) -> Bool'),
    );
    final ask = RegExp(r'\.(\w+)\(\)').firstMatch(shouldClose)!.group(1)!;
    final asking = body(swift, ask);
    // It answers false until Dart has allowed the close, which it asks for.
    expect(asking, contains('askToClose()'));
    expect(asking, contains('return false'));
    expect(body(swift, 'askToClose'), contains('askCanShutdown'));
    expect(body(swift, 'performClose'), contains('askToClose()'));

    // Closing the only window is the quit, already asked about: it ends the
    // process itself, without AppKit's terminate asking again (UNC-114) and
    // whether or not the app delegate's last-window terminate runs.
    final willClose = body(swift, 'windowWillClose');
    expect(
      swift,
      contains('func windowWillClose(_ notification: Notification)'),
    );
    final quit = RegExp(r'\.(\w+)\(\)').firstMatch(willClose)!.group(1)!;
    expect(
      body(swift, quit).replaceAll(RegExp(r'\s+'), ' '),
      contains('performOrderlyShutdown { _exit(0) }'),
    );
  });
}
