import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('macOS entitlements use the configured application identifier', () {
    final config = File(
      'macos/Runner/Configs/AppInfo.xcconfig',
    ).readAsStringSync();
    expect(config, contains('PRODUCT_NAME = Buddy'));
    expect(
      config,
      contains('PRODUCT_BUNDLE_IDENTIFIER = io.github.asingingbird.Buddy'),
    );
    for (final mode in ['DebugProfile', 'Release']) {
      final entitlements = File(
        'macos/Runner/$mode.entitlements',
      ).readAsStringSync();
      expect(
        entitlements,
        contains(
          '<string>\$(AppIdentifierPrefix)\$(PRODUCT_BUNDLE_IDENTIFIER)</string>',
        ),
      );
    }
  });

  test('all macOS test configurations launch the capitalized product', () {
    final project = File(
      'macos/Runner.xcodeproj/project.pbxproj',
    ).readAsStringSync();
    final hosts = RegExp(
      r'TEST_HOST = "([^"]+)";',
    ).allMatches(project).map((match) => match.group(1)!).toList();
    expect(hosts, hasLength(3));
    expect(
      hosts,
      everyElement(
        '\$(BUILT_PRODUCTS_DIR)/Buddy.app/\$(BUNDLE_EXECUTABLE_FOLDER_PATH)/Buddy',
      ),
    );
    expect(
      RegExp(
        r'PRODUCT_BUNDLE_IDENTIFIER = io\.github\.asingingbird\.Buddy\.RunnerTests;',
      ).allMatches(project),
      hasLength(3),
    );
  });

  test('macOS launcher uses the product name without renaming Linux', () {
    final makefile = File('Makefile').readAsStringSync();
    expect(
      makefile,
      contains('APP=build/macos/Build/Products/Debug/Buddy.app;'),
    );
    expect(makefile, contains('BIN="\$\$APP/Contents/MacOS/Buddy";'));
    expect(makefile, contains('pkill -x Buddy'));
    expect(makefile, contains('pgrep -x Buddy'));
    expect(
      File('linux/CMakeLists.txt').readAsStringSync(),
      contains('set(BINARY_NAME "buddy")'),
    );
  });
}
