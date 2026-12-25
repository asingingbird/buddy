import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('iOS deletes the destination after every failed incoming copy', () {
    final source = File('ios/Runner/SceneDelegate.swift').readAsStringSync();
    expect(source, contains('IncomingFileCopy.copy(url, into: tmpDir).path'));
    expect(source, contains('guard input.streamStatus == .open'));
    expect(source, contains('guard output.streamStatus == .open'));
    // Cleanup lives in the coordinated helper, not SceneDelegate's catch.
    // It remains armed through stream failures and errors after the accessor,
    // and removes a named copy's own folder with it.
    expect(source, contains('let created = folder ?? destination'));
    final cleanup = RegExp(
      r'var succeeded = false;?\s*(?://[^\n]*\n\s*)?defer \{\s*if !succeeded \{\s*try\? FileManager\.default\.removeItem\(at: created\)\s*\}\s*\}',
    ).firstMatch(source);
    expect(cleanup, isNotNull);
    final coordination = source.indexOf('coordinator.coordinate(');
    final copyFailure = source.indexOf('if let error = copyError');
    final copiedGuard = source.indexOf('guard copied else');
    final success = source.indexOf('succeeded = true');
    final returned = source.indexOf('return destination');
    expect(cleanup!.end, lessThan(coordination));
    expect(coordination, lessThan(copyFailure));
    expect(copyFailure, lessThan(copiedGuard));
    expect(copiedGuard, lessThan(success));
    expect(success, lessThan(returned));
  });

  // Android's cleanup runs in the JVM test aCopyThatFailsHalfwayLeavesNothing
  // (android/app/src/test/kotlin/io/github/asingingbird/buddy/IncomingFileTypeTest.kt).

  // PLAT-44 line 3: several files opened in Buddy at once while it isn't
  // running (AirDrop, Files) arrive together in the scene's connection
  // options. A cold start took only the first of that unordered set and
  // dropped the others without a word, while a running Buddy took each; and
  // of the refused files before Dart's first pull only the last was told.
  // Swift can't run here, so this reads SceneDelegate.swift.
  test('iOS opens every file of a cold start, and tells every early '
      'refusal', () {
    final source = File('ios/Runner/SceneDelegate.swift').readAsStringSync();
    final connect = source.substring(
      source.indexOf('willConnectTo session'),
      source.indexOf('openURLContexts'),
    );
    expect(connect, isNot(contains('urlContexts.first')));
    expect(
      connect,
      contains(
        'let files = connectionOptions.urlContexts.map(\\.url)'
        '.filter(\\.isFileURL)',
      ),
    );
    expect(
      connect.replaceAll(RegExp(r'\s+'), ' '),
      contains(
        r'for url in files.sorted(by: { $0.lastPathComponent < '
        r'$1.lastPathComponent }) { enqueue(url) }',
      ),
    );
    expect(source, contains('private var noticesBeforeDart = [DartMessage]()'));
    expect(source, contains('noticesBeforeDart.append(message)'));
    expect(source, contains('for notice in notices {'));
    expect(source, isNot(contains('noticeBeforeDart')));
  });
}
