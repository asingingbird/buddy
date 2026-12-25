import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Buddy share files (owner, 2026-11-21): `.bs`, the file Share makes of an
/// agent, a skill or an MCP server, is Buddy's own type on Android, iOS,
/// macOS, Windows and Linux, so another app opens it in Buddy; Buddy's
/// earlier names for these files are registered nowhere (it was never
/// released with them). These read the registrations; each platform still
/// needs a check on a device (Files, Finder, Explorer, a file manager, a mail
/// or chat app).
void main() {
  test('no platform registers Buddy\'s earlier file names', () {
    for (final path in [
      'android/app/src/main/kotlin/io/github/asingingbird/buddy/IncomingFileType.kt',
      'ios/Runner/Info.plist',
      'ios/Runner/SceneDelegate.swift',
      'macos/Runner/Info.plist',
      'windows/register_file_types.ps1',
      'tool/platform/check_windows_file_types.ps1',
      'linux/runner/resources/io.github.asingingbird.buddy.xml',
      'linux/runner/resources/io.github.asingingbird.buddy.desktop',
    ]) {
      final text = File(path).readAsStringSync().toLowerCase();
      for (final old in [
        'buddyagent',
        'buddyskill',
        'buddymcp',
        'io.github.asingingbird.buddy.agent',
        'io.github.asingingbird.buddy.skill',
        'io.github.asingingbird.buddy.mcpserver',
        'x-buddy-agent',
        'x-buddy-skill',
        'x-buddy-mcpserver',
      ]) {
        expect(text, isNot(contains(old)), reason: '$path: $old');
      }
    }
  });

  // Buddy share files (owner, 2026-11-21): `.bs`, an agent's, a skill's or a
  // server's, opens in Buddy everywhere, as Buddy's own type.
  test('.bs is Buddy\'s on every platform', () {
    final kotlin = File(
      'android/app/src/main/kotlin/io/github/asingingbird/buddy/IncomingFileType.kt',
    ).readAsStringSync();
    expect(
      RegExp(
        r'private val buddyExtensions = setOf\(([^)]*)\)',
      ).firstMatch(kotlin)![1],
      contains('"bs"'),
    );
    for (final path in ['ios/Runner/Info.plist', 'macos/Runner/Info.plist']) {
      final plist = File(path).readAsStringSync();
      final exported = plist.substring(
        plist.indexOf('<key>UTExportedTypeDeclarations</key>'),
        plist.indexOf('<key>UTImportedTypeDeclarations</key>'),
      );
      final at = exported.indexOf(
        '<string>io.github.asingingbird.buddy.share</string>',
      );
      expect(at, isNonNegative, reason: path);
      final next = exported.indexOf('UTTypeIdentifier', at);
      expect(
        exported.substring(at, next < 0 ? exported.length : next),
        allOf(
          contains('<string>public.json</string>'),
          contains('<string>bs</string>'),
        ),
        reason: path,
      );
      final owner = RegExp(
        r'<key>LSHandlerRank</key>\s*<string>Owner</string>\s*'
        r'<key>LSItemContentTypes</key>\s*<array>(.*?)</array>',
        dotAll: true,
      ).firstMatch(plist)![1]!;
      expect(
        owner,
        contains('<string>io.github.asingingbird.buddy.share</string>'),
        reason: path,
      );
    }
    final swift = File('ios/Runner/SceneDelegate.swift').readAsStringSync();
    expect(
      RegExp(r'let kept = \[([^\]]*)\]').firstMatch(swift)![1],
      contains('"bs"'),
    );
    final windows = File('windows/register_file_types.ps1').readAsStringSync();
    expect(
      RegExp(r'\$types = @\{(.*?)\}', dotAll: true).firstMatch(windows)![1],
      contains("'.bs' = 'io.github.asingingbird.buddy.share'"),
    );
    expect(
      File('tool/platform/check_windows_file_types.ps1').readAsStringSync(),
      contains("@('.bs', 'share')"),
    );
    final mime = File(
      'linux/runner/resources/io.github.asingingbird.buddy.xml',
    ).readAsStringSync();
    final type = RegExp(
      r'<mime-type type="application/x-buddy-share">(.*?)</mime-type>',
      dotAll: true,
    ).firstMatch(mime);
    expect(
      type?[1],
      allOf(
        contains('<glob pattern="*.bs"/>'),
        contains('<sub-class-of type="application/json"/>'),
      ),
    );
    expect(
      RegExp(r'^MimeType=(.*)$', multiLine: true).firstMatch(
        File(
          'linux/runner/resources/io.github.asingingbird.buddy.desktop',
        ).readAsStringSync(),
      )![1],
      contains('application/x-buddy-share;'),
    );
  });
}
