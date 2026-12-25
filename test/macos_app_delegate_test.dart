import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// PLAT-36 (fe6227ab, 2026-11-30): on a Mac, Buddy took no file from Finder,
/// Open With or the Dock icon, and the menu's Settings…, the App Store
/// storefront and the system font list all went unanswered. Two mistakes in
/// AppDelegate.swift:
/// - FlutterAppDelegate implements only applicationWillFinishLaunching(_:),
///   so `super.applicationDidFinishLaunching(_:)` raised an
///   unrecognized-selector exception that AppKit swallowed, before any channel
///   was made.
/// - FlutterAppDelegate implements application(_:open:), so AppKit never
///   called the application(_:openFiles:) override that took the files.
///
/// The runner can't be run here, so the test reads it, as the other macOS
/// runner tests do; the Dart ends are incoming_file_service.dart, shell.dart,
/// app_store_storefront.dart and system_fonts.dart.
void main() {
  // The code only: a commented-out line does not count.
  final swift = File(
    'macos/Runner/AppDelegate.swift',
  ).readAsStringSync().replaceAll(RegExp('//.*'), '');

  /// The body of the first function in [source] whose signature matches
  /// [signature], braces balanced.
  String body(String source, Pattern signature) {
    final start = source.indexOf(signature);
    expect(start, isNot(-1), reason: '$signature is missing');
    final open = source.indexOf('{', start);
    var depth = 0;
    for (var i = open; i < source.length; i++) {
      if (source[i] == '{') depth++;
      if (source[i] == '}' && --depth == 0) {
        return source.substring(open + 1, i);
      }
    }
    fail('$signature never closes');
  }

  String flat(String s) => s.replaceAll(RegExp(r'\s+'), ' ');

  test('PLAT-36 launching never calls the super method FlutterAppDelegate '
      'lacks', () {
    expect(swift, isNot(contains('super.applicationDidFinishLaunching')));
  });

  test('PLAT-36 launching makes the four channels Dart listens on', () {
    final launch = flat(
      body(
        swift,
        'override func applicationDidFinishLaunching(_ notification: '
        'Notification)',
      ),
    );
    for (final name in const [
      'incoming_file',
      'app/menu',
      'buddy/app_store_storefront',
      'buddy/system_fonts',
    ]) {
      expect(launch, contains('FlutterMethodChannel(name: "$name"'));
    }
    // macOS answers the single-file pull (incoming_file_service.dart's
    // _pullPending on a non-desktop-inbox platform).
    expect(launch, contains('call.method == "getPendingFile"'));
  });

  test('PLAT-36 files from Finder arrive through application(_:open:), '
      'other URLs go on to Flutter', () {
    final open = flat(
      body(
        swift,
        'override func application(_ application: NSApplication, open urls: '
        '[URL])',
      ),
    );
    expect(open, contains('for url in urls where url.isFileURL'));
    expect(
      open,
      contains('inboxChannel?.invokeMethod("openFile", arguments: url.path)'),
    );
    expect(open, contains('pendingFiles.append(url.path)'));
    expect(open, contains('urls.filter { !\$0.isFileURL }'));
    expect(open, contains('super.application(application, open: others)'));
  });

  test('PLAT-36 no openFiles override, which AppKit never calls', () {
    expect(swift, isNot(contains('openFiles')));
    expect(swift, isNot(contains('openFile filename')));
  });
}
