import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'support/layer_rule_app.dart' as rule;
import 'support/layer_spacing_app.dart' as spacing;

/// The layer rule's harnesses give the app a folder of the test file's own
/// and remove it after the file's tests: layer_rule_app.dart's once left a
/// layer_rule_* folder in the system's temp folder for every file that used
/// it, each run.
void main() {
  final folders = <String>[];
  tearDownAll(() {
    expect(folders, hasLength(2));
    for (final folder in folders) {
      expect(Directory(folder).existsSync(), isFalse, reason: folder);
    }
  });

  for (final (name, setUpHarness) in [
    ('setUpLayerFonts', rule.setUpLayerFonts),
    ('setUpLayerApp', spacing.setUpLayerApp),
  ]) {
    group(name, () {
      setUpAll(setUpHarness);

      test("gives the app a temporary folder of the test's own", () async {
        final folder = await PathProviderPlatform.instance
            .getApplicationSupportPath();
        expect(Directory(folder!).existsSync(), isTrue);
        expect(p.isWithin(Directory.systemTemp.path, folder), isTrue);
        folders.add(folder);
      });
    });
  }
}
