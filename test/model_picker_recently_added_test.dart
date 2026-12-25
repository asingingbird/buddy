import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/models/model_picker_sheet.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// One image model, then 20 chat models added after it, and an on-device
/// model, whose id is a catalog name.
class _Models extends ProvidersController {
  @override
  Future<ProvidersState> build() async => ProvidersState(
    providers: const [
      ent.Provider(
        id: 'p',
        name: 'OpenRouter',
        kind: ProviderKind.openai,
        baseUrl: 'https://openrouter.example.test/v1',
        keyRef: 'k',
      ),
    ],
    models: [
      const ent.Model(
        id: '1000',
        providerId: 'p',
        apiName: 'flux-2-pro',
        displayName: 'FLUX.2 Pro',
        caps: ent.ModelCapabilities(imageGen: true),
      ),
      const ent.Model(
        id: '999',
        providerId: 'p',
        apiName: 'gpt-image-1',
        displayName: 'GPT Image',
        caps: ent.ModelCapabilities(imageGen: true),
      ),
      for (var i = 0; i < 20; i++)
        ent.Model(
          id: '${2000 + i}',
          providerId: 'p',
          apiName: 'chat-model-$i',
          displayName: 'Chat model $i',
        ),
    ],
  );
}

/// A filtered picker's Recently added took the 20 newest models of every
/// kind and only then the picker's own, so once 20 others were added after
/// them it said "No models" (owner, 2026-11-25, XC-70.10 A): it lists the
/// picker's own models, newest first, up to 20.
void main() {
  Future<AppLocalizations> openRecentlyAdded(
    WidgetTester tester, {
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = ProviderContainer(
      overrides: [providersControllerProvider.overrideWith(_Models.new)],
    );
    addTearDown(c.dispose);
    await c.read(providersControllerProvider.future);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: l10nHost(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showAppPickerSheet<void>(
                context: context,
                builder: (_) => ModelPickerSheet(
                  currentRef: '',
                  title: 'Select image model',
                  modelFilter: (m) => m.caps.imageGen,
                  onSelected: (_) {},
                ),
              ),
              child: const Text('open'),
            ),
          ),
          locale: locale,
          scaffold: true,
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final l10n = lookupAppLocalizations(locale);
    await tester.tap(find.text(l10n.modelRecentlyAdded));
    await tester.pumpAndSettle();
    return l10n;
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('Recently added lists the picker\'s own models, newest first '
        '(${locale.languageCode})', (tester) async {
      final l10n = await openRecentlyAdded(tester, locale: locale);
      expect(find.text(l10n.modelNone), findsNothing);
      expect(find.text('FLUX.2 Pro'), findsOneWidget);
      expect(find.text('GPT Image'), findsOneWidget);
      expect(find.textContaining('Chat model'), findsNothing);
      expect(
        tester.getTopLeft(find.text('FLUX.2 Pro')).dy,
        lessThan(tester.getTopLeft(find.text('GPT Image')).dy),
        reason: 'newest first',
      );
    });
  }

  testWidgets('a search inside Recently added finds them', (tester) async {
    await openRecentlyAdded(tester);
    await tester.enterText(find.byType(TextField), 'flux');
    await tester.pumpAndSettle();
    expect(find.text('FLUX.2 Pro'), findsOneWidget);
  });

  test('recentlyAddedModels keeps the wanted models before it cuts', () {
    final state = ProvidersState(
      models: [
        const ent.Model(
          id: '1',
          providerId: 'p',
          apiName: 'img',
          displayName: 'Img',
          caps: ent.ModelCapabilities(imageGen: true),
        ),
        for (var i = 0; i < 5; i++)
          ent.Model(
            id: '${10 + i}',
            providerId: 'p',
            apiName: 'c$i',
            displayName: 'C$i',
          ),
        const ent.Model(
          id: 'sherpa-kokoro',
          providerId: 'local',
          apiName: 'kokoro',
          displayName: 'Kokoro',
          caps: ent.ModelCapabilities(imageGen: true),
        ),
      ],
    );
    expect(
      state
          .recentlyAddedModels(limit: 2, where: (m) => m.caps.imageGen)
          .map((m) => m.id),
      ['1', 'sherpa-kokoro'],
      reason: 'an on-device model sorts last',
    );
    expect(state.recentlyAddedModels(limit: 2).map((m) => m.id), ['14', '13']);
  });
}
