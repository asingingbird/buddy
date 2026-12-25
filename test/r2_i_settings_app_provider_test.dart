import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/settings/cloud_speech_models_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/tag_content_palette.dart';
import 'package:buddy/ui/widgets/form_dialog.dart';
import 'package:buddy/ui/widgets/provider_connection_fields.dart';
import 'package:buddy/ui/widgets/tag_pill.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _ProbeController extends ProvidersController {
  _ProbeController({this.initialProviders = const []});
  final List<ent.Provider> initialProviders;
  ent.Provider? testedProvider;
  String? testedUrl;
  String? testedKey;
  LlmCancelToken? testedToken;
  final pending = Completer<ProviderProbeResult>();
  @override
  Future<ProvidersState> build() async =>
      ProvidersState(providers: initialProviders);
  @override
  Future<ProviderProbeResult> probeDraft({
    required ProviderKind kind,
    required String apiKey,
    String? baseUrl,
    LlmCancelToken? cancelToken,
  }) => pending.future;

  @override
  Future<ProviderProbeResult> probeEdit(
    ent.Provider provider, {
    required String apiKey,
    required String baseUrl,
    LlmCancelToken? cancelToken,
  }) {
    testedProvider = provider;
    testedUrl = baseUrl;
    testedKey = apiKey;
    testedToken = cancelToken;
    return pending.future;
  }
}

