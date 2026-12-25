import 'dart:async';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/providers/provider_test_button.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/settings/cloud_speech_models_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:buddy/ui/widgets/form_dialog.dart';
import 'package:buddy/ui/widgets/provider_connection_fields.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

const _provider = ent.Provider(
  id: 'p',
  name: 'Gateway',
  kind: ProviderKind.openAiCompatible,
  baseUrl: 'https://example.test',
  keyRef: 'key',
);

class _Request<T> {
  _Request(this.token);
  final LlmCancelToken token;
  final result = Completer<T>();
}

class _SlowController extends ProvidersController {
  final connections = <_Request<ProviderProbeResult>>[];
  final probes = <_Request<ProbedCapabilities>>[];
  void Function(ProbeProgress)? progress;

  @override
  Future<ProviderProbeResult> probeEdit(
    ent.Provider provider, {
    required String apiKey,
    required String baseUrl,
    LlmCancelToken? cancelToken,
  }) {
    final request = _Request<ProviderProbeResult>(cancelToken!);
    connections.add(request);
    return request.result.future;
  }

  @override
  Future<ProviderProbeResult> probeDraft({
    required ProviderKind kind,
    required String apiKey,
    String? baseUrl,
    LlmCancelToken? cancelToken,
  }) => probeEdit(
    _provider,
    apiKey: apiKey,
    baseUrl: baseUrl ?? '',
    cancelToken: cancelToken,
  );

  @override
  Future<ProbedCapabilities> probeCapabilities(
    ent.Provider provider,
    String modelApiName, {
    ProbeTarget? only,
    void Function(ProbeProgress)? onProgress,
    LlmCancelToken? cancelToken,
  }) {
    progress = onProgress;
    final request = _Request<ProbedCapabilities>(cancelToken!);
    probes.add(request);
    return request.result.future;
  }
}

Future<
  ({ProviderContainer container, ProviderRepo repo, _SlowController controller})
>
_setup() async {
  final db = AppDatabase(NativeDatabase.memory());
  final repo = ProviderRepo(db);
  await repo.upsertProvider(_provider);
  await repo.upsertModel(
    const ent.Model(
      id: 'm',
      providerId: 'p',
      apiName: 'model-x',
      displayName: 'Model X',
      caps: ent.ModelCapabilities(vision: false),
    ),
  );
  final controller = _SlowController();
  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      providerRepoProvider.overrideWithValue(repo),
      providersControllerProvider.overrideWith(() => controller),
      speechCatalogProvider.overrideWith((ref) async => const []),
      ocrCatalogProvider.overrideWith((ref) async => const []),
    ],
  );
  addTearDown(() async {
    container.dispose();
    await db.close();
  });
  await container.read(providersControllerProvider.future);
  return (container: container, repo: repo, controller: controller);
}

