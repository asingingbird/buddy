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
/// instantly instead of making a real network call — the Edit Model dialog's
/// full Auto-detect button drives this, and the widget test below needs it to
/// resolve deterministically without a live API key or HTTP client.
///
/// [ProbedCapabilities.probed] must list the targets this canned run claims to
/// have measured: the dialog applies a field only when its target is in there,
/// so a fake that leaves it empty is a fake whose probe determined nothing.
class _FakeProbeController extends ProvidersController {
  @override
  Future<ProbedCapabilities> probeCapabilities(
    ent.Provider p,
    String modelApiName, {
    ProbeTarget? only,
    void Function(ProbeProgress progress)? onProgress,
    LlmCancelToken? cancelToken,
  }) async => const ProbedCapabilities(
    vision: true,
    documents: true,
    tools: true,
    probed: {ProbeTarget.vision, ProbeTarget.documents, ProbeTarget.tools},
  );
}

void main() {
  Future<({ProviderContainer container, ProviderRepo repo, ent.Model model})>
  setUpModelWithLearnedOverrides(WidgetTester tester) async {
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
      const ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'model-x',
        displayName: 'Model X',
      ),
    );
    // Learn a rejected parameter + reasoning level exactly like the runtime
    // would after a real call the gateway rejected. Generation starts at 0.
    await repo.learnRejectedParameter('m1', 'temperature', null, 0);
    await repo.learnRejectedReasoningLevel('m1', 'minimal', 0);
    final seeded = (await repo.modelsFor('p1')).single;
    expect(
      seeded.caps.learnedRejectedParameters,
      isNotEmpty,
      reason: 'fixture setup did not seed learned data',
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
    return (container: container, repo: repo, model: seeded);
  }

  Future<AppLocalizations> openEditModelDialogAndRunAutoDetect(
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

    // Run full Auto-detect: this is the ONLY thing that should set the
    // dialog-local "clear learned overrides" intent. It must not itself
    // write to the DB — the assertions below prove that.
    await tester.tap(find.widgetWithText(TextButton, l10n.modelAutoDetect));
    await tester.pumpAndSettle();
    return l10n;
  }

  testWidgets(
    'Cancel after full Auto-detect leaves learned overrides untouched',
    (tester) async {
      final setup = await setUpModelWithLearnedOverrides(tester);
      final l10n = await openEditModelDialogAndRunAutoDetect(
        tester,
        setup.container,
      );

      // Dismiss via Cancel — the bug this fixes is that clicking Auto-detect
      // used to write the clear to the DB immediately, so Cancel could not
      // undo it. It must be a pure no-op now.
      await tester.tap(find.widgetWithText(TextButton, l10n.actionCancel));
      await tester.pumpAndSettle();

      final after = (await setup.repo.modelsFor('p1')).single;
      expect(after.caps.learnedRejectedParameters, {
        'temperature': null,
      }, reason: 'Cancel after Auto-detect must not clear learned overrides');
      expect(after.caps.learnedUnsupportedReasoningLevels, [
        'minimal',
      ], reason: 'Cancel after Auto-detect must not clear learned overrides');
      expect(after.caps.learnedOverrideGeneration, 0);
    },
  );

  testWidgets(
    'dismissing the dialog barrier after full Auto-detect leaves learned '
    'overrides untouched',
    (tester) async {
      final setup = await setUpModelWithLearnedOverrides(tester);
      await openEditModelDialogAndRunAutoDetect(tester, setup.container);

      // Dismiss via the modal barrier (tap outside the dialog) rather than
      // the Cancel button — a second way to abandon the dialog that must be
      // equally inert.
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      final after = (await setup.repo.modelsFor('p1')).single;
      expect(after.caps.learnedRejectedParameters, {'temperature': null});
      expect(after.caps.learnedUnsupportedReasoningLevels, ['minimal']);
      expect(after.caps.learnedOverrideGeneration, 0);
    },
  );

  testWidgets(
    'Save after full Auto-detect clears learned overrides exactly once',
    (tester) async {
      final setup = await setUpModelWithLearnedOverrides(tester);
      final l10n = await openEditModelDialogAndRunAutoDetect(
        tester,
        setup.container,
      );

      await tester.tap(
        find.widgetWithText(FilledButton, l10n.providerSubmitSave),
      );
      await tester.pumpAndSettle();

      final after = (await setup.repo.modelsFor('p1')).single;
      expect(after.caps.learnedRejectedParameters, isEmpty);
      expect(after.caps.learnedUnsupportedReasoningLevels, isEmpty);
      // Generation bumped exactly once (0 -> 1), proving the clear happened
      // atomically as part of this one save — not twice (once eagerly on
      // Auto-detect, once again on Save, which would have bumped it to 2).
      expect(after.caps.learnedOverrideGeneration, 1);
      // The probed capabilities were applied too.
      expect(after.caps.vision, isTrue);
      expect(after.caps.documents, isTrue);
    },
  );
}