void main() {
  testWidgets('missing model refs do not expose opaque ids', (tester) async {
    final controller = _ProbeController();
    final container = ProviderContainer(
      overrides: [providersControllerProvider.overrideWith(() => controller)],
    );
    addTearDown(container.dispose);
    await container.read(providersControllerProvider.future);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        Consumer(
          builder: (context, ref, _) =>
              Text(modelDisplayName(ref, '1743000/1743999')),
        ),
      ),
    );

    expect(find.text('1743000/1743999'), findsNothing);
    expect(find.text('Removed model'), findsOneWidget);
  });
  test(
    'Browse refuses a missing key instead of claiming an empty catalog',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
        ],
      );
      addTearDown(container.dispose);
      await container.read(providersControllerProvider.future);
      const provider = ent.Provider(
        id: 'p',
        name: 'Provider',
        kind: ProviderKind.openai,
        baseUrl: 'https://example.com',
        keyRef: 'missing',
      );

      final result = container
          .read(providersControllerProvider.notifier)
          .fetchModels(provider);

      await expectLater(
        result,
        throwsA(
          isA<LlmError>().having(
            (error) => error.kind,
            'kind',
            LlmErrorKind.authMissing,
          ),
        ),
      );
    },
  );
  for (final cancel in [false, true]) {
    testWidgets(
      'probe ${cancel ? 'completion after Cancel is safe' : 'failure releases spinner'}',
      (tester) async {
        final controller = _ProbeController();
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            providersControllerProvider.overrideWith(() => controller),
          ],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          l10nProviderHost(container, const ProvidersScreen()),
        );
        await tester.pump(const Duration(seconds: 1));
        await tester.tap(find.byIcon(AppIcons.add).first);
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.text('Add provider').last);
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.text('Test connection'));
        await tester.pump();

        if (cancel) {
          await tester.tap(find.text('Cancel'));
          await tester.pump(const Duration(milliseconds: 400));
        }
        controller.pending.completeError(
          StateError('malformed probe response'),
        );
        await tester.pump(const Duration(milliseconds: 400));

        expect(tester.takeException(), isNull);
        if (!cancel) {
          expect(
            tester
                .widget<OutlinedButton>(
                  find.widgetWithText(OutlinedButton, 'Test connection'),
                )
                .onPressed,
            isNotNull,
          );
          // A failed test shows the shared error panel (XC-02) with a
          // localized message, never the raw exception.
          expect(find.text('Something went wrong.'), findsOneWidget);
          expect(find.textContaining('malformed probe response'), findsNothing);
        }
      },
    );
  }

  for (final surface in ['language', 'cloud']) {
    for (final editing in [false, true]) {
      testWidgets(
        '$surface ${editing ? 'Edit' : 'Add'} security refusal preserves all draft fields',
        (tester) async {
          final db = AppDatabase(NativeDatabase.memory());
          final provider = ent.Provider(
            id: 'p',
            name: 'Provider',
            kind: ProviderKind.openAiCompatible,
            baseUrl: 'https://example.test',
            keyRef: 'key',
            extraHeaders: surface == 'cloud'
                ? {'x-voice-vendor': 'openai'}
                : {},
          );
          final controller = _ProbeController(initialProviders: [provider]);
          final c = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              providersControllerProvider.overrideWith(() => controller),
              ocrCatalogProvider.overrideWith((ref) async => const []),
              speechCatalogProvider.overrideWith((ref) async => const []),
            ],
          );
          addTearDown(() async {
            c.dispose();
            await db.close();
          });
          await c.read(providerRepoProvider).upsertProvider(provider);
          await c.read(providersControllerProvider.future);
          await tester.binding.setSurfaceSize(const Size(1000, 1800));
          addTearDown(() => tester.binding.setSurfaceSize(null));
          final l10n = await AppLocalizations.delegate.load(const Locale('en'));
          final screen = surface == 'language'
              ? const ProvidersScreen()
              : const Scaffold(body: CloudSpeechModelsSection());
          await tester.pumpWidget(l10nProviderHost(c, screen));
          await tester.pumpAndSettle();
          if (editing) {
            await tester.tap(find.text(provider.name));
            await tester.pumpAndSettle();
            await tester.tap(
              find.widgetWithText(TextButton, l10n.providerEdit).first,
            );
          } else if (surface == 'cloud') {
            await tester.tap(find.text(l10n.settingsVoiceAddCloudProvider));
          } else {
            await tester.tap(find.byIcon(AppIcons.add).first);
            await tester.pumpAndSettle();
            await tester.tap(find.text(l10n.providerAdd).last);
          }
          await tester.pumpAndSettle();
          final fields = tester.widget<ProviderConnectionFields>(
            find.byType(ProviderConnectionFields),
          );
          fields.name.text = 'Keep my draft';
          fields.apiKey.text = 'keep-secret';
          fields.baseUrl.text = 'HTTP:///192.168.1.2/v1';
          fields.onChanged?.call();
          await tester.pump();
          await tester.tap(
            find.widgetWithText(
              FilledButton,
              editing ? l10n.actionSave : l10n.actionAdd,
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byType(FormDialog), findsOneWidget);
          expect(fields.name.text, 'Keep my draft');
          expect(fields.apiKey.text, 'keep-secret');
          expect(fields.baseUrl.text, 'HTTP:///192.168.1.2/v1');
          // The toast says the whole refusal, which has no short text
          // (owner, 2026-11-14, owner requests item 2); so does the centre.
          expect(find.text(l10n.endpointInsecureRefused), findsOneWidget);
          expect(
            c.read(notificationServiceProvider).first.message,
            l10n.endpointInsecureRefused,
          );
          await tester.tap(find.widgetWithText(TextButton, l10n.actionCancel));
          await tester.pumpAndSettle();
        },
      );
    }
  }

  testWidgets('cloud Add tests unsaved vendor fields and Stop cancels', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final controller = _ProbeController();
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providersControllerProvider.overrideWith(() => controller),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    await c.read(providersControllerProvider.future);
    await tester.pumpWidget(
      l10nProviderHost(c, const CloudSpeechModelsSection(), scaffold: true),
    );
    await tester.pumpAndSettle();
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    await tester.tap(find.text(l10n.settingsVoiceAddCloudProvider));
    await tester.pumpAndSettle();
    final fields = tester.widget<ProviderConnectionFields>(
      find.byType(ProviderConnectionFields),
    );
    fields.apiKey.text = 'unsaved-key';
    fields.baseUrl.text = 'http://localhost:8123/v1';
    await tester.tap(find.text(l10n.providerTestConnection));
    await tester.pump();
    expect(controller.testedKey, 'unsaved-key');
    expect(controller.testedUrl, 'http://localhost:8123/v1');
    expect(controller.testedProvider!.extraHeaders['x-voice-vendor'], 'openai');
    expect(await c.read(providerRepoProvider).allProviders(), isEmpty);
    final stop = find.widgetWithText(OutlinedButton, l10n.actionStop);
    expect(stop, findsOneWidget);
    // The Stop covers the hidden button, which keeps its box.
    expect(find.text(l10n.providerTestConnection).hitTestable(), findsNothing);
    await tester.tap(stop);
    await tester.pump();
    expect(controller.testedToken!.isCancelled, isTrue);
    expect(
      find.widgetWithText(OutlinedButton, l10n.providerTestConnection),
      findsOneWidget,
    );
    expect(find.widgetWithText(OutlinedButton, l10n.actionStop), findsNothing);
    controller.pending.complete(const ProviderProbeResult(ok: true));
    await tester.pump();
    expect(find.text(l10n.providerTestConnected), findsNothing);
    await tester.tap(find.widgetWithText(TextButton, l10n.actionCancel));
    await tester.pumpAndSettle();
  });

  testWidgets('Add model persists the manual context window and provenance', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ocrCatalogProvider.overrideWith((ref) async => const []),
        speechCatalogProvider.overrideWith((ref) async => const []),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    final repo = c.read(providerRepoProvider);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'Context provider',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.test',
        keyRef: 'k',
      ),
    );
    await c.read(providersControllerProvider.future);
    await tester.binding.setSurfaceSize(const Size(1000, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(l10nProviderHost(c, const ProvidersScreen()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Context provider'));
    await tester.pumpAndSettle();
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    await tester.tap(find.widgetWithText(TextButton, l10n.providerModel));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, l10n.modelDisplayName),
      'Context model',
    );
    final api = find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.labelText == l10n.modelApiName,
    );
    await tester.enterText(api, 'unknown-model');
    final window = find.byWidgetPredicate(
      (w) =>
          w is TextField &&
          w.decoration?.labelText == l10n.modelContextWindowOpt,
    );
    await tester.enterText(window, '64000');
    await tester.tap(find.widgetWithText(FilledButton, l10n.actionAdd));
    await tester.pumpAndSettle();
    final saved = (await repo.allModels()).singleWhere(
      (m) => m.apiName == 'unknown-model',
    );
    expect(saved.caps.contextWindow, 64000);
    expect(
      saved.caps.capabilityProvenance['contextWindow']?.source,
      CapabilitySource.manual,
    );
  });

  for (final surface in ['language', 'cloud']) {
    testWidgets(
      '$surface removal error uses the removal verb without an uncaught future',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        final provider = ent.Provider(
          id: 'p',
          name: 'Fail removal',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://example.test',
          keyRef: 'k',
          extraHeaders: surface == 'cloud' ? {'x-voice-vendor': 'openai'} : {},
        );
        final controller = _RemovalController(initialProviders: [provider]);
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            providersControllerProvider.overrideWith(() => controller),
            ocrCatalogProvider.overrideWith((ref) async => const []),
            speechCatalogProvider.overrideWith((ref) async => const []),
          ],
        );
        addTearDown(() async {
          c.dispose();
          await db.close();
        });
        await c.read(providerRepoProvider).upsertProvider(provider);
        await c.read(providersControllerProvider.future);
        final screen = surface == 'language'
            ? const ProvidersScreen()
            : const CloudSpeechModelsSection();
        await tester.pumpWidget(
          l10nProviderHost(c, screen, scaffold: surface != 'language'),
        );
        await tester.pumpAndSettle();
        final l10n = await AppLocalizations.delegate.load(const Locale('en'));
        await tester.tap(find.text(provider.name));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(TextButton, l10n.providerRemove));
        await tester.pumpAndSettle();
        await tester.tap(
          find.widgetWithText(FilledButton, l10n.providerRemove),
        );
        await tester.pumpAndSettle();
        expect(find.text(l10n.providerRemoveFailed), findsOneWidget);
        expect(find.text(l10n.providerUpdateFailed), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final surface in ['language', 'cloud']) {
    testWidgets(
      '$surface model removal that fails says so and brings the model back',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        final repo = _FailingModelRemovalRepo(db);
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            providerRepoProvider.overrideWithValue(repo),
            ocrCatalogProvider.overrideWith((ref) async => const []),
            speechCatalogProvider.overrideWith((ref) async => const []),
          ],
        );
        addTearDown(() async {
          c.dispose();
          await db.close();
        });
        await repo.upsertProvider(
          ent.Provider(
            id: 'p',
            name: 'Fail removal',
            kind: ProviderKind.openAiCompatible,
            baseUrl: 'https://example.test',
            keyRef: 'k',
            extraHeaders: surface == 'cloud'
                ? {'x-voice-vendor': 'openai'}
                : {},
          ),
        );
        await repo.upsertModel(
          ent.Model(
            id: 'm',
            providerId: 'p',
            apiName: surface == 'cloud' ? 'tts-1' : 'chat-model',
            displayName: 'Doomed model',
            kind: surface == 'cloud' ? ModelKind.tts : ModelKind.chat,
          ),
        );
        await c.read(providersControllerProvider.future);
        final screen = surface == 'language'
            ? const ProvidersScreen()
            : const CloudSpeechModelsSection();
        await tester.pumpWidget(
          l10nProviderHost(c, screen, scaffold: surface != 'language'),
        );
        await tester.pumpAndSettle();
        final l10n = await AppLocalizations.delegate.load(const Locale('en'));
        await tester.tap(find.text('Fail removal'));
        await tester.pumpAndSettle();
        final remove = findTooltip(l10n.modelActionRemove);
        await tester.tap(remove);
        await tester.pumpAndSettle();
        expect(remove, findsNothing, reason: 'the row waits for its Undo');
        expect(find.text(l10n.removalItemRemoved), findsOneWidget);
        // The Undo toast closes, so the removal is written, and that fails.
        c.read(notificationServiceProvider.notifier).hideToast();
        await tester.pumpAndSettle();
        expect(repo.removalAttempts, 1);
        expect(find.text(l10n.modelRemoveFailed), findsOneWidget);
        expect(remove, findsOneWidget, reason: 'the model is back');
        expect(tester.takeException(), isNull);
      },
    );
  }

  // REG-225: the list reload a removal runs before its Undo toast fails (a
  // locked database). The removal says so, a retry works, and no later
  // refresh hides the stored item.
  group('a removal whose list reload fails', () {
    late AppDatabase db;
    late _FailingReloadRepo repo;
    late ProviderContainer c;
    late AppLocalizations l10n;
    const name = 'Locked database';

    Future<void> open(
      WidgetTester tester, {
      bool cloud = false,
      bool expand = true,
    }) async {
      db = AppDatabase(NativeDatabase.memory());
      repo = _FailingReloadRepo(db);
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providerRepoProvider.overrideWithValue(repo),
          ocrCatalogProvider.overrideWith((ref) async => const []),
          speechCatalogProvider.overrideWith((ref) async => const []),
        ],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      await repo.upsertProvider(
        ent.Provider(
          id: 'p',
          name: name,
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://example.test',
          keyRef: 'k',
          extraHeaders: cloud ? {'x-voice-vendor': 'openai'} : {},
        ),
      );
      await repo.upsertModel(
        ent.Model(
          id: 'm',
          providerId: 'p',
          apiName: cloud ? 'tts-1' : 'chat-model',
          displayName: 'Kept model',
          kind: cloud ? ModelKind.tts : ModelKind.chat,
        ),
      );
      await c.read(providersControllerProvider.future);
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          cloud ? const CloudSpeechModelsSection() : const ProvidersScreen(),
          scaffold: cloud,
        ),
      );
      await tester.pumpAndSettle();
      l10n = await AppLocalizations.delegate.load(const Locale('en'));
      if (expand) {
        await tester.tap(find.text(name));
        await tester.pumpAndSettle();
      }
    }

    // Any later change reloads the list, as adding a tag does.
    Future<void> laterRefresh(WidgetTester tester) async {
      c.read(notificationServiceProvider.notifier).hideToast();
      await c
          .read(providersControllerProvider.notifier)
          .createTag('Later', TagContentPalette.providerChoices.first);
      await tester.pumpAndSettle();
    }

    for (final cloud in [false, true]) {
      testWidgets('a ${cloud ? 'cloud-speech' : 'language'} model', (
        tester,
      ) async {
        await open(tester, cloud: cloud);
        final remove = findTooltip(l10n.modelActionRemove);
        repo.failReads = true;
        await tester.tap(remove);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text(l10n.modelRemoveFailed), findsOneWidget);
        expect(remove, findsOneWidget);
        repo.failReads = false;
        await laterRefresh(tester);
        expect(remove, findsOneWidget, reason: 'still stored, so still shown');
        await tester.tap(remove);
        await tester.pumpAndSettle();
        expect(find.text(l10n.removalItemRemoved), findsOneWidget);
        expect(remove, findsNothing);
        c.read(notificationServiceProvider.notifier).hideToast();
        await tester.pumpAndSettle();
        expect(await repo.allModels(), isEmpty);
      });
    }

    testWidgets('a provider', (tester) async {
      await open(tester);
      Future<void> removeProvider() async {
        await tester.tap(find.widgetWithText(TextButton, l10n.providerRemove));
        await tester.pumpAndSettle();
        await tester.tap(
          find.widgetWithText(FilledButton, l10n.providerRemove),
        );
        await tester.pumpAndSettle();
      }

      repo.failReads = true;
      await removeProvider();
      expect(find.text(l10n.providerRemoveFailed), findsOneWidget);
      repo.failReads = false;
      await laterRefresh(tester);
      expect(find.text(name), findsOneWidget);
      await removeProvider();
      expect(find.text(l10n.removalItemRemoved), findsOneWidget);
      expect(find.text(name), findsNothing);
    });

    testWidgets('a tag', (tester) async {
      await open(tester, expand: false);
      await c
          .read(providersControllerProvider.notifier)
          .createTag('Doomed', TagContentPalette.providerChoices.first);
      await tester.tap(findTooltip(l10n.providerManageTags));
      await tester.pumpAndSettle();
      // The tags' × moved into Manage tags' editor sheet (owner, 2026-11-20,
      // PILL-4 B).
      await tester.tap(findTooltip(l10n.providerEditTags));
      await tester.pumpAndSettle();
      final chip = find.widgetWithText(TagPill, 'Doomed');
      Future<void> deleteTag() async {
        await tester.tap(findTooltip(l10n.deleteNamed('Doomed')));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, l10n.actionDelete));
        await tester.pumpAndSettle();
      }

      repo.failReads = true;
      await deleteTag();
      expect(tester.takeException(), isNull);
      expect(find.text(l10n.removalTagFailed), findsOneWidget);
      repo.failReads = false;
      await laterRefresh(tester);
      expect(chip, findsOneWidget);
      await deleteTag();
      expect(find.text(l10n.historyItemDeleted), findsOneWidget);
      expect(chip, findsNothing);
    });
  });
}

class _RemovalController extends _ProbeController {
  _RemovalController({super.initialProviders});
  @override
  Future<void> deleteProvider(ent.Provider provider) async =>
      throw StateError('keychain unavailable');
}

class _FailingModelRemovalRepo extends ProviderRepo {
  _FailingModelRemovalRepo(super.db);
  var removalAttempts = 0;
  @override
  Future<void> deleteModel(String id) async {
    removalAttempts++;
    throw StateError('database unavailable');
  }
}

/// A provider list that can't be read back while [failReads] is set.
class _FailingReloadRepo extends ProviderRepo {
  _FailingReloadRepo(super.db);
  var failReads = false;
  @override
  Future<List<ent.Model>> allModels() async {
    if (failReads) throw StateError('database is locked');
    return super.allModels();
  }
}
