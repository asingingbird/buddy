import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// `make icons` runs flutter_launcher_icons, which sets every ASSETCATALOG
/// setting of the iOS project's Debug and Release to the icon's name, the
/// YES/NO ASSETCATALOG_COMPILER_GENERATE_SWIFT_ASSET_SYMBOL_EXTENSIONS
/// included: "= AppIcon" stood in both since the first icons (2026-06).
void main() {
  for (final platform in ['ios', 'macos']) {
    test('$platform: generating Swift asset symbols is YES or NO', () {
      final project = File(
        '$platform/Runner.xcodeproj/project.pbxproj',
      ).readAsStringSync();
      final values = RegExp(
        r'ASSETCATALOG_COMPILER_GENERATE_SWIFT_ASSET_SYMBOL_EXTENSIONS = (\w+);',
      ).allMatches(project).map((match) => match.group(1)).toList();
      expect(values, isNotEmpty);
      expect(values, everyElement(anyOf('YES', 'NO')));
    });
  }
}
