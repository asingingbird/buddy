import 'dart:io';

import 'package:buddy/services/convert/currency_metadata.dart';
import 'package:buddy/ui/widgets/file_drop_target.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yaml/yaml.dart';

void main() {
  test(
    'currency snapshot records the issuer rather than first usage territory',
    () {
      const expected = {
        'INR': '🇮🇳',
        'NOK': '🇳🇴',
        'NZD': '🇳🇿',
        'USD': '🇺🇸',
        'ZAR': '🇿🇦',
      };
      for (final entry in expected.entries) {
        expect(currencyMetadata[entry.key]![4], entry.value, reason: entry.key);
      }
    },
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      'shared file ingress keeps the picker without a drop zone on $platform',
      (tester) async {
        var received = false;
        await tester.pumpWidget(
          MaterialApp(
            home: FileDropTarget(
              hint: 'Drop files',
              highlighted: true,
              onFiles: (_) async {
                received = true;
              },
              onError: (error, stack) => fail('$error'),
              child: const Text('Choose image'),
            ),
          ),
        );
        expect(find.byType(DropTarget), findsNothing);
        expect(find.text('Choose image'), findsOneWidget);
        expect(find.text('Drop files'), findsNothing);
        expect(received, isFalse);
      },
      variant: TargetPlatformVariant.only(platform),
    );
  }

  test("no phone build registers the vendored plugin's drag listener", () {
    // Android's listener accepted every drag that no drop zone could take.
    final plugin =
        loadYaml(File('packages/desktop_drop/pubspec.yaml').readAsStringSync())
            as YamlMap;
    final platforms = plugin['flutter']['plugin']['platforms'] as YamlMap;
    expect(platforms.keys, isNot(contains('android')));
    expect(platforms.keys, isNot(contains('ios')));
  });
}
