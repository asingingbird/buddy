// Buddy's own words in a model button are drawn whole, as a top-bar title
// is (CALL-36.2): smaller where the bar leaves them too little room, never
// scrolled to their end, which a model's name is (XC-48, UNC-226). Found
// 2026-12-01 by a page writer: on a 320 px phone with system text at 200%,
// Lookup's top bar read "ctionary only", the start of "Dictionary only"
// cut off.
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/ui/widgets/tool_app_bar_title.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/layer_rule_app.dart';

const _small = LayerWindow(
  '320x640',
  Size(320, 640),
  TargetPlatform.android,
  24,
  16,
);

/// The model button's drawn pill, and its label as drawn in the window.
(Rect, Rect) _pillAndLabel(WidgetTester tester, String label) {
  final bar = find.byType(ToolModelTitle);
  final pill = tester.getRect(
    find.descendant(of: bar, matching: find.byType(Material)).first,
  );
  return (
    pill,
    tester.getRect(find.descendant(of: bar, matching: find.text(label))),
  );
}

void main() {
  setUpAll(setUpLayerFonts);

  for (final (language, label) in [('en', 'Dictionary only'), ('zh', '仅词典')]) {
    testWidgets("Lookup's $label is whole on a 320 px phone at OS text x2 "
        '($language)', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final app = await pumpLayerApp(
        tester,
        _small,
        seed: (c) =>
            c.read(settingsRepoProvider).setString('ui.language', language),
      );
      await app.go(tester, '/tools/dictionary');
      final (pill, drawn) = _pillAndLabel(tester, label);
      // Inside the pill, its 8 px sides, from its first letter to its last.
      expect(drawn.left, greaterThanOrEqualTo(pill.left + 8 - 0.5));
      expect(drawn.right, lessThanOrEqualTo(pill.right - 8 + 0.5));
      expect(
        find.descendant(
          of: find.byType(ToolModelTitle),
          matching: find.byType(Scrollable),
        ),
        findsNothing,
        reason: 'drawn whole, not scrolled to its end',
      );
      await app.dispose(tester);
    });
  }

  testWidgets("a model's long name still shows its end, scrolled (XC-48)", (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    const name = 'A model with a very long display name';
    final app = await pumpLayerApp(
      tester,
      _small,
      seed: (c) async {
        await c
            .read(providerRepoProvider)
            .upsertModel(
              const ent.Model(
                id: 'm3',
                providerId: 'p1',
                apiName: 'long-model',
                displayName: name,
                caps: ent.ModelCapabilities(),
                tagIds: [],
              ),
            );
        await c
            .read(settingsRepoProvider)
            .setString('dictionary.model', 'p1/m3');
      },
    );
    await app.go(tester, '/tools/dictionary');
    final (pill, drawn) = _pillAndLabel(tester, name);
    expect(drawn.left, lessThan(pill.left), reason: 'its start scrolled out');
    expect(drawn.right, closeTo(pill.right - 8, 0.5), reason: 'its end shows');
    await app.dispose(tester);
  });
}
