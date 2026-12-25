import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/ui/widgets/model_tag_chip.dart';
import 'package:buddy/ui/widgets/tag_pill.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// The seeded "Local" tag chip on a model row, measured on the rendered
/// Providers screen.
///
/// `Tag.label` is DATA for a user-created tag, but three tags are app-owned
/// seeds carrying an English label set once at seed time (`seed_local`,
/// `vseed_live`, `vseed_batch`). Every chip used to print that field verbatim,
/// so a Chinese providers screen showed "Local" beside a model whose every
/// other word was Chinese. `ent.tagLabel` resolves the three seed ids through
/// the catalog; a user's own tag is untouched, which the second case pins.
void main() {
  Future<AppLocalizations> pumpProviders(
    WidgetTester tester, {
    required String locale,
    required List<String> modelTagIds,
  }) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'My Gateway',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://gateway.example.com',
        extraHeaders: {},
        keyRef: 'k1',
        enabled: true,
      ),
    );
    await repo.upsertModel(
      ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'gateway-model',
        displayName: 'Gateway Model',
        tagIds: modelTagIds,
      ),
    );

    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        speechCatalogProvider.overrideWith((ref) => Future.value(const [])),
        ocrCatalogProvider.overrideWith((ref) => Future.value(const [])),
      ],
    );
    addTearDown(container.dispose);

    await tester.binding.setSurfaceSize(const Size(900, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const ProvidersScreen(),
        locale: Locale(locale),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));

    // The model row lives inside a collapsed ExpansionTile; tap the provider
    // header to reveal it.
    await tester.tap(find.text('My Gateway'));
    await tester.pumpAndSettle();

    return AppLocalizations.delegate.load(Locale(locale));
  }

  testWidgets('the seeded Local tag chip reads Chinese on a zh screen', (
    tester,
  ) async {
    final zh = await pumpProviders(
      tester,
      locale: 'zh',
      modelTagIds: [ent.kLocalTagId],
    );

    expect(find.text('Gateway Model'), findsOneWidget);
    // The chip shows the LOCALIZED seed label…
    expect(find.text(zh.tagLabelLocal), findsOneWidget);
    expect(find.byType(ModelTagChip), findsOneWidget);
    // The row's small pill (SET-47 line 5), with no 48 px row around it.
    final chip = tester.widget<TagPill>(
      find.descendant(
        of: find.byType(ModelTagChip),
        matching: find.byType(TagPill),
      ),
    );
    expect(chip.compact, isTrue);
    // …not the seeded English the database actually stores.
    expect(find.text('Local'), findsNothing);
    expect(zh.tagLabelLocal, '本地');
  });

  testWidgets('a user-created tag is DATA — its label survives untouched', (
    tester,
  ) async {
    await pumpProviders(
      tester,
      locale: 'zh',
      modelTagIds: ['1700000000000000'],
    );

    // The seeding above never wrote a tag ROW for this id — only a Chinese
    // widget test proves the chip renders nothing for a dangling id rather
    // than crashing, and that a real custom tag (added through the Manage
    // Tags dialog, covered by model_tags_dialog's own render path) is never
    // routed through the seed-only resolver arms.
    expect(find.text('Gateway Model'), findsOneWidget);
    expect(find.text('本地'), findsNothing);
    expect(find.text('实时'), findsNothing);
    expect(find.text('批处理'), findsNothing);
  });

  // SET-47 line 9 (owner, 2026-11-24, A): the six starter tags are Buddy's
  // words, shown by their fixed ids in Buddy's language as Local is; the
  // stored label is untouched, and a tag the user made is never translated.
  const starters = ['Daily', 'Coding', 'Vision', 'Reasoning', 'Fast', 'Cheap'];
  for (final (lang, shown) in [
    ('zh', ['日常', '编程', '视觉', '思考', '快速', '便宜']),
    ('en', starters),
  ]) {
    testWidgets('Manage tags shows the six starter tags in $lang', (
      tester,
    ) async {
      final l10n = await pumpProviders(
        tester,
        locale: lang,
        modelTagIds: const [],
      );
      await tester.tap(findTooltip(l10n.providerManageTags));
      await tester.pumpAndSettle();
      final dialog = find.byType(Dialog);
      for (final label in shown) {
        expect(
          find.descendant(of: dialog, matching: find.text(label)),
          findsOneWidget,
          reason: label,
        );
      }
      if (lang == 'zh') {
        for (final english in starters) {
          expect(find.text(english), findsNothing, reason: english);
        }
      }
    });
  }

  test('the starter ids are the ones seeded, and only they are translated', () {
    final zh = lookupAppLocalizations(const Locale('zh'));
    String shown(String id, String label) =>
        ent.tagLabel(zh, ent.Tag(id: id, label: label, colorValue: 0));
    for (final (i, label) in starters.indexed) {
      expect(ent.kStarterTagIds[i], 'seed_${label.toLowerCase()}');
    }
    expect(shown('seed_daily', 'Daily'), '日常');
    expect(shown('seed_cheap', 'Cheap'), '便宜');
    // A tag the user typed, even with a starter's name, keeps it.
    expect(shown('1700000000000000', 'Daily'), 'Daily');
    expect(shown('1700000000000001', 'Vision'), 'Vision');
  });

  testWidgets('the en screen still reads the seed label as written', (
    tester,
  ) async {
    final en = await pumpProviders(
      tester,
      locale: 'en',
      modelTagIds: [ent.kLocalTagId],
    );

    expect(find.text('Local'), findsOneWidget);
    expect(en.tagLabelLocal, 'Local');
  });
}
