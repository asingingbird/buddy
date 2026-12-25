import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// The provider row's KIND, measured on the rendered screen.
///
/// The collapsed row's subtitle used to be `'${provider.kind.label} · $baseUrl'`,
/// so a Chinese providers list read "OpenAI-Compatible · https://…" beside rows
/// whose every other word was Chinese. `kind.label` is still the canonical
/// English the config export and the log lines use — which is exactly why the
/// screen must not read it.
///
/// A resolver unit test proves `providerKindLabel` returns the right words; only
/// pumping the screen proves the row calls it.
void main() {
  Future<AppLocalizations> pumpProviders(
    WidgetTester tester, {
    required String locale,
    required ProviderKind kind,
  }) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      ent.Provider(
        id: 'p1',
        // The provider's own NAME is what the user typed; it is not copy and
        // must survive untranslated, which the assertions below pin.
        name: 'My Gateway',
        kind: kind,
        baseUrl: 'https://gateway.example.com',
        extraHeaders: const {},
        keyRef: 'k1',
        enabled: true,
      ),
    );

    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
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
    return AppLocalizations.delegate.load(Locale(locale));
  }

  testWidgets('a zh row describes an OpenAI-compatible provider in Chinese', (
    tester,
  ) async {
    final zh = await pumpProviders(
      tester,
      locale: 'zh',
      kind: ProviderKind.openAiCompatible,
    );

    // The row exists, named by what the user typed.
    expect(find.text('My Gateway'), findsOneWidget);
    // Its subtitle carries the LOCALIZED kind…
    expect(
      find.textContaining(zh.providerKindOpenAiCompatible),
      findsWidgets,
      reason: 'the row must render through providerKindLabel',
    );
    // …which is not the canonical English the log and the export use.
    expect(
      find.textContaining(ProviderKind.openAiCompatible.label),
      findsNothing,
      reason:
          '"${ProviderKind.openAiCompatible.label}" is the canonical name, not '
          'the screen label',
    );
    // The vendor half of the term survived translation.
    expect(zh.providerKindOpenAiCompatible, contains('OpenAI'));
  });

  testWidgets('a vendor kind reads the same in both locales', (tester) async {
    // Anthropic is a company; nothing about it is translatable, and the row must
    // show it as written whichever language the UI is in.
    final zh = await pumpProviders(
      tester,
      locale: 'zh',
      kind: ProviderKind.anthropic,
    );
    expect(find.textContaining('Anthropic'), findsWidgets);
    expect(providerKindLabel(zh, ProviderKind.anthropic), 'Anthropic');
  });

  testWidgets('the en row still reads as English', (tester) async {
    final en = await pumpProviders(
      tester,
      locale: 'en',
      kind: ProviderKind.openAiCompatible,
    );
    expect(find.textContaining(en.providerKindOpenAiCompatible), findsWidgets);
    expect(en.providerKindOpenAiCompatible, 'OpenAI-compatible');
  });
}
