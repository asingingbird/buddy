import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// A [ProvidersController] whose [probeCapabilities] returns a canned result
/// instantly instead of making a real network call, for the full/per-row
/// Auto-detect widget tests below.
///
/// [ProbedCapabilities.probed] lists what each canned run claims to have
/// MEASURED — the dialog writes a field only for a target in that set, so
/// omitting it would make this a probe that determined nothing.
class _FakeProbeController extends ProvidersController {
  @override
  Future<ProbedCapabilities> probeCapabilities(
    ent.Provider p,
    String modelApiName, {
    ProbeTarget? only,
    void Function(ProbeProgress progress)? onProgress,
    LlmCancelToken? cancelToken,
  }) async {
    if (only == ProbeTarget.vision) {
      return const ProbedCapabilities(
        vision: true,
        documents: false,
        tools: false,
        probed: {ProbeTarget.vision},
      );
    }
    return const ProbedCapabilities(
      vision: true,
      documents: true,
      tools: true,
      probed: {ProbeTarget.vision, ProbeTarget.documents, ProbeTarget.tools},
    );
  }
}

void main() {
  Future<({ProviderContainer container, ProviderRepo repo})> setUpModel(
    WidgetTester tester, {
    ent.ModelCapabilities caps = const ent.ModelCapabilities(),
  }) async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'My Gateway',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://gateway.example.com',
        keyRef: 'k1',
      ),
    );
    await repo.upsertModel(
      ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'model-x',
        displayName: 'Model X',
        caps: caps,
      ),
    );
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        providersControllerProvider.overrideWith(_FakeProbeController.new),
        speechCatalogProvider.overrideWith((ref) => Future.value(const [])),
        ocrCatalogProvider.overrideWith((ref) => Future.value(const [])),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(db.close);
    await tester.binding.setSurfaceSize(const Size(900, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    return (container: container, repo: repo);
  }

  Future<AppLocalizations> openEditModelDialog(
    WidgetTester tester,
    ProviderContainer container,
  ) async {
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    await tester.pumpWidget(
      l10nProviderHost(container, const ProvidersScreen()),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('My Gateway'));
    await tester.pumpAndSettle();
    await tester.tap(findTooltip(l10n.modelActionEdit).hitTestable());
    await tester.pumpAndSettle();
    return l10n;
  }

  testWidgets(
    'manual: toggling ONE checkbox stamps only that field manual, leaving '
    "other fields' existing provenance untouched",
    (tester) async {
      final now = DateTime.fromMillisecondsSinceEpoch(1000);
      final seeded = const ent.ModelCapabilities(vision: true, documents: true)
          .stampProvenance({
            'vision': CapabilitySource.probed,
            'documents': CapabilitySource.probed,
          }, at: now);
      final setup = await setUpModel(tester, caps: seeded);
      final l10n = await openEditModelDialog(tester, setup.container);

      // Toggle only the "Documents" checkbox — vision must be left alone.
      await tester.tap(find.text(l10n.modelCapDocs));
      await tester.pump();
      await tester.tap(
        find.widgetWithText(FilledButton, l10n.providerSubmitSave),
      );
      await tester.pumpAndSettle();

      final saved = (await setup.repo.modelsFor('p1')).single;
      expect(saved.caps.documents, isFalse, reason: 'checkbox flip persisted');
      expect(
        saved.caps.capabilityProvenance['documents']?.source,
        CapabilitySource.manual,
        reason: 'the field the user touched is stamped manual',
      );
      expect(
        saved.caps.capabilityProvenance['vision']?.source,
        CapabilitySource.probed,
        reason:
            'a field the user never touched keeps its prior provenance — an '
            'ordinary edit must not falsely rewrite it',
      );
      expect(saved.caps.capabilityProvenance['vision']?.updatedAtMs, 1000);
    },
  );

  testWidgets(
    'manual: renaming the model without touching any capability leaves ALL '
    'capability provenance untouched',
    (tester) async {
      final now = DateTime.fromMillisecondsSinceEpoch(2000);
      final seeded = const ent.ModelCapabilities(
        vision: true,
      ).stampProvenance({'vision': CapabilitySource.inferred}, at: now);
      final setup = await setUpModel(tester, caps: seeded);
      final l10n = await openEditModelDialog(tester, setup.container);

      await tester.enterText(
        find.widgetWithText(TextField, l10n.modelDisplayName),
        'Renamed Model',
      );
      await tester.tap(
        find.widgetWithText(FilledButton, l10n.providerSubmitSave),
      );
      await tester.pumpAndSettle();

      final saved = (await setup.repo.modelsFor('p1')).single;
      expect(saved.displayName, 'Renamed Model');
      expect(
        saved.caps.capabilityProvenance['vision']?.source,
        CapabilitySource.inferred,
        reason: 'a plain rename must not touch any capability provenance',
      );
      expect(saved.caps.capabilityProvenance['vision']?.updatedAtMs, 2000);
    },
  );

  testWidgets(
    'probed: a per-row re-probe stamps only the probed field, leaving other '
    'fields'
    ' provenance untouched',
    (tester) async {
      final now = DateTime.fromMillisecondsSinceEpoch(3000);
      final seeded = const ent.ModelCapabilities(vision: false, documents: true)
          .stampProvenance({
            'vision': CapabilitySource.manual,
            'documents': CapabilitySource.manual,
          }, at: now);
      final setup = await setUpModel(tester, caps: seeded);
      final l10n = await openEditModelDialog(tester, setup.container);

      // Re-probe ONLY the vision row (the small per-row icon button).
      await tester.tap(
        findTooltip(l10n.modelAutoDetectOne(l10n.modelCapVision)),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(FilledButton, l10n.providerSubmitSave),
      );
      await tester.pumpAndSettle();

      final saved = (await setup.repo.modelsFor('p1')).single;
      expect(saved.caps.vision, isTrue, reason: 'probe result applied');
      expect(
        saved.caps.capabilityProvenance['vision']?.source,
        CapabilitySource.probed,
      );
      expect(
        saved.caps.capabilityProvenance['documents']?.source,
        CapabilitySource.manual,
        reason:
            'documents was not part of this probe target and must keep its '
            'prior provenance',
      );
      expect(saved.caps.capabilityProvenance['documents']?.updatedAtMs, 3000);
    },
  );

  testWidgets('probed: full Auto-detect stamps every measured field probed', (
    tester,
  ) async {
    final setup = await setUpModel(tester);
    final l10n = await openEditModelDialog(tester, setup.container);

    await tester.tap(find.widgetWithText(TextButton, l10n.modelAutoDetect));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(FilledButton, l10n.providerSubmitSave),
    );
    await tester.pumpAndSettle();

    final saved = (await setup.repo.modelsFor('p1')).single;
    expect(
      saved.caps.capabilityProvenance['vision']?.source,
      CapabilitySource.probed,
    );
    expect(
      saved.caps.capabilityProvenance['documents']?.source,
      CapabilitySource.probed,
    );
    expect(
      saved.caps.capabilityProvenance['tools']?.source,
      CapabilitySource.probed,
    );
  });

  testWidgets('runtimeLearned: a live-rejected parameter stamps runtimeLearned '
      'provenance via the repo path, independent of any dialog edit', (
    tester,
  ) async {
    final setup = await setUpModel(tester, caps: const ent.ModelCapabilities());

    final changed = await setup.repo.learnRejectedParameter(
      'm1',
      'temperature',
      null,
      0,
    );
    expect(changed, isTrue);

    final after = (await setup.repo.modelsFor('p1')).single;
    expect(after.caps.learnedRejectedParameters, {'temperature': null});
    expect(
      after.caps.capabilityProvenance['temperature']?.source,
      CapabilitySource.runtimeLearned,
    );
    expect(
      after.caps.capabilityProvenance['temperature']?.updatedAtMs,
      greaterThan(0),
    );
  });

  testWidgets(
    'runtimeLearned: a rejected reasoning level stamps runtimeLearned on '
    'acceptsReasoningEffort',
    (tester) async {
      final setup = await setUpModel(
        tester,
        caps: const ent.ModelCapabilities(),
      );

      final changed = await setup.repo.learnRejectedReasoningLevel(
        'm1',
        'minimal',
        0,
      );
      expect(changed, isTrue);

      final after = (await setup.repo.modelsFor('p1')).single;
      expect(after.caps.learnedUnsupportedReasoningLevels, ['minimal']);
      expect(
        after.caps.capabilityProvenance['acceptsReasoningEffort']?.source,
        CapabilitySource.runtimeLearned,
      );
    },
  );

  testWidgets('add-model dialog: inferred fields stay inferred, a hand-toggled '
      'checkbox is stamped manual', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'My Gateway',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://gateway.example.com',
        keyRef: 'k1',
      ),
    );
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        providersControllerProvider.overrideWith(_FakeProbeController.new),
        speechCatalogProvider.overrideWith((ref) => Future.value(const [])),
        ocrCatalogProvider.overrideWith((ref) => Future.value(const [])),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(db.close);
    await tester.binding.setSurfaceSize(const Size(900, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));

    await tester.pumpWidget(
      l10nProviderHost(container, const ProvidersScreen()),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('My Gateway'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, l10n.providerModel));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, l10n.modelDisplayName),
      'GPT 4o',
    );

    // A known vision model name so `infer()` flags vision on by default —
    // that default must be left as [CapabilitySource.inferred].
    await tester.enterText(
      find.widgetWithText(TextField, l10n.modelApiName),
      'gpt-4o',
    );
    await tester.pump();

    // Hand-toggle Documents off — only this field becomes manual.
    await tester.tap(find.text(l10n.modelCapDocs));
    await tester.pump();

    await tester.tap(find.widgetWithText(FilledButton, l10n.providerSubmitAdd));
    await tester.pumpAndSettle();

    final saved = (await repo.modelsFor('p1')).single;
    expect(saved.caps.vision, isTrue);
    expect(saved.caps.documents, isFalse);
    expect(
      saved.caps.capabilityProvenance['vision']?.source,
      CapabilitySource.inferred,
      reason: 'vision was never touched by the user in this dialog',
    );
    expect(
      saved.caps.capabilityProvenance['documents']?.source,
      CapabilitySource.manual,
      reason: 'documents was hand-toggled off',
    );
  });
}
