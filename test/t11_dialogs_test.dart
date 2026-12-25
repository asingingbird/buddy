import 'dart:async';
import 'dart:convert';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/providers/capability_check_row.dart';
import 'package:buddy/features/providers/capability_probe_header.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/settings/cloud_speech_models_section.dart';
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

class _PendingProbeController extends ProvidersController {
  final result = Completer<ProbedCapabilities>();
  LlmCancelToken? token;
  @override
  Future<ProbedCapabilities> probeCapabilities(
    ent.Provider p,
    String modelApiName, {
    ProbeTarget? only,
    void Function(ProbeProgress progress)? onProgress,
    LlmCancelToken? cancelToken,
  }) {
    token = cancelToken;
    return result.future;
  }
}

void main() {
  const gateway = ent.Provider(
    id: 'p',
    name: 'Gateway',
    kind: ProviderKind.openAiCompatible,
    baseUrl: 'https://gateway.example.com',
    keyRef: 'key',
  );
  late AppDatabase db;
  late ProviderRepo repo;
  late ProviderContainer container;
  late AppLocalizations l10n;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = ProviderRepo(db);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        speechCatalogProvider.overrideWith((ref) => Future.value(const [])),
        ocrCatalogProvider.overrideWith((ref) => Future.value(const [])),
      ],
    );
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> openModels(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await repo.upsertProvider(gateway);
    await container.read(providersControllerProvider.future);
    await tester.pumpWidget(
      l10nProviderHost(container, const ProvidersScreen()),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Gateway'));
    await tester.pumpAndSettle();
  }

  testWidgets('Edit model saves, restores and clears its context window', (
    tester,
  ) async {
    await repo.upsertModel(
      const ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'local-model',
        displayName: 'Local model',
        caps: ent.ModelCapabilities(maxOutputTokens: 1024),
      ),
    );
    await openModels(tester);
    Future<void> edit() async {
      await tester.tap(findTooltip(l10n.modelActionEdit).hitTestable());
      await tester.pumpAndSettle();
    }

    Future<void> save() async {
      final button = find.widgetWithText(FilledButton, l10n.providerSubmitSave);
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    final field = find.widgetWithText(
      TextFormField,
      l10n.modelContextWindowOpt,
    );
    await edit();
    await tester.enterText(field, '4096');
    await save();
    var model = (await repo.modelsFor('p')).single;
    expect(model.caps.contextWindow, 4096);
    expect(model.caps.maxOutputTokens, 1024);
    expect(
      model.caps.capabilityProvenance['contextWindow']?.source,
      CapabilitySource.manual,
    );

    await edit();
    expect(tester.widget<TextFormField>(field).initialValue, '4096');
    await tester.enterText(field, '8192');
    await tester.tap(find.widgetWithText(TextButton, l10n.actionCancel));
    await tester.pumpAndSettle();
    expect((await repo.modelsFor('p')).single.caps.contextWindow, 4096);

    await edit();
    await tester.enterText(field, '');
    await save();
    model = (await repo.modelsFor('p')).single;
    expect(
      model.caps.contextWindow,
      0,
      reason: 'blank restores the unknown-window budget',
    );
    expect(model.caps.maxOutputTokens, 1024);
  });

  for (final manual in [false, true]) {
    testWidgets(
      'add model infers video while preserving explicit choice ($manual)',
      (tester) async {
        await openModels(tester);
        await tester.tap(find.text(l10n.providerModel).hitTestable());
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, l10n.modelDisplayName),
          'Gemini Pro',
        );
        if (manual) {
          await tester.tap(find.text(l10n.modelCapVideo));
          await tester.pump();
          await tester.tap(find.text(l10n.modelCapVideo));
          await tester.pump();
        }

        await tester.enterText(
          find.widgetWithText(TextField, l10n.modelApiName),
          'gemini-2.5-pro',
        );
        await tester.pump();
        await tester.tap(
          find.widgetWithText(FilledButton, l10n.providerSubmitAdd),
        );
        await tester.pumpAndSettle();

        final model = (await repo.modelsFor('p')).single;
        expect(model.caps.video, !manual);
      },
    );
  }

  testWidgets(
    'edit compatible provider allows blank and partial address drafts',
    (tester) async {
      await openModels(tester);
      await tester.tap(find.text(l10n.providerEdit).hitTestable());
      await tester.pumpAndSettle();

      for (final url in ['', 'https://', 'https://gateway.example.com']) {
        await tester.enterText(
          find.widgetWithText(TextField, l10n.providerBaseUrl),
          url,
        );
        await tester.pump();
        final submit = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, l10n.providerSubmitSave),
        );
        expect(submit.onPressed, isNotNull);
        expect(
          tester
              .widget<TextField>(
                find.widgetWithText(TextField, l10n.providerBaseUrl),
              )
              .decoration
              ?.errorText,
          isNull,
        );
      }
      await tester.tap(find.text(l10n.actionCancel));
      await tester.pumpAndSettle();
    },
  );

  testWidgets('row probe disables full Auto-detect', (tester) async {
    container.dispose();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        providersControllerProvider.overrideWith(_PendingProbeController.new),
        speechCatalogProvider.overrideWith((ref) => Future.value(const [])),
        ocrCatalogProvider.overrideWith((ref) => Future.value(const [])),
      ],
    );
    await openModels(tester);
    await tester.tap(find.text(l10n.providerModel).hitTestable());
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, l10n.modelApiName),
      'model-x',
    );
    await tester.pump();

    final row = tester
        .widgetList<CapabilityCheckRow>(find.byType(CapabilityCheckRow))
        .firstWhere((row) => row.onProbe != null);
    unawaited(row.onProbe!());
    await tester.pump();

    expect(
      tester
          .widget<CapabilityProbeHeader>(find.byType(CapabilityProbeHeader))
          .onPressed,
      isNull,
    );
    await tester.tap(find.text(l10n.actionCancel));
    await tester.pumpAndSettle();
    final controller = container.read(providersControllerProvider.notifier);
    if (controller is _PendingProbeController) {
      expect(controller.token?.isCancelled, isTrue);
      controller.result.complete(
        const ProbedCapabilities(vision: true, documents: true, tools: true),
      );
    }
    await tester.pump();
  });

  for (final dismiss in [false, true]) {
    testWidgets(
      'edit probe ${dismiss ? 'dismissal' : 'Stop'} cancels its token',
      (tester) async {
        container.dispose();
        container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            providerRepoProvider.overrideWithValue(repo),
            providersControllerProvider.overrideWith(
              _PendingProbeController.new,
            ),
            speechCatalogProvider.overrideWith((ref) => Future.value(const [])),
            ocrCatalogProvider.overrideWith((ref) => Future.value(const [])),
          ],
        );
        await repo.upsertModel(
          const ent.Model(
            id: 'm',
            providerId: 'p',
            apiName: 'model-x',
            displayName: 'Model X',
          ),
        );
        await openModels(tester);
        await tester.tap(findTooltip(l10n.modelActionEdit).hitTestable());
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(TextButton, l10n.modelAutoDetect));
        await tester.pump();
        expect(
          find.widgetWithText(TextButton, l10n.actionStop),
          findsOneWidget,
        );
        await tester.tap(
          dismiss
              ? find.widgetWithText(TextButton, l10n.actionCancel)
              : find.widgetWithText(TextButton, l10n.actionStop),
        );
        await tester.pump();
        final controller =
            container.read(providersControllerProvider.notifier)
                as _PendingProbeController;
        expect(controller.token?.isCancelled, isTrue);
        controller.result.complete(
          const ProbedCapabilities(vision: true, documents: true, tools: true),
        );
        await tester.pumpAndSettle();
        if (!dismiss) {
          await tester.tap(find.widgetWithText(TextButton, l10n.actionCancel));
          await tester.pumpAndSettle();
        }
      },
    );
  }

  for (final save in [false, true]) {
    testWidgets('cloud speaker selection persists only after submit ($save)', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(900, 1400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await repo.upsertProvider(
        const ent.Provider(
          id: 'p',
          name: 'Cloud Gateway',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://gateway.example.com',
          keyRef: 'key',
          extraHeaders: {'x-voice-vendor': 'openai'},
        ),
      );
      await repo.upsertModel(
        const ent.Model(
          id: 'm',
          providerId: 'p',
          apiName: 'tts-1',
          displayName: 'Voice Model',
          kind: ModelKind.tts,
        ),
      );
      final settings = SettingsRepo(db);
      await settings.setString(
        'model.m.speakers',
        jsonEncode([
          {
            'name': 'Alloy',
            'voiceId': 'alloy',
            'gender': 'unspecified',
            'description': '',
          },
          {
            'name': 'Echo',
            'voiceId': 'echo',
            'gender': 'unspecified',
            'description': '',
          },
        ]),
      );
      await settings.setString('model.m.speaker.selected', 'alloy');
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const Scaffold(
            body: SingleChildScrollView(child: CloudSpeechModelsSection()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cloud Gateway'));
      await tester.pumpAndSettle();
      await tester.tap(findTooltip(l10n.modelActionEdit));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Echo'));
      await tester.pumpAndSettle();
      expect(await settings.getString('model.m.speaker.selected'), 'alloy');
      await tester.tap(
        save
            ? find.widgetWithText(FilledButton, l10n.actionSave)
            : find.widgetWithText(TextButton, l10n.actionCancel),
      );
      await tester.pumpAndSettle();

      expect(
        await settings.getString('model.m.speaker.selected'),
        save ? 'echo' : 'alloy',
      );
    });
  }
}
