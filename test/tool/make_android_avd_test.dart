import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// PLAT-33 line 4: `make android-avd` looked for the SDK only in macOS's
/// default place and ran on when a tool was missing, so on Linux it created
/// nothing and still printed "Done" with exit 0; its fallback image was
/// arm64, which an x86_64 host can't run. It takes the SDK from ANDROID_HOME,
/// then ANDROID_SDK_ROOT, then the platform's default place, stops when a
/// tool is missing, and picks the image for the host's CPU. Run with a fake
/// HOME and a fake SDK whose tools only note their calls: nothing is
/// downloaded or created.
void main() {
  final skip = !Platform.isLinux && !Platform.isMacOS;
  late Directory root;
  late Directory home;
  late File log;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('make-avd-');
    home = await Directory('${root.path}/home').create();
    log = File('${root.path}/calls.log');
  });
  tearDown(() => root.delete(recursive: true));

  final machine = Process.runSync('uname', ['-m']).stdout.toString().trim();
  final abi = const {'arm64', 'aarch64'}.contains(machine)
      ? 'arm64-v8a'
      : 'x86_64';

  /// A fake SDK at [path] whose sdkmanager lists [installed] and whose tools
  /// note their calls.
  Future<String> fakeSdk(
    String path, {
    List<String> installed = const [],
  }) async {
    final bin = await Directory(
      '$path/cmdline-tools/latest/bin',
    ).create(recursive: true);
    for (final (tool, answer) in [
      (
        'sdkmanager',
        'if [ "\$1" = --list_installed ]; then printf "%s\\n" '
            '${installed.map((i) => "'  $i | 1 | Google APIs | x'").join(' ')}; '
            'exit 0; fi',
      ),
      ('avdmanager', ''),
    ]) {
      final file = File('${bin.path}/$tool');
      await file.writeAsString(
        '#!/bin/sh\n'
        'echo "$tool \$*" >> "${log.path}"\n'
        '$answer\n',
      );
      expect((await Process.run('chmod', ['+x', file.path])).exitCode, 0);
    }
    return path;
  }

  Future<ProcessResult> avd(Map<String, String> sdk) => Process.run(
    'make',
    ['-s', 'android-avd'],
    environment: {'PATH': '/usr/bin:/bin', 'HOME': home.path, ...sdk},
    includeParentEnvironment: false,
  );

  Future<List<String>> calls() async =>
      log.existsSync() ? log.readAsLines() : const <String>[];

  test('with no SDK it stops with what to do, and says no Done', () async {
    final result = await avd({});
    expect(result.exitCode, isNot(0));
    expect('${result.stdout}', isNot(contains('Done')));
    expect('${result.stderr}', contains('ANDROID_HOME'));
    expect(home.listSync(), isEmpty, reason: 'nothing made in HOME');
  }, skip: skip);

  for (final variable in ['ANDROID_HOME', 'ANDROID_SDK_ROOT']) {
    test('the SDK in $variable makes the emulator from an installed image '
        'for this CPU', () async {
      final sdk = await fakeSdk(
        '${root.path}/sdk',
        installed: [
          'system-images;android-36;google_apis;'
              '${abi == 'x86_64' ? 'arm64-v8a' : 'x86_64'}',
          'system-images;android-36;google_apis;$abi',
        ],
      );
      final result = await avd({variable: sdk});
      expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
      expect('${result.stdout}', contains('Done. Run: make android'));
      expect(await calls(), [
        'sdkmanager --list_installed',
        'avdmanager create avd -n buddy_pixel -k '
            'system-images;android-36;google_apis;$abi --device pixel --force',
      ]);
    }, skip: skip);
  }

  // PLAT-44 line 11: the target promises the latest installed image, but
  // took the first sdkmanager listed (android-34 before android-36).
  test('of several installed images it takes the newest for this CPU, '
      'by API level', () async {
    final other = abi == 'x86_64' ? 'arm64-v8a' : 'x86_64';
    final sdk = await fakeSdk(
      '${root.path}/sdk',
      installed: [
        'system-images;android-34;google_apis;$abi',
        'system-images;android-36;google_apis;$abi',
        'system-images;android-9;default;$abi',
        'system-images;android-37;google_apis;$other',
      ],
    );
    final result = await avd({'ANDROID_HOME': sdk});
    expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
    expect(await calls(), [
      'sdkmanager --list_installed',
      'avdmanager create avd -n buddy_pixel -k '
          'system-images;android-36;google_apis;$abi --device pixel --force',
    ]);
  }, skip: skip);

  test('with no image installed it fetches one for this CPU', () async {
    final sdk = await fakeSdk('${root.path}/sdk');
    final result = await avd({'ANDROID_HOME': sdk});
    expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
    expect(await calls(), [
      'sdkmanager --list_installed',
      'sdkmanager system-images;android-35;google_apis;$abi',
      'avdmanager create avd -n buddy_pixel -k '
          'system-images;android-35;google_apis;$abi --device pixel --force',
    ]);
  }, skip: skip);

  test(
    'with no variable set it looks in the platform\'s default place',
    () async {
      await fakeSdk(
        Platform.isMacOS
            ? '${home.path}/Library/Android/sdk'
            : '${home.path}/Android/Sdk',
        installed: ['system-images;android-36;google_apis;$abi'],
      );
      final result = await avd({});
      expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
      expect(await calls(), hasLength(2));
    },
    skip: skip,
  );
}
