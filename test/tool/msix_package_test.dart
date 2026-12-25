import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/release/pack_msix.dart';

/// PLAT-33 lines 1 and 6, the owner's PLAT-33.1 B (2026-11-27): Windows
/// ships as a Microsoft Store MSIX only, for now. The package declares
/// register_file_types.ps1's file types in its manifest (an MSIX runs no
/// install script), and is packed only from the `msstore` build: a package
/// of the `windows` build would ask the website for updates and offer its
/// download, against the owner's rule that Buddy asks only the source it was
/// installed from.
void main() {
  const manifestPath = 'windows/packaging/msix/AppxManifest.xml';

  group('the manifest', () {
    final manifest = File(manifestPath).readAsStringSync();

    /// The file types of the association named [name].
    List<String> types(String name) {
      final association = RegExp(
        '<uap3:FileTypeAssociation Name="$name"[^>]*>([\\s\\S]*?)'
        '</uap3:FileTypeAssociation>',
      ).firstMatch(manifest);
      expect(association, isNotNull, reason: name);
      return [
        for (final m in RegExp(
          r'<uap:FileType>([^<]+)</uap:FileType>',
        ).allMatches(association![1]!))
          m[1]!,
      ];
    }

    test('declares register_file_types.ps1\'s types, each opened with its '
        'path', () {
      final script = File('windows/register_file_types.ps1').readAsStringSync();
      Set<String> keys(String table) => {
        for (final m in RegExp(r"'(\.\w+)' = ").allMatches(
          RegExp(
            '\\\$$table = @\\{(.*?)\\}',
            dotAll: true,
          ).firstMatch(script)![1]!,
        ))
          m[1]!,
      };
      // Buddy's own kinds, each in an association of its own.
      expect(keys('types'), {'.bbk', '.bs'});
      expect(types('buddybackup'), ['.bbk']);
      expect(types('buddyshare'), ['.bs']);
      // The Open with entries.
      expect(types('buddyopenwith').toSet(), keys('openWith'));
      expect(keys('openWith'), {'.md', '.markdown', '.txt', '.json'});
      // Every association passes the path, quoted, as "%1" does.
      final associations = RegExp(
        r'<uap3:FileTypeAssociation [^>]*>',
      ).allMatches(manifest).toList();
      expect(associations, hasLength(3));
      for (final a in associations) {
        expect(a[0], contains('Parameters="&quot;%1&quot;"'));
      }
      // Nothing a packaged app can't keep: no default taken silently.
      expect(manifest, isNot(contains('AllowSilentDefaultTakeOver')));
    });

    test('is a full-trust x64 desktop app with the microphone', () {
      expect(manifest, contains('Executable="buddy.exe"'));
      expect(manifest, contains('EntryPoint="Windows.FullTrustApplication"'));
      expect(manifest, contains('<rescap:Capability Name="runFullTrust" />'));
      expect(manifest, contains('<DeviceCapability Name="microphone" />'));
      expect(manifest, contains('ProcessorArchitecture="x64"'));
      expect(manifest, contains('Name="Windows.Desktop"'));
    });

    test('leaves the identity, the display name and the version to the pack '
        'step', () {
      expect(
        {
          for (final m in RegExp(r'\{\{([A-Z_]+)\}\}').allMatches(manifest))
            m[1],
        },
        {
          'IDENTITY_NAME',
          'PUBLISHER',
          'VERSION',
          'PUBLISHER_DISPLAY_NAME',
          'DISPLAY_NAME',
        },
      );
    });

    // PLAT-35 line 1: Partner Center refuses a package whose
    // Properties/DisplayName is not one of the app names reserved for it,
    // so that name comes from Partner Center; the name Start shows is
    // Buddy's own.
    test('takes its Store name from the pack step and keeps Buddy in '
        'Start', () {
      final properties = RegExp(
        r'<Properties>([\s\S]*?)</Properties>',
      ).firstMatch(manifest)![1]!;
      expect(
        properties,
        contains('<DisplayName>{{DISPLAY_NAME}}</DisplayName>'),
      );
      expect(
        RegExp(
          r'<uap:VisualElements[^>]*\sDisplayName="([^"]*)"',
        ).firstMatch(manifest)?[1],
        'Buddy',
      );
    });

    test('names logos that exist, at the sizes the manifest needs', () {
      for (final entry in {
        'StoreLogo.png': 50,
        'Square44x44Logo.png': 44,
        'Square150x150Logo.png': 150,
      }.entries) {
        expect(manifest, contains('Assets\\${entry.key}'));
        final png = File(
          'windows/packaging/msix/Assets/${entry.key}',
        ).readAsBytesSync();
        // The PNG signature, then IHDR's width and height.
        expect(png.sublist(1, 4), ascii.encode('PNG'), reason: entry.key);
        final header = ByteData.sublistView(png, 16, 24);
        expect(
          [header.getUint32(0), header.getUint32(4)],
          [entry.value, entry.value],
          reason: entry.key,
        );
      }
      // make icons writes them from the same master as the other icons.
      final script = File('tool/gen_rounded_icons.py').readAsStringSync();
      expect(script, contains('"StoreLogo.png": 50'));
      expect(script, contains('"Square44x44Logo.png": 44'));
      expect(script, contains('"Square150x150Logo.png": 150'));
    });
  });

  test('the Settings guides list no Windows download from the website', () {
    final en = File(
      'website/content/en/settings/index.md',
    ).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    expect(
      en,
      contains(
        '- **A download from this website** (Android, Mac, or the Linux '
        '`.flatpak`) **or the apt repository**',
      ),
    );
    expect(
      File('website/content/zh/settings/index.md').readAsStringSync(),
      contains('**从本网站下载的版本**（Android、Mac 或 Linux 的 `.flatpak`）'),
    );
  });

  group('pack_msix.dart', () {
    late Directory root;
    late Directory vc;
    late File makeappx;
    late File calls;
    const identity = StoreIdentity(
      name: '12345asingingbird.Buddy',
      publisher: 'CN=00000000-0000-0000-0000-000000000000',
      publisherDisplayName: 'b&c <test>',
      displayName: 'Buddy & "Co" <test>',
    );

    setUp(() async {
      root = await Directory.systemTemp.createTemp('pack-msix-');
      // The repository's packaging files.
      final packaging = await Directory(
        '${root.path}/windows/packaging/msix/Assets',
      ).create(recursive: true);
      await File(manifestPath).copy('${root.path}/$manifestPath');
      for (final logo in Directory(
        'windows/packaging/msix/Assets',
      ).listSync().whereType<File>()) {
        await logo.copy('${packaging.path}/${logo.uri.pathSegments.last}');
      }
      // A Windows build.
      final release = await Directory(
        '${root.path}/build/windows/x64/runner/Release/data',
      ).create(recursive: true);
      await File('${release.parent.path}/buddy.exe').writeAsString('exe');
      await File('${release.path}/app.so').writeAsString('aot');
      vc = await Directory('${root.path}/vc').create();
      for (final dll in vcRuntimeDlls) {
        await File('${vc.path}/$dll').writeAsString(dll);
      }
      // A makeappx that notes its arguments and writes the package.
      calls = File('${root.path}/makeappx.log');
      makeappx = File('${root.path}/makeappx');
      await makeappx.writeAsString(
        '#!/bin/sh\n'
        'printf "%s\\n" "\$@" > "${calls.path}"\n'
        'while [ \$# -gt 0 ]; do\n'
        '  if [ "\$1" = /p ]; then echo msix > "\$2"; fi\n'
        '  shift\n'
        'done\n',
      );
      expect((await Process.run('chmod', ['+x', makeappx.path])).exitCode, 0);
    });
    tearDown(() => root.delete(recursive: true));

    /// The generated_config.cmake `flutter build windows` writes, for a
    /// build of [version] with [defines] (each base64, as Flutter writes
    /// them).
    Future<void> build({
      String version = '1.4.0+42',
      bool obfuscated = true,
      Map<String, String> defines = const {},
    }) async {
      final all = {
        'FLUTTER_BUILD_NAME': version.split('+').first,
        'DIST_CHANNEL': 'msstore',
        'MS_STORE_PRODUCT_ID': '9NBLGGH4NNS1',
        ...defines,
      }..removeWhere((_, v) => v == '<unset>');
      final encoded = [
        for (final e in all.entries)
          base64.encode(utf8.encode('${e.key}=${e.value}')),
      ].join(',');
      final config = File(
        '${root.path}/windows/flutter/ephemeral/generated_config.cmake',
      );
      await config.parent.create(recursive: true);
      await config.writeAsString(
        '# Generated code do not commit.\n'
        'set(FLUTTER_VERSION "$version" PARENT_SCOPE)\n'
        'list(APPEND FLUTTER_TOOL_ENVIRONMENT\n'
        '  "DART_DEFINES=$encoded"\n'
        '  "DART_OBFUSCATION=$obfuscated"\n'
        ')\n',
      );
    }

    Future<File> pack({String version = '1.4.0', String? vcRuntime}) =>
        packMsix(
          root: root,
          version: version,
          identity: identity,
          vcRuntime: vcRuntime ?? vc.path,
          makeappx: makeappx.path,
        );

    Directory layout() => Directory('${root.path}/build/windows/msix/layout');

    test('packs the msstore build with the runtime, the logos and the '
        'filled manifest', () async {
      await build();
      final package = await pack();
      expect(package.path, '${root.path}/build/windows/msix/Buddy-1.4.0.msix');
      expect(package.existsSync(), isTrue);
      expect(await calls.readAsLines(), [
        'pack',
        '/o',
        '/d',
        layout().path,
        '/p',
        package.path,
      ]);
      for (final path in [
        'buddy.exe',
        'data/app.so',
        ...vcRuntimeDlls,
        'Assets/StoreLogo.png',
        'Assets/Square44x44Logo.png',
        'Assets/Square150x150Logo.png',
      ]) {
        expect(
          File('${layout().path}/$path').existsSync(),
          isTrue,
          reason: path,
        );
      }
      final manifest = File(
        '${layout().path}/AppxManifest.xml',
      ).readAsStringSync();
      expect(manifest, contains('Name="12345asingingbird.Buddy"'));
      expect(
        manifest,
        contains('Publisher="CN=00000000-0000-0000-0000-000000000000"'),
      );
      expect(manifest, contains('Version="1.4.0.0"'));
      expect(
        manifest,
        contains(
          '<PublisherDisplayName>b&amp;c &lt;test&gt;</PublisherDisplayName>',
        ),
      );
      // The Store name reserved in Partner Center, and Buddy in Start
      // (PLAT-35 line 1).
      expect(
        RegExp(
          r'<Properties>[\s\S]*?<DisplayName>([^<]*)</DisplayName>',
        ).firstMatch(manifest)?[1],
        'Buddy &amp; &quot;Co&quot; &lt;test&gt;',
      );
      expect(
        RegExp(
          r'<uap:VisualElements[^>]*\sDisplayName="([^"]*)"',
        ).firstMatch(manifest)?[1],
        'Buddy',
      );
      expect(manifest, isNot(contains('{{')));
    });

    test('a second pack starts from a fresh layout', () async {
      await build();
      await pack();
      await File('${layout().path}/stale.dll').writeAsString('old');
      await pack();
      expect(File('${layout().path}/stale.dll').existsSync(), isFalse);
    });

    for (final (name, change, message) in [
      (
        'the windows build',
        {'DIST_CHANNEL': 'windows'},
        'never made from the `windows` build',
      ),
      ('a build with no channel', {'DIST_CHANNEL': '<unset>'}, 'msstore'),
      (
        'a build with no product id',
        {'MS_STORE_PRODUCT_ID': '<unset>'},
        'MS_STORE_PRODUCT_ID',
      ),
      (
        'a build with a malformed product id',
        {'MS_STORE_PRODUCT_ID': '9NBLGGH4'},
        'MS_STORE_PRODUCT_ID',
      ),
      ('a build with an empty Help', {'HELP_URL': ''}, 'HELP_URL'),
      (
        'a build with an empty support address',
        {'SUPPORT_EMAIL': ''},
        'SUPPORT_EMAIL',
      ),
      (
        'a build with an empty policy',
        {'PRIVACY_POLICY_URL': ''},
        'PRIVACY_POLICY_URL',
      ),
    ]) {
      test('never packs $name', () async {
        await build(defines: change);
        await expectLater(
          pack(),
          throwsA(
            isA<MsixPackError>().having(
              (e) => e.message,
              'message',
              contains(message),
            ),
          ),
        );
        expect(calls.existsSync(), isFalse);
        expect(layout().existsSync(), isFalse);
      });
    }

    test('never packs a build that isn\'t obfuscated', () async {
      await build(obfuscated: false);
      await expectLater(pack(), throwsA(isA<MsixPackError>()));
      expect(calls.existsSync(), isFalse);
    });

    test('never packs a build of another version', () async {
      await build(version: '1.3.9+41');
      await expectLater(
        pack(),
        throwsA(
          isA<MsixPackError>().having(
            (e) => e.message,
            'message',
            contains('isn\'t version 1.4.0'),
          ),
        ),
      );
      expect(calls.existsSync(), isFalse);
    });

    test('takes only a three-part build name', () async {
      await build(version: '1.4+42');
      for (final version in ['1.4', '1.4.0.0', 'v1.4.0', '1.70000.0']) {
        await expectLater(
          pack(version: version),
          throwsA(isA<MsixPackError>()),
          reason: version,
        );
      }
      expect(calls.existsSync(), isFalse);
    });

    test('needs the Visual C++ runtime beside the build', () async {
      await build();
      await File('${vc.path}/vcruntime140_1.dll').delete();
      await expectLater(
        pack(),
        throwsA(
          isA<MsixPackError>().having(
            (e) => e.message,
            'message',
            contains('vcruntime140_1.dll'),
          ),
        ),
      );
      expect(calls.existsSync(), isFalse);
    });

    // PLAT-44 line 18: the check reads the last `flutter build windows`'s
    // config, so a `--release=<dir>` option let another folder (the CI's
    // `windows` build) be packed past it, a Store package that asks the
    // website for updates. The tool packs only the folder that build makes.
    test('takes no other folder to pack', () async {
      final elsewhere = await Directory('${root.path}/windows-build').create();
      final run = await Process.run('dart', [
        'run',
        'tool/release/pack_msix.dart',
        '--version=1.4.0',
        '--release=${elsewhere.path}',
        '--vc-runtime=${vc.path}',
        '--makeappx=${makeappx.path}',
      ]);
      expect(run.exitCode, 2, reason: '${run.stdout}${run.stderr}');
      expect('${run.stderr}', startsWith('usage: pack_msix.dart'));
      expect('${run.stderr}', isNot(contains('--release')));
      expect(calls.existsSync(), isFalse);
    });

    test('says so when makeappx fails', () async {
      await build();
      await makeappx.writeAsString('#!/bin/sh\necho bad manifest\nexit 1\n');
      await expectLater(
        pack(),
        throwsA(
          isA<MsixPackError>().having(
            (e) => e.message,
            'message',
            contains('bad manifest'),
          ),
        ),
      );
    });

    test('fills every value in double braces, or refuses', () {
      expect(
        fillManifest(
          'V="{{VERSION}}" N="{{IDENTITY_NAME}}"',
          version: '1.4.0.0',
          identity: identity,
        ),
        'V="1.4.0.0" N="12345asingingbird.Buddy"',
      );
      for (final template in ['{{SIGNER}}', '<!-- {{...}} -->']) {
        expect(
          () => fillManifest(template, version: '1.4.0.0', identity: identity),
          throwsA(isA<MsixPackError>()),
          reason: template,
        );
      }
    });

    test('reads the Partner Center identity from the environment', () {
      const env = {
        'MS_STORE_IDENTITY_NAME': '12345asingingbird.Buddy',
        'MS_STORE_PUBLISHER': 'CN=X',
        'MS_STORE_PUBLISHER_DISPLAY_NAME': 'asingingbird',
        'MS_STORE_DISPLAY_NAME': 'Buddy',
      };
      final read = StoreIdentity.fromEnvironment(env);
      expect(
        [
          read.name,
          read.publisher,
          read.publisherDisplayName,
          read.displayName,
        ],
        ['12345asingingbird.Buddy', 'CN=X', 'asingingbird', 'Buddy'],
      );
      for (final key in env.keys) {
        expect(
          () => StoreIdentity.fromEnvironment({...env, key: ' '}),
          throwsA(
            isA<MsixPackError>().having(
              (e) => e.message,
              'message',
              contains('$key is not set'),
            ),
          ),
        );
      }
    });
  }, skip: !Platform.isLinux && !Platform.isMacOS);
}
