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

/// A controller whose probe reports values but an EMPTY [ProbedCapabilities
/// .probed] set — exactly what a real run returns when every request came back
/// `rateLimited`/`server`/`unknown` (value defaults to true, nothing measured),
/// or when a tri-state probe could not decide.
class _InconclusiveProbeController extends ProvidersController {
  @override
  Future<ProbedCapabilities> probeCapabilities(
    ent.Provider p,
    String modelApiName, {
    ProbeTarget? only,
    void Function(ProbeProgress progress)? onProgress,
    LlmCancelToken? cancelToken,
  }) async => const ProbedCapabilities(
    // The optimistic fallback values a flaky gateway produces.
    vision: true,
    documents: true,
    tools: true,
    video: true,
    audioIn: true,
    probed: {},
  );
}

/// Measures ONLY vision, whatever was asked for — so a full Auto-detect must
/// stamp vision and leave every other capability's provenance alone.
class _VisionOnlyProbeController extends ProvidersController {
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
    probed: {ProbeTarget.vision},
  );
}

void main() {
  Future<({ProviderContainer container, ProviderRepo repo})> setUpModel(
    WidgetTester tester, {
    ent.ModelCapabilities caps = const ent.ModelCapabilities(),
    required ProvidersController Function() controller,
    String apiName = 'model-x',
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
        apiName: apiName,
        displayName: 'Model X',
        caps: caps,
      ),
    );
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        providersControllerProvider.overrideWith(controller),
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

  Future<void> save(WidgetTester tester, AppLocalizations l10n) async {
    await tester.tap(
      find.widgetWithText(FilledButton, l10n.providerSubmitSave),
    );
    await tester.pumpAndSettle();
  }

  group('an INCONCLUSIVE probe never claims probed provenance', () {
    testWidgets(
      'per-row re-probe: an unmeasured target leaves the value AND the '
      'provenance as they were',
      (tester) async {
        final seeded = const ent.ModelCapabilities(vision: false)
            .stampProvenance({
              'vision': CapabilitySource.manual,
            }, at: DateTime.fromMillisecondsSinceEpoch(4000));
        final setup = await setUpModel(
          tester,
          caps: seeded,
          controller: _InconclusiveProbeController.new,
        );
        final l10n = await openEditModelDialog(tester, setup.container);

        await tester.tap(
          findTooltip(l10n.modelAutoDetectOne(l10n.modelCapVision)),
        );
        await tester.pumpAndSettle();
        await save(tester, l10n);

        final saved = (await setup.repo.modelsFor('p1')).single;
        expect(
          saved.caps.vision,
          isFalse,
          reason:
              'the probe never settled vision, so its optimistic default must '
              'not overwrite the value the user set by hand',
        );
        expect(
          saved.caps.capabilityProvenance['vision']?.source,
          CapabilitySource.manual,
          reason: 'nothing was measured, so nothing may be stamped probed',
        );
        expect(saved.caps.capabilityProvenance['vision']?.updatedAtMs, 4000);
      },
    );

    testWidgets(
      'full Auto-detect: only the targets it actually measured are applied and '
      'stamped probed',
      (tester) async {
        final seeded =
            const ent.ModelCapabilities(
              vision: false,
              documents: false,
              tools: false,
            ).stampProvenance({
              'documents': CapabilitySource.manual,
              'tools': CapabilitySource.manual,
            }, at: DateTime.fromMillisecondsSinceEpoch(5000));
        final setup = await setUpModel(
          tester,
          caps: seeded,
          controller: _VisionOnlyProbeController.new,
        );
        final l10n = await openEditModelDialog(tester, setup.container);

        await tester.tap(find.widgetWithText(TextButton, l10n.modelAutoDetect));
        await tester.pumpAndSettle();
        await save(tester, l10n);

        final saved = (await setup.repo.modelsFor('p1')).single;
        expect(saved.caps.vision, isTrue, reason: 'vision WAS measured');
        expect(
          saved.caps.capabilityProvenance['vision']?.source,
          CapabilitySource.probed,
        );
        expect(
          saved.caps.documents,
          isFalse,
          reason:
              'documents was not in the probed set — the default true must not '
              'overwrite the hand-set false',
        );
        expect(
          saved.caps.capabilityProvenance['documents']?.source,
          CapabilitySource.manual,
        );
        expect(saved.caps.capabilityProvenance['documents']?.updatedAtMs, 5000);
        expect(saved.caps.tools, isFalse);
        expect(
          saved.caps.capabilityProvenance['tools']?.source,
          CapabilitySource.manual,
        );
      },
    );
  });

  group('a stale dialog snapshot must not overwrite learned provenance', () {
    testWidgets(
      'a runtimeLearned stamp that lands WHILE the edit dialog is open '
      'survives the save',
      (tester) async {
        final setup = await setUpModel(
          tester,
          caps: const ent.ModelCapabilities(),
          controller: _VisionOnlyProbeController.new,
        );
        final l10n = await openEditModelDialog(tester, setup.container);

        // The dialog now holds a snapshot with EMPTY provenance. A live chat
        // rejection lands before the user presses Save.
        final learned = await setup.repo.learnRejectedParameter(
          'm1',
          'temperature',
          null,
          0,
        );
        expect(learned, isTrue);

        // A plain rename — the user touched no capability at all.
        await tester.enterText(
          find.widgetWithText(TextField, l10n.modelDisplayName),
          'Renamed',
        );
        await save(tester, l10n);

        final saved = (await setup.repo.modelsFor('p1')).single;
        expect(saved.displayName, 'Renamed');
        expect(saved.caps.learnedRejectedParameters, {
          'temperature': null,
        }, reason: 'the learned VALUE is already preserved across a save');
        expect(
          saved.caps.capabilityProvenance['temperature']?.source,
          CapabilitySource.runtimeLearned,
          reason:
              'the provenance explaining that preserved value must survive '
              'with it — otherwise the value is kept while its explanation is '
              'silently dropped',
        );
      },
    );

    testWidgets(
      'clearing learned overrides also drops the runtimeLearned provenance it '
      'explained',
      (tester) async {
        final setup = await setUpModel(
          tester,
          caps: const ent.ModelCapabilities(),
          controller: _VisionOnlyProbeController.new,
        );
        await setup.repo.learnRejectedParameter('m1', 'temperature', null, 0);
        await setup.repo.learnRejectedReasoningLevel('m1', 'minimal', 0);

        final l10n = await openEditModelDialog(tester, setup.container);
        // Full Auto-detect flags the learned data for an atomic clear on Save.
        await tester.tap(find.widgetWithText(TextButton, l10n.modelAutoDetect));
        await tester.pumpAndSettle();
        await save(tester, l10n);

        final saved = (await setup.repo.modelsFor('p1')).single;
        expect(saved.caps.learnedRejectedParameters, isEmpty);
        expect(saved.caps.learnedUnsupportedReasoningLevels, isEmpty);
        expect(
          saved.caps.capabilityProvenance.containsKey('temperature'),
          isFalse,
          reason:
              'the rejected-parameter entry is gone, so provenance claiming it '
              'was runtime-learned describes a value that no longer exists',
        );
      },
    );
  });

  group('an apiName change retires provenance about the OLD name', () {
    testWidgets(
      'renaming the api name drops untouched inferred provenance instead of '
      'carrying the old inference forward',
      (tester) async {
        // Seeded as if added as `gpt-3.5-turbo`: infer() says no vision.
        final seeded = ent.ModelCapabilities.infer('gpt-3.5-turbo')
            .stampProvenance({
              'documents': CapabilitySource.probed,
            }, at: DateTime.fromMillisecondsSinceEpoch(6000));
        final setup = await setUpModel(
          tester,
          caps: seeded,
          apiName: 'gpt-3.5-turbo',
          controller: _VisionOnlyProbeController.new,
        );
        expect(
          seeded.capabilityProvenance['vision']?.source,
          CapabilitySource.inferred,
        );

        final l10n = await openEditModelDialog(tester, setup.container);
        await tester.enterText(
          find.widgetWithText(TextField, l10n.modelApiName),
          'gpt-4o',
        );
        await save(tester, l10n);

        final saved = (await setup.repo.modelsFor('p1')).single;
        expect(saved.apiName, 'gpt-4o');
        expect(
          saved.caps.capabilityProvenance.containsKey('vision'),
          isFalse,
          reason:
              'that inference was about gpt-3.5-turbo; keeping it would claim '
              "gpt-4o's vision flag was inferred from the name gpt-4o, which "
              'is the opposite of what infer() says about that name',
        );
        expect(
          saved.caps.capabilityProvenance.containsKey('documents'),
          isFalse,
          reason:
              'a measurement of the OLD model is not a measurement of the new '
              'one — the learned data is already invalidated on a rename for '
              'exactly this reason',
        );
      },
    );

    testWidgets(
      'an apiName change KEEPS provenance for fields the user just set in this '
      'dialog',
      (tester) async {
        final seeded = ent.ModelCapabilities.infer('gpt-3.5-turbo');
        final setup = await setUpModel(
          tester,
          caps: seeded,
          apiName: 'gpt-3.5-turbo',
          controller: _VisionOnlyProbeController.new,
        );
        final l10n = await openEditModelDialog(tester, setup.container);

        await tester.enterText(
          find.widgetWithText(TextField, l10n.modelApiName),
          'gpt-4o',
        );
        // Hand-toggle vision ON for the NEW name.
        await tester.tap(find.text(l10n.modelCapVision));
        await tester.pump();
        await save(tester, l10n);

        final saved = (await setup.repo.modelsFor('p1')).single;
        expect(saved.caps.vision, isTrue);
        expect(
          saved.caps.capabilityProvenance['vision']?.source,
          CapabilitySource.manual,
          reason:
              'the user set this for the new name in this very dialog, so it '
              'is current, not stale',
        );
      },
    );
  });
}