void main() {
  testWidgets('language provider Edit keeps Add’s 8 px Test gap', (
    tester,
  ) async {
    final setup = await _setup();
    await tester.pumpWidget(
      l10nProviderHost(setup.container, const ProvidersScreen()),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Gateway'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Edit').hitTestable());
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.byType(ProviderTestButton)).dy -
          tester.getBottomLeft(find.byType(ProviderConnectionFields)).dy,
      8,
    );
  });
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    for (final surface in ['language', 'cloud']) {
      testWidgets(
        '$surface provider Remove repeats its verb in ${locale.languageCode}',
        (tester) async {
          final setup = await _setup();
          await tester.binding.setSurfaceSize(const Size(900, 1400));
          addTearDown(() => tester.binding.setSurfaceSize(null));
          const cloud = ent.Provider(
            id: 'cloud',
            name: 'Cloud gateway',
            kind: ProviderKind.openAiCompatible,
            baseUrl: 'https://example.test',
            keyRef: 'cloud.key',
            extraHeaders: {'x-voice-vendor': 'openai'},
          );
          if (surface == 'cloud') {
            await setup.repo.upsertProvider(cloud);
            setup.container.invalidate(providersControllerProvider);
            await setup.container.read(providersControllerProvider.future);
          }
          final widget = surface == 'language'
              ? const ProvidersScreen()
              : const CloudSpeechModelsSection();
          await tester.pumpWidget(
            l10nProviderHost(
              setup.container,
              widget,
              locale: locale,
              scaffold: surface != 'language',
            ),
          );
          await tester.pumpAndSettle();
          final name = surface == 'cloud' ? cloud.name : _provider.name;
          await tester.tap(find.text(name));
          await tester.pumpAndSettle();
          final l10n = AppLocalizations.of(tester.element(find.text(name)));
          await tester.tap(
            find.widgetWithText(TextButton, l10n.providerRemove),
          );
          await tester.pumpAndSettle();
          expect(find.text(l10n.confirmRemovalTitle(name)), findsOneWidget);
          expect(find.text(l10n.confirmDestructiveProvider), findsOneWidget);
          expect(
            find.widgetWithText(FilledButton, l10n.providerRemove),
            findsOneWidget,
          );
          expect(find.text(l10n.confirmDestructiveTitle(name)), findsNothing);
          await tester.tap(find.widgetWithText(TextButton, l10n.actionCancel));
          await tester.pumpAndSettle();
        },
      );
    }
  }

  testWidgets(
    'Browse Stop cancels and late failure cannot replace Retry result',
    (tester) async {
      final requests = <_Request<List<String>>>[];
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      await tester.pumpWidget(
        l10nHost(
          SizedBox(
            height: 400,
            child: BrowseModelsDialog(
              provider: _provider,
              existing: const {},
              onAdd: (_) async {},
              fetch: (token) {
                final request = _Request<List<String>>(token);
                requests.add(request);
                return request.result.future;
              },
            ),
          ),
          scaffold: true,
        ),
      );
      await tester.pump();
      expect(find.byType(CircleStopButton), findsOneWidget);
      await tester.tap(find.byType(CircleStopButton));
      await tester.pump();
      expect(requests.first.token.isCancelled, isTrue);
      expect(find.text(l10n.actionStopped), findsOneWidget);
      expect(find.text(l10n.modelBrowseEmpty), findsNothing);
      await tester.tap(find.text('Retry'));
      await tester.pump();
      requests.first.result.completeError(
        const LlmError(LlmErrorKind.authInvalid, 'old'),
      );
      await tester.pump();
      expect(find.byType(SharedErrorPanel), findsNothing);
      expect(find.byType(CircleStopButton), findsOneWidget);
      requests.last.result.complete(['new-model']);
      await tester.pumpAndSettle();
      expect(find.text('new-model'), findsOneWidget);
      expect(find.byType(CircleStopButton), findsNothing);
    },
  );

  testWidgets(
    'Browse disposal cancels transport and contains late completion',
    (tester) async {
      final request = _Request<List<String>>(LlmCancelToken());
      LlmCancelToken? transport;
      await tester.pumpWidget(
        l10nHost(
          SizedBox(
            height: 400,
            child: BrowseModelsDialog(
              provider: _provider,
              existing: const {},
              onAdd: (_) async {},
              fetch: (token) {
                transport = token;
                return request.result.future;
              },
            ),
          ),
          scaffold: true,
        ),
      );
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      expect(transport!.isCancelled, isTrue);
      request.result.completeError(StateError('late'));
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Browse retains typed failure and retries the real fetch', (
    tester,
  ) async {
    var attempts = 0;
    const error = LlmError(LlmErrorKind.authInvalid, 'private cause');
    await tester.pumpWidget(
      l10nHost(
        SizedBox(
          height: 400,
          child: BrowseModelsDialog(
            provider: _provider,
            existing: const {},
            onAdd: (_) async {},
            fetch: (_) async {
              if (++attempts == 1) throw error;
              return ['recovered-model'];
            },
          ),
        ),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<SharedErrorPanel>(find.byType(SharedErrorPanel)).error,
      same(error),
    );
    expect(find.textContaining('private cause'), findsNothing);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.text('recovered-model'), findsOneWidget);
  });

  testWidgets('Test Stop allows another run and discards the first result', (
    tester,
  ) async {
    final setup = await _setup();
    final key = TextEditingController(text: 'secret');
    final url = TextEditingController(text: _provider.baseUrl);
    addTearDown(key.dispose);
    addTearDown(url.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        setup.container,
        Scaffold(
          body: ProviderTestButton(
            provider: _provider,
            apiKey: key,
            baseUrl: url,
          ),
        ),
      ),
    );
    await tester.tap(find.text('Test connection'));
    await tester.pump();
    final first = setup.controller.connections.single;
    await tester.tap(find.widgetWithText(OutlinedButton, 'Stop'));
    await tester.pump();
    expect(first.token.isCancelled, isTrue);
    await tester.tap(find.text('Test connection'));
    await tester.pump();
    first.result.complete(
      const FailedProviderProbe(LlmError(LlmErrorKind.authInvalid, 'old')),
    );
    await tester.pump();
    expect(find.widgetWithText(OutlinedButton, 'Stop'), findsOneWidget);
    expect(find.byType(SharedErrorPanel), findsNothing);
    setup.controller.connections.last.result.complete(
      const ProviderProbeResult(ok: true),
    );
    await tester.pumpAndSettle();
    expect(find.text('Connected'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'Stop'), findsNothing);
  });

  testWidgets('Test input edits and disposal cancel pending requests', (
    tester,
  ) async {
    final setup = await _setup();
    final key = TextEditingController(text: 'secret');
    final url = TextEditingController(text: _provider.baseUrl);
    addTearDown(key.dispose);
    addTearDown(url.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        setup.container,
        Scaffold(
          body: ProviderTestButton(
            provider: _provider,
            apiKey: key,
            baseUrl: url,
          ),
        ),
      ),
    );
    await tester.tap(find.text('Test connection'));
    await tester.pump();
    final first = setup.controller.connections.single;
    url.selection = const TextSelection(baseOffset: 0, extentOffset: 5);
    key.selection = const TextSelection.collapsed(offset: 2);
    await tester.pump();
    expect(first.token.isCancelled, isFalse);
    expect(find.widgetWithText(OutlinedButton, 'Stop'), findsOneWidget);
    url.text = 'https://replacement.test';
    await tester.pump();
    expect(first.token.isCancelled, isTrue);
    first.result.complete(const ProviderProbeResult(ok: true));
    await tester.pump();
    expect(find.text('Connected'), findsNothing);
    await tester.tap(find.text('Test connection'));
    await tester.pump();
    final second = setup.controller.connections.last;
    await tester.pumpWidget(const SizedBox.shrink());
    expect(second.token.isCancelled, isTrue);
    second.result.completeError(StateError('late failure'));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  for (final add in [false, true]) {
    testWidgets(
      '${add ? 'Add' : 'Edit'} model Stop owns a restart and dismissal',
      (tester) async {
        final setup = await _setup();
        await tester.binding.setSurfaceSize(const Size(900, 1400));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final l10n = await AppLocalizations.delegate.load(const Locale('en'));
        await tester.pumpWidget(
          l10nProviderHost(setup.container, const ProvidersScreen()),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Gateway'));
        await tester.pumpAndSettle();
        if (add) {
          await tester.tap(find.widgetWithText(TextButton, l10n.providerModel));
        } else {
          await tester.tap(findTooltip(l10n.modelActionEdit).hitTestable());
        }
        await tester.pumpAndSettle();
        if (add) {
          await tester.enterText(
            find.widgetWithText(TextField, 'API name'),
            'model-x',
          );
          await tester.pump();
        }
        await tester.tap(find.widgetWithText(TextButton, l10n.modelAutoDetect));
        await tester.pump();
        final first = setup.controller.probes.single;
        await tester.tap(find.widgetWithText(TextButton, l10n.actionStop));
        await tester.pump();
        expect(first.token.isCancelled, isTrue);
        await tester.tap(
          findTooltip(l10n.modelAutoDetectOne(l10n.modelCapVision)),
        );
        await tester.pump();
        final second = setup.controller.probes.last;
        first.result.complete(
          const ProbedCapabilities(
            vision: true,
            documents: true,
            tools: true,
            probed: {ProbeTarget.vision},
          ),
        );
        await tester.pump();
        expect(find.text(l10n.modelAutoDetect), findsOneWidget);
        expect(second.token.isCancelled, isFalse);
        expect(find.widgetWithText(TextButton, l10n.actionStop), findsNothing);
        await tester.tap(find.byType(CircleStopButton));
        await tester.pump();
        expect(second.token.isCancelled, isTrue);
        expect(find.byType(CircleStopButton), findsNothing);
        await tester.tap(find.widgetWithText(TextButton, l10n.actionCancel));
        await tester.pumpAndSettle();
        expect(second.token.isCancelled, isTrue);
        second.result.completeError(
          const LlmError(LlmErrorKind.network, 'late'),
        );
        await tester.pump();
        expect((await setup.repo.modelsFor('p')).single.caps.vision, isFalse);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final add in [false, true]) {
    testWidgets(
      '${add ? 'Add' : 'Edit'} model shows Display name, then API name',
      (tester) async {
        final setup = await _setup();
        await tester.binding.setSurfaceSize(const Size(900, 1400));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final l10n = await AppLocalizations.delegate.load(const Locale('en'));
        await tester.pumpWidget(
          l10nProviderHost(setup.container, const ProvidersScreen()),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Gateway'));
        await tester.pumpAndSettle();
        await tester.tap(
          add
              ? find.widgetWithText(TextButton, l10n.providerModel)
              : findTooltip(l10n.modelActionEdit).hitTestable(),
        );
        await tester.pumpAndSettle();
        final labels = tester
            .widgetList<TextField>(
              find.descendant(
                of: find.byType(FormDialog),
                matching: find.byType(TextField),
              ),
            )
            .map((f) => f.decoration?.labelText)
            .take(2)
            .toList();
        expect(labels, [l10n.modelDisplayName, 'API name']);
        final nameField = find.widgetWithText(TextField, l10n.modelDisplayName);
        await tester.enterText(nameField, '   ');
        await tester.pump();
        expect(find.text(l10n.modelDisplayNameRequired), findsOneWidget);
        expect(
          tester.widget<FormDialog>(find.byType(FormDialog)).submitEnabled,
          isFalse,
        );
        if (add) {
          await tester.enterText(
            find.widgetWithText(TextField, l10n.modelApiName),
            'model-x',
          );
        }
        await tester.enterText(nameField, 'Readable model');
        await tester.pump();
        expect(find.text(l10n.modelDisplayNameRequired), findsNothing);
        expect(
          tester.widget<FormDialog>(find.byType(FormDialog)).submitEnabled,
          isTrue,
        );
      },
    );
  }

  testWidgets('Edit probe changing API name invalidates the old verdict', (
    tester,
  ) async {
    final setup = await _setup();
    await tester.binding.setSurfaceSize(const Size(900, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    await tester.pumpWidget(
      l10nProviderHost(setup.container, const ProvidersScreen()),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Gateway'));
    await tester.pumpAndSettle();
    await tester.tap(findTooltip(l10n.modelActionEdit).hitTestable());
    await tester.pumpAndSettle();
    await tester.tap(findTooltip(l10n.modelAutoDetectOne(l10n.modelCapVision)));
    await tester.pump();
    final request = setup.controller.probes.single;
    await tester.enterText(
      find.widgetWithText(TextField, 'API name'),
      'other-model',
    );
    await tester.pump();
    expect(request.token.isCancelled, isTrue);
    request.result.complete(
      const ProbedCapabilities(
        vision: true,
        documents: true,
        tools: true,
        probed: {ProbeTarget.vision},
      ),
    );
    await tester.pump();
    await tester.tap(
      find.widgetWithText(FilledButton, l10n.providerSubmitSave),
    );
    await tester.pumpAndSettle();
    final saved = (await setup.repo.modelsFor('p')).single;
    expect(saved.apiName, 'other-model');
    expect(saved.caps.vision, isFalse);
  });
}
