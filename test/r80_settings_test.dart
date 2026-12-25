import 'dart:async';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/ui/tag_content_palette.dart';
import 'package:buddy/ui/widgets/pill_list_editor.dart';
import 'package:buddy/ui/widgets/tag_color_swatch.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _Store implements SecureKeyStore {
  @override
  Future<String?> read(String ref) async => null;
  @override
  Future<void> write(String ref, String secret) async {}
  @override
  Future<void> delete(String ref) async {}
  @override
  Future<bool> has(String ref) async => false;
}

class _SlowTagRepo extends ProviderRepo {
  _SlowTagRepo(super.db);
  Completer<void>? gate;
  @override
  Future<void> upsertTag(ent.Tag tag) async {
    if (gate != null) await gate!.future;
    await super.upsertTag(tag);
  }
}

const _provider = ent.Provider(
  id: 'p',
  name: 'Gateway',
  kind: ProviderKind.openAiCompatible,
  baseUrl: 'https://example.test',
  keyRef: 'p.key',
  keyPreview: '',
);

void main() {
  for (final locale in ['en', 'zh']) {
    for (final speech in [false, true]) {
      testWidgets(
        'SET-43.1: suggestion spaces keep matching models $locale speech=$speech',
        (tester) async {
          tester.view.physicalSize = const Size(390, 844);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final dialog = speech
              ? BrowseModelsDialog.entries(
                  provider: _provider,
                  existing: const {},
                  fetchEntries: (_) async => [
                    BrowseModelEntry(apiName: 'nova-3', kind: ModelKind.stt),
                    BrowseModelEntry(apiName: 'aura-2', kind: ModelKind.tts),
                  ],
                  onAddEntry: (_) async => true,
                )
              : BrowseModelsDialog(
                  provider: _provider,
                  existing: const {},
                  fetch: (_) async => ['claude-sonnet-5-5', 'gpt-4o'],
                  onAdd: (_) async {},
                );
          await tester.pumpWidget(
            l10nHost(Scaffold(body: dialog), locale: Locale(locale)),
          );
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byType(TextField),
            speech ? ' nova ' : ' claude ',
          );
          await tester.pumpAndSettle();
          expect(find.byType(ListTile), findsOneWidget);
          expect(
            find.text(
              lookupAppLocalizations(Locale(locale)).modelSearchNoMatches,
            ),
            findsNothing,
          );
        },
      );
    }
  }

  Future<(_SlowTagRepo, ProviderContainer)> host(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final db = AppDatabase(NativeDatabase.memory());
    final repo = _SlowTagRepo(db);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        secureKeyStoreProvider.overrideWithValue(_Store()),
        speechCatalogProvider.overrideWith((ref) async => const []),
        ocrCatalogProvider.overrideWith((ref) async => const []),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      l10nProviderHost(container, const ProvidersScreen()),
    );
    await tester.pumpAndSettle();
    return (repo, container);
  }

  testWidgets('SET-43.3: picked tag colour survives a list reload and saves', (
    tester,
  ) async {
    final (repo, _) = await host(tester);
    final l10n = lookupAppLocalizations(const Locale('en'));
    await tester.tap(findTooltip(l10n.providerManageTags));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(TagColorSwatch).at(4));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Research');
    // A tag is deleted in Manage tags' editor sheet (owner, 2026-11-20).
    await tester.tap(findTooltip(l10n.providerEditTags));
    await tester.pumpAndSettle();
    await tester.tap(findTooltip(l10n.deleteNamed('Daily')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.actionDelete).last);
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.byType(PillListEditor))).pop();
    await tester.pumpAndSettle();
    expect(
      tester.widget<TagColorRow>(find.byType(TagColorRow)).selected,
      TagContentPalette.purple,
    );
    await tester.tap(find.text(l10n.providerActionAddTag));
    await tester.pumpAndSettle();
    final tags = (await tester.runAsync(repo.allTags))!;
    expect(
      tags.singleWhere((t) => t.label == 'Research').colorValue,
      TagContentPalette.purple,
    );
  });

  testWidgets(
    'REG-291.8 / SET-42.13: closing a saving tag dialog never clears a disposed controller',
    (tester) async {
      final (repo, _) = await host(tester);
      final l10n = lookupAppLocalizations(const Locale('en'));
      await tester.tap(findTooltip(l10n.providerManageTags));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'Slow');
      // Add turns on once a name is typed (XC-70.5 A).
      await tester.pump();
      repo.gate = Completer<void>();
      await tester.tap(find.text(l10n.providerActionAddTag));
      await tester.pump();
      await tester.tap(find.text(l10n.providerActionClose));
      await tester.pumpAndSettle();
      repo.gate!.complete();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        (await tester.runAsync(repo.allTags))!.any((t) => t.label == 'Slow'),
        isTrue,
      );
    },
  );
  for (final bothExpanded in [false, true]) {
    testWidgets(
      'SET-43.2: removal preserves neighbour expansion both=$bothExpanded',
      (tester) async {
        final (repo, container) = await host(tester);
        for (final name in ['Alpha', 'Bravo', 'Charlie']) {
          await tester.runAsync(() async {
            await repo.upsertProvider(
              ent.Provider(
                id: name,
                name: name,
                kind: ProviderKind.openAiCompatible,
                baseUrl: 'https://example.test',
                keyRef: '$name.key',
                keyPreview: '',
              ),
            );
            await repo.upsertModel(
              ent.Model(
                id: 'm$name',
                providerId: name,
                apiName: 'model-$name',
                displayName: 'Model $name',
                tagIds: const [],
              ),
            );
          });
        }
        container.invalidate(providersControllerProvider);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Alpha'));
        await tester.pumpAndSettle();
        if (bothExpanded) {
          await tester.tap(find.text('Bravo'));
          await tester.pumpAndSettle();
        }
        final l10n = lookupAppLocalizations(const Locale('en'));
        await tester.tap(find.text(l10n.providerRemove).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text(l10n.providerRemove).last);
        await tester.pumpAndSettle();
        expect(find.text('Alpha'), findsNothing);
        expect(
          find.text('Model Bravo'),
          bothExpanded ? findsOneWidget : findsNothing,
        );
        expect(find.text('Model Charlie'), findsNothing);
      },
    );
  }
}
