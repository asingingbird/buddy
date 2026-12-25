import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/cloud_speech_models_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/cloud/adapters/openai_speech_adapter.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/widgets/provider_actions_footer.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _Store implements SecureKeyStore {
  @override
  Future<String?> read(String ref) async => 'test-key';
  @override
  Future<bool> has(String ref) async => true;
  @override
  Future<void> write(String ref, String secret) async {}
  @override
  Future<void> delete(String ref) async {}
}

ent.Provider _provider(String name) => ent.Provider(
  id: name,
  name: name,
  kind: ProviderKind.openAiCompatible,
  baseUrl: 'https://example.test',
  keyRef: 'test.key',
  extraHeaders: const {'x-voice-vendor': 'openai'},
);

void main() {
  testWidgets('SET-43.1 cloud companion: trailing space still finds voices', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(_Store()),
        cloudSpeechAdaptersProvider.overrideWithValue({
          'openai': OpenAiSpeechAdapter(),
        }),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    final en = await AppLocalizations.delegate.load(const Locale('en'));
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        SpeakersBlock(
          modelId: 'm',
          provider: _provider('OpenAI'),
          onChanged: (_, _) {},
        ),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(findTooltip(en.settingsVoiceBrowseVoices));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), ' alloy ');
    await tester.pumpAndSettle();
    expect(find.byType(CheckboxListTile), findsOneWidget);
    final row = tester.widget<CheckboxListTile>(find.byType(CheckboxListTile));
    expect((row.title! as Text).data, 'alloy');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'SET-43.2 cloud companion: removing first card preserves expansion identities',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final repo = ProviderRepo(db);
      for (final name in ['Alpha', 'Bravo', 'Charlie']) {
        await repo.upsertProvider(_provider(name));
      }
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providerRepoProvider.overrideWithValue(repo),
          secureKeyStoreProvider.overrideWithValue(_Store()),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const SingleChildScrollView(child: CloudSpeechModelsSection()),
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Alpha'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Bravo'));
      await tester.pumpAndSettle();
      expect(find.byType(ProviderActionsFooter), findsNWidgets(2));
      await container
          .read(providersControllerProvider.notifier)
          .deleteProvider(_provider('Alpha'));
      await tester.pumpAndSettle();
      expect(find.byType(ProviderActionsFooter), findsOneWidget);
      final charlie = find.ancestor(
        of: find.text('Charlie'),
        matching: find.byType(ExpansionTile),
      );
      expect(
        find.descendant(
          of: charlie,
          matching: find.byType(ProviderActionsFooter),
        ),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
