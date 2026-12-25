import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart' show LlmError, LlmErrorKind;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Keys implements SecureKeyStore {
  @override
  Future<void> write(String keyRef, String secret) async {}
  @override
  Future<String?> read(String keyRef) async => null;
  @override
  Future<void> delete(String keyRef) async {}
  @override
  Future<bool> has(String keyRef) async => false;
}

class _Store extends AttachmentStore {
  _Store(super.db);
  final pinned = <String>[];
  @override
  Future<void> incRef(String id) async => pinned.add(id);
  @override
  Future<void> decRef(String id) async {}
}

class _Images extends ImageService {
  _Images(AppDatabase db, AttachmentStore store)
    : super(
        backends: const {},
        providers: ProviderRepo(db),
        keys: _Keys(),
        attachments: store,
      );
  final events = StreamController<ImageServiceEvent>.broadcast();
  final started = Completer<void>();
  bool nullCapabilities = false;
  @override
  Future<ImageCapabilities?> capabilitiesFor(String modelRef) async =>
      nullCapabilities ? null : const ImageCapabilities();
  @override
  Stream<ImageServiceEvent> generate(
    ImageRequest req, {
    LlmCancelToken? cancel,
  }) {
    started.complete();
    return events.stream;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late ProviderContainer container;
  late _Images images;
  late _Store store;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    store = _Store(db);
    images = _Images(db, store);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(store),
        imageServiceProvider.overrideWithValue(images),
      ],
    );
  });
  tearDown(() async {
    await pumpEventQueue();
    container.dispose();
    await images.events.close();
    await db.close();
  });

  for (final action in ['remove', 'replace', 'new', 'open']) {
    test('mask clears when $action changes its canvas context', () async {
      final ctl = container.read(drawControllerProvider.notifier);
      final reference = ReferenceImage(
        bytes: Uint8List.fromList([1]),
        mime: 'image/png',
      );
      ctl.addReference(reference);
      ctl.setMask(Uint8List.fromList([2]));
      switch (action) {
        case 'remove':
          ctl.removeReference(0);
        case 'replace':
          ctl.replaceReference(0, reference);
        case 'new':
          ctl.newCanvas();
        case 'open':
          await ctl.openSession('other');
      }
      expect(container.read(drawControllerProvider).draft.mask, isNull);
    });
  }

  test('Stop retains a late image on the same canvas and in history', () async {
    final ctl = container.read(drawControllerProvider.notifier);
    unawaited(ctl.setModel('p/image'));
    ctl.setPrompt('cat');
    final sessionId = ctl.currentSessionId;
    final run = ctl.generate();
    await images.started.future;
    ctl.stop();
    images.events.add(
      const ImageSaved(SavedImage(fileId: 'paid', mime: 'image/png', index: 0)),
    );
    await images.events.close();
    await run;
    final attempt = container.read(drawControllerProvider).attempts.single;
    expect(attempt.candidates.single.fileId, 'paid');
    expect(attempt.failure, isNull);
    expect(
      (await container.read(drawingsRepoProvider).forSession(sessionId))
          .single
          .attachmentId,
      'paid',
    );
    expect(store.pinned, contains('paid'));
  });

  Future<void> seedPin() async {
    final repo = container.read(providerRepoProvider);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'P',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.com',
        keyRef: 'k',
      ),
    );
    for (final id in ['image', 'edited']) {
      await repo.upsertModel(
        ent.Model(
          id: id,
          providerId: 'p',
          apiName: id,
          displayName: id,
          kind: ModelKind.image,
          caps: const ent.ModelCapabilities(imageGen: true),
        ),
      );
    }
    await container.read(providersControllerProvider.future);
    await container.read(agentRegistryProvider.future);
    await container
        .read(agentsProvider.notifier)
        .save(
          const Agent(
            id: 'd',
            name: 'Draw',
            surface: AgentSurface.draw,
            modelRef: 'p/image',
          ),
        );
  }

  testWidgets(
    'REG-121.6 Retry reports unresolved replacement without dispatch',
    (tester) async {
      late DrawController ctl;
      await tester.runAsync(() async {
        await seedPin();
        ctl = container.read(drawControllerProvider.notifier);
        await pumpEventQueue();
        await ctl.restoreModel('p/image');
      });
      images.nullCapabilities = true;
      ctl.state = ctl.state.copyWith(
        attempts: [
          const DrawAttempt(
            id: 'missing-model',
            request: ImageRequest(modelRef: 'p/deleted', prompt: 'cat'),
            failure: DrawInterrupted(),
          ),
        ],
      );
      late Future<void> retry;
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          Scaffold(
            body: FilledButton(
              onPressed: () {
                retry = ctl.regenerate(ctl.state.attempts.single);
              },
              child: const Text('Retry'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.text('Retry'));
        await retry;
      });
      await tester.pumpAndSettle();
      expect(images.started.isCompleted, isFalse);
      expect(ctl.state.attempts.single.versions, isEmpty);
      expect(
        find.textContaining('This image model is no longer available.'),
        findsWidgets,
      );
      expect(find.textContaining('Choose another model.'), findsWidgets);
    },
  );

  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets(
      'REG-121.7 output-format remedy does not blame absent references ${locale.languageCode}',
      (tester) async {
        final ctl = container.read(drawControllerProvider.notifier);
        await tester.runAsync(() async {
          await pumpEventQueue();
        });
        ctl.state = ctl.state.copyWith(
          attempts: [
            const DrawAttempt(
              id: 'bad-output',
              request: ImageRequest(modelRef: 'p/m', prompt: 'cat'),
              failure: DrawBackendFailure(
                LlmError(LlmErrorKind.badRequest, 'draw:output-unreadable'),
              ),
            ),
          ],
        );
        await tester.pumpWidget(
          l10nProviderHost(container, const DrawScreen(), locale: locale),
        );
        await tester.pumpAndSettle();
        final l10n = lookupAppLocalizations(locale);
        expect(find.text(l10n.drawOutputUnreadable), findsOneWidget);
        expect(find.text(l10n.drawUnsupportedFormat), findsNothing);
        expect(
          drawFailureLabel(
            l10n,
            const DrawBackendFailure(
              LlmError(LlmErrorKind.unknown, 'draw:image-save'),
            ),
          ),
          l10n.drawImageSaveFailed,
        );
      },
    );
  }

  test(
    'DRAW-15 launch keeps the remembered canvas model over the selected agent pin',
    () async {
      await seedPin();
      await container.read(settingsRepoProvider).setString('draw.agentId', 'd');
      await container
          .read(settingsRepoProvider)
          .setString('draw.modelRef', 'p/edited');
      container.read(drawControllerProvider);
      await container.read(drawAgentIdProvider.notifier).ready;
      await pumpEventQueue();
      expect(container.read(drawControllerProvider).draft.modelRef, 'p/edited');
      expect(container.read(drawAgentIdProvider), 'd');
      expect(
        await container.read(settingsRepoProvider).getString('draw.modelRef'),
        'p/edited',
      );
    },
  );

  test('editing the selected Draw agent applies its changed pin', () async {
    await seedPin();
    await container.read(drawAgentIdProvider.notifier).set('d');
    await container
        .read(agentsProvider.notifier)
        .save(
          const Agent(
            id: 'd',
            name: 'Draw',
            surface: AgentSurface.draw,
            modelRef: 'p/edited',
          ),
        );
    await pumpEventQueue();
    expect(container.read(drawControllerProvider).draft.modelRef, 'p/edited');
  });
}
