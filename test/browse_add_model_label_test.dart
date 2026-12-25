import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

void main() {
  for (final (locale, name) in [('en', 'Add model'), ('zh', '添加模型')]) {
    testWidgets('Browse add button names its action to screen readers '
        '($locale)', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(
        l10nHost(
          Scaffold(
            body: BrowseModelsDialog(
              provider: const ent.Provider(
                id: 'p',
                name: 'P',
                kind: ProviderKind.openai,
                baseUrl: 'https://example.invalid',
                keyRef: 'k',
              ),
              existing: const {},
              fetch: (_) async => ['model-one'],
              onAdd: (_) async {},
            ),
          ),
          locale: Locale(locale),
        ),
      );
      await tester.pumpAndSettle();
      // Android reads a node's label, or its tooltip when it has no label, as
      // the content description, so the tappable node itself must carry it.
      final node = tester.getSemantics(find.byIcon(AppIcons.add));
      final data = node.getSemanticsData();
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      expect(data.flagsCollection.isButton, isTrue);
      expect(
        data.label.isNotEmpty ? data.label : data.tooltip,
        name,
        reason: 'label "${data.label}", tooltip "${data.tooltip}"',
      );
      semantics.dispose();
    });
  }
}
