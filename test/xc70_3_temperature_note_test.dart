import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/config_panel_widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/side_app.dart';

/// XC-70.3 A (owner, 2026-11-25): for a model that takes no temperature,
/// Chat's options panel (and so Free talk's, which is Chat's) says why its
/// Temperature slider is greyed, with the Workshop's centred line under it:
/// "Temperature (not supported by this model)" / 随机度（当前模型不支持）.
/// A model that takes temperature shows no line.
///
/// The real app on a 390 px phone, a new chat.
void main() {
  Future<void> openPanel(
    WidgetTester tester, {
    required bool temperature,
    Locale locale = const Locale('en'),
  }) async {
    final c = await pumpApp(
      tester,
      size: const Size(390, 844),
      padding: const FakeViewPadding(top: 24, bottom: 16),
      locale: locale,
      seed: (c) => c
          .read(providerRepoProvider)
          .upsertModel(
            ent.Model(
              id: 'm1',
              providerId: 'p1',
              apiName: 'o-test',
              displayName: 'O Test',
              caps: ent.ModelCapabilities(
                tools: true,
                acceptsTemperature: temperature,
              ),
              tagIds: const [],
            ),
          ),
    );
    await go(tester, c, '/chat');
    // The options bar, or the folded options button a narrow bar shows.
    final bar = find.byType(CapabilityBar);
    if (bar.evaluate().isNotEmpty) {
      tester.widget<CapabilityBar>(bar).onTap!();
    } else {
      tester
          .widget<FoldedCapabilityButton>(find.byType(FoldedCapabilityButton))
          .onPressed!();
    }
    await settle(tester);
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    testWidgets('a model without temperature: the greyed slider and, centred '
        'under it, why (${locale.languageCode})', (tester) async {
      await openPanel(tester, temperature: false, locale: locale);
      expect(
        l10n.chatTemperatureUnsupported,
        locale.languageCode == 'en'
            ? 'Temperature (not supported by this model)'
            : '随机度（当前模型不支持）',
      );
      final note = find.text(l10n.chatTemperatureUnsupported);
      expect(note, findsOneWidget);
      final row = find.byType(PanelTemperatureRow);
      final slider = tester.widget<Slider>(
        find.descendant(of: row, matching: find.byType(Slider)),
      );
      expect(slider.onChanged, isNull, reason: 'greyed');
      // In the Temperature card, under the slider, centred as the
      // Workshop's is (owner, 2026-11-11, XC-49).
      final card = find.ancestor(of: row, matching: find.byType(SettingsCard));
      expect(find.descendant(of: card, matching: note), findsOneWidget);
      final under = tester.getRect(row);
      final text = tester.getRect(note);
      expect(text.top, greaterThanOrEqualTo(under.bottom - 0.5));
      expect(text.center.dx, moreOrLessEquals(under.center.dx, epsilon: 0.5));
      expect(tester.widget<Text>(note).textAlign, TextAlign.center);
    });
  }

  testWidgets('a model that takes temperature: no line', (tester) async {
    await openPanel(tester, temperature: true);
    final l10n = lookupAppLocalizations(const Locale('en'));
    expect(find.byType(PanelTemperatureRow), findsOneWidget);
    expect(find.text(l10n.chatTemperatureUnsupported), findsNothing);
  });
}
