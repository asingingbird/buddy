import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/models/model_picker_sheet.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Models extends ProvidersController {
  @override
  Future<ProvidersState> build() async => ProvidersState(
    providers: const [
      ent.Provider(
        id: 'p',
        name: 'OpenAI',
        kind: ProviderKind.openai,
        baseUrl: 'https://api.openai.com/v1',
        keyRef: 'k',
      ),
    ],
    models: [
      for (var i = 0; i < 2; i++)
        ent.Model(
          id: '${100 + i}',
          providerId: 'p',
          apiName: 'model-$i',
          displayName: 'Model $i',
        ),
    ],
  );
}

/// XC-41.19: the tick alone marks the chosen model, as in Call's Language and
/// Level tabs and the voice picker (REG-232); the chosen row's name keeps the
/// rows' text colour instead of the primary blue, 4.25:1 on a light sheet.
void main() {
  for (final dark in [false, true]) {
    testWidgets('XC-41.19 the chosen model keeps the rows\' name colour '
        '(${dark ? 'dark' : 'light'})', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final c = ProviderContainer(
        overrides: [providersControllerProvider.overrideWith(_Models.new)],
      );
      addTearDown(c.dispose);
      await c.read(providersControllerProvider.future);
      final theme = dark ? AppTheme.dark() : AppTheme.light();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: l10nHost(
            Builder(
              builder: (context) => TextButton(
                onPressed: () => showAppPickerSheet<void>(
                  context: context,
                  builder: (_) =>
                      ModelPickerSheet(currentRef: 'p/100', onSelected: (_) {}),
                ),
                child: const Text('open'),
              ),
            ),
            theme: theme,
            scaffold: true,
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      Color? nameColor(String name) => tester
          .renderObject<RenderParagraph>(find.text(name))
          .text
          .style
          ?.color;
      final chosen = nameColor('Model 0');
      expect(chosen, nameColor('Model 1'), reason: 'same as the other rows');
      expect(chosen, isNot(theme.colorScheme.primary));
      // The row still tells screen readers it is the chosen one.
      final tile = tester.widget<ListTile>(
        find.ancestor(
          of: find.text('Model 0'),
          matching: find.byType(ListTile),
        ),
      );
      expect(tile.selected, isTrue);
      // The tick marks the choice.
      expect(
        find.descendant(
          of: find.ancestor(
            of: find.text('Model 0'),
            matching: find.byType(ListTile),
          ),
          matching: find.byIcon(AppIcons.statusCheck),
        ),
        findsOneWidget,
      );
    });
  }
}
