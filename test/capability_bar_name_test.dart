import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

void main() {
  // The Workshop's options bar, and Chat's and Draw's from 600 dp up, are one
  // button that opens the settings panel. TalkBack stops on it, so it needs
  // the same name as the folded "Model settings" button on a narrow screen.
  for (final (locale, name) in [('en', 'Model settings'), ('zh', '模型设置')]) {
    testWidgets('options bar button is named $name', (tester) async {
      final semantics = tester.ensureSemantics();
      var taps = 0;
      await tester.pumpWidget(
        l10nHost(
          Center(
            child: CapabilityBar(
              onTap: () => taps++,
              cells: const [
                CapCell(
                  icon: AppIcons.webSearch,
                  tooltip: 'Web search',
                  status: CapDot(true),
                ),
                CapCell(
                  icon: Icons.thermostat,
                  tooltip: 'Temperature',
                  status: CapText('Auto'),
                ),
              ],
            ),
          ),
          locale: Locale(locale),
          scaffold: true,
        ),
      );
      final data = tester
          .getSemantics(find.byType(TextButton))
          .getSemanticsData();
      expect(data.flagsCollection.isButton, isTrue);
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      expect(data.label, name);
      await tester.tap(find.byType(CapabilityBar));
      expect(taps, 1);
      semantics.dispose();
    });
  }
}
