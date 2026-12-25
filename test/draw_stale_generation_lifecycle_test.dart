import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart'
    show LlmError, LlmErrorKind, ProviderKind;
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_history_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/fault_injection.dart';
import 'support/l10n_host.dart';

/// A generation belongs to its drawing, as a Chat reply belongs to its chat
/// (owner, 2026-11-30, DRAW-47 A): opening another drawing or New canvas
/// leaves it running, its picture is saved to the drawing it was made for
/// (which appears in History once it has its first picture), and reopening
/// that drawing shows the card still generating, with Stop, or finished.
/// Only Stop, or deleting that drawing, cancels it.
///
/// The picture must still never appear on the canvas that replaced its
/// drawing: both halves are pinned here, the card on the right drawing and
/// the row in the right session.
///
/// Every interleaving is driven by hand through [ScriptedStream], because this
/// reproduces only when the generation resumes AFTER the canvas changed.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late AttachmentStore store;
  late _ScriptedImages images;
  late ProviderContainer container;
  late Directory root;
  var disposed = false;

  setUp(() {
    disposed = false;
    root = Directory.systemTemp.createTempSync('draw_lifecycle');
    PathProviderPlatform.instance = _FakePathProvider(root.path);
    db = AppDatabase(NativeDatabase.memory());
    store = AttachmentStore(db);
    images = _ScriptedImages(db, store);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        imageServiceProvider.overrideWithValue(images),
      ],
    );
  });

  tearDown(() async {
    // `build()` starts a fire-and-forget preference load; let it land before the
    // container goes away so its `ref` is still alive.
    await pumpMicrotasks();
    if (!disposed) container.dispose();
    await db.close();
    root.deleteSync(recursive: true);
  });

  DrawController controller() =>
      container.read(drawControllerProvider.notifier);
  DrawState state() => container.read(drawControllerProvider);
  DrawingsRepo drawings() => container.read(drawingsRepoProvider);

  final png = Uint8List.fromList(List<int>.generate(64, (i) => i));

  /// Starts a generation and parks it before the first candidate arrives.
  Future<Future<void>> startParkedGeneration() async {
    final ctl = controller();
    unawaited(ctl.setModel('p1/m1'));
    ctl.setPrompt('a cat');
    await pumpMicrotasks();
    final generating = ctl.generate();
    await images.script.listened;
    return Future.value(generating);
  }

  /// Seeds a saved Draw session so `openSession` has something to load.
  ///
  /// The drawing id is derived from the session id: the id is the table's
  /// primary key, so a fixed one silently collides the moment a test seeds two
  /// sessions.
  Future<void> seedSession(String id, String prompt) async {
    final fileId = await store.save(bytes: png, mime: 'image/png');
    await store.incRef(fileId);
    await drawings().insert(
      Drawing(
        id: '$id-900.0',
        sessionId: id,
        prompt: prompt,
        modelRef: 'p1/m1',
        attachmentId: fileId,
        createdAt: 900,
        size: 'auto',
        request: {'prompt': prompt, 'n': 1},
      ),
    );
  }

  group('a generation left for a new canvas', () {
    test('its candidate never appears on the fresh canvas', () async {
      final generating = await startParkedGeneration();
      expect(state().attempts, hasLength(1));

      controller().newCanvas();
      expect(state().attempts, isEmpty);

      // The abandoned generation produces its image and finishes.
      await images.emitSaved(await images.saveOutput(png));
      await images.script.close();
      await generating;

      expect(
        state().attempts,
        isEmpty,
        reason:
            'an image from the canvas the user left must not appear on the new '
            'one',
      );
      expect(state().generating, isFalse);
    });

    test('its picture is saved to the drawing it was made for', () async {
      final generating = await startParkedGeneration();
      final sessionId = controller().currentSessionId;

      controller().newCanvas();

      final saved = await images.saveOutput(png);
      await images.emitSaved(saved);
      await images.script.close();
      await generating;

      expect(
        [for (final d in await drawings().forSession(sessionId)) d.prompt],
        ['a cat'],
        reason: 'a billed picture is kept, in the drawing it was made for',
      );
      expect(
        (await drawings().forSession(sessionId)).single.attachmentId,
        saved.fileId,
      );
      expect((await store.metadata(saved.fileId))?.refCount, greaterThan(0));
    });

    test('the generation runs on, not cancelled', () async {
      final generating = await startParkedGeneration();
      expect(images.lastCancel!.isCancelled, isFalse);

      controller().newCanvas();

      expect(
        images.lastCancel!.isCancelled,
        isFalse,
        reason: 'only Stop, or deleting its drawing, cancels a generation',
      );
      expect(state().generating, isFalse, reason: 'the new canvas is idle');
      await images.script.close();
      await generating;
    });

    test('its drawing appears in History with its first picture', () async {
      final generating = await startParkedGeneration();
      final sessionId = controller().currentSessionId;
      controller().newCanvas();
      expect(
        (await container.read(
          drawHistoryProvider.future,
        )).map((e) => e.sessionId),
        isNot(contains(sessionId)),
      );

      await images.emitSaved(await images.saveOutput(png));
      await pumpMicrotasks();

      expect(
        (await container.read(
          drawHistoryProvider.future,
        )).map((e) => e.sessionId),
        contains(sessionId),
      );
      await images.script.close();
      await generating;
    });
  });

  group('a generation left for a saved drawing', () {
    test('its candidate does not join the loaded session', () async {
      await seedSession('saved', 'an older drawing');
      final generating = await startParkedGeneration();

      await controller().openSession('saved');
      await pumpMicrotasks();
      expect(state().attempts, hasLength(1));
      expect(state().attempts.single.request.prompt, 'an older drawing');

      await images.emitSaved(await images.saveOutput(png));
      await images.script.close();
      await generating;

      final prompts = state().attempts.map((a) => a.request.prompt).toList();
      expect(prompts, [
        'an older drawing',
      ], reason: 'the loaded session must not gain a card from the one left');
    });

    test(
      'the loaded session is not marked generating by the stale run',
      () async {
        await seedSession('saved', 'an older drawing');
        final generating = await startParkedGeneration();
        await controller().openSession('saved');
        await pumpMicrotasks();

        await images.emitSaved(await images.saveOutput(png));
        await images.script.close();
        await generating;

        expect(
          state().generating,
          isFalse,
          reason: 'a stale finally must not flip the loaded canvas state',
        );
      },
    );

    test('its picture is saved to the drawing it was made for', () async {
      await seedSession('saved', 'an older drawing');
      final generating = await startParkedGeneration();
      final made = controller().currentSessionId;
      await controller().openSession('saved');
      await pumpMicrotasks();
      expect(images.lastCancel!.isCancelled, isFalse);

      final saved = await images.saveOutput(png);
      await images.emitSaved(saved);
      await images.script.close();
      await generating;

      expect(
        (await drawings().forSession(made)).single.attachmentId,
        saved.fileId,
      );
      expect(await drawings().forSession('saved'), hasLength(1));
      expect((await store.metadata(saved.fileId))?.refCount, greaterThan(0));
    });
  });

  group('a generation belongs to its drawing (DRAW-47 A)', () {
    /// Opens [id], generates there and parks the request.
    Future<Future<void>> generateIn(String id) async {
      await controller().openSession(id);
      await pumpMicrotasks();
      return startParkedGeneration();
    }

    test('reopening its drawing shows the card still generating, with '
        'Stop, and the picture lands there', () async {
      await seedSession('first', 'the first drawing');
      await seedSession('second', 'the second drawing');
      final generating = await generateIn('first');

      await controller().openSession('second');
      await pumpMicrotasks();
      expect(state().generating, isFalse);
      expect(state().attempts.single.request.prompt, 'the second drawing');

      await controller().openSession('first');
      await pumpMicrotasks();
      expect(state().generating, isTrue, reason: 'Stop shows again');
      expect(state().attempts.map((a) => a.request.prompt), [
        'the first drawing',
        'a cat',
      ]);
      expect(state().attempts.last.generating, isTrue);

      final saved = await images.saveOutput(png);
      await images.emitSaved(saved);
      await images.script.close();
      await generating;
      expect(state().attempts.last.candidates.single.fileId, saved.fileId);
      expect(state().attempts.last.generating, isFalse);
      expect(state().generating, isFalse);
    });

    test('Stop on the reopened drawing stops its generation', () async {
      await seedSession('first', 'the first drawing');
      await seedSession('second', 'the second drawing');
      final generating = await generateIn('first');
      await controller().openSession('second');
      await controller().openSession('first');
      await pumpMicrotasks();

      controller().stop();

      expect(images.lastCancel!.isCancelled, isTrue);
      expect(state().attempts.last.failure, isA<DrawInterrupted>());
      await images.script.close();
      await generating;
    });

    test('a picture that arrived meanwhile is on its card when its drawing '
        'is reopened', () async {
      await seedSession('first', 'the first drawing');
      await seedSession('second', 'the second drawing');
      final generating = await generateIn('first');
      await controller().openSession('second');
      await pumpMicrotasks();

      final saved = await images.saveOutput(png);
      await images.emitSaved(saved);
      await images.script.close();
      await generating;
      expect(state().attempts.single.request.prompt, 'the second drawing');

      await controller().openSession('first');
      await pumpMicrotasks();
      expect(state().generating, isFalse);
      // Loaded from its stored pictures: the seeded drawing's id orders it
      // after the new card, so the card is found by its prompt.
      final card = state().attempts.singleWhere(
        (a) => a.request.prompt == 'a cat',
      );
      expect(card.candidates.single.fileId, saved.fileId);
      expect(card.generating, isFalse);
    });

    test('a failure meanwhile shows on its card, with Retry, when its '
        'drawing is reopened', () async {
      await seedSession('first', 'the first drawing');
      await seedSession('second', 'the second drawing');
      final generating = await generateIn('first');
      await controller().openSession('second');
      await pumpMicrotasks();

      await images.script.emit(
        const ImageServiceError(LlmError(LlmErrorKind.rateLimited, 'too many')),
      );
      await images.script.close();
      await generating;
      expect(state().attempts.single.request.prompt, 'the second drawing');

      await controller().openSession('first');
      await pumpMicrotasks();
      expect(state().attempts.last.request.prompt, 'a cat');
      expect(state().attempts.last.failure, isA<DrawBackendFailure>());
      expect(state().attempts.last.generating, isFalse);
    });

    test('a drawing opened as its run ends shows the run\'s last picture, '
        'though its rows were read before it', () async {
      container.dispose();
      final drawingsRepo = _ReadThenHeld(db);
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          imageServiceProvider.overrideWithValue(images),
          drawingsRepoProvider.overrideWithValue(drawingsRepo),
        ],
      );
      await seedSession('first', 'the first drawing');
      await seedSession('second', 'the second drawing');
      final generating = await generateIn('first');
      await controller().openSession('second');
      await pumpMicrotasks();

      final read = drawingsRepo.hold('first');
      final opening = controller().openSession('first');
      await read.pending;
      final saved = await images.saveOutput(png);
      await images.emitSaved(saved);
      await images.script.close();
      await generating;
      read.complete(null);
      await opening;
      await pumpMicrotasks();

      final card = state().attempts.singleWhere(
        (a) => a.request.prompt == 'a cat',
      );
      expect(card.candidates.single.fileId, saved.fileId);
      expect(card.generating, isFalse);
    });

    test('deleting its drawing cancels it, and a late picture is not '
        'kept', () async {
      await seedSession('first', 'the first drawing');
      await seedSession('second', 'the second drawing');
      final generating = await generateIn('first');
      await controller().openSession('second');
      await pumpMicrotasks();

      await container.read(drawHistoryProvider.notifier).deleteSession('first');
      expect(images.lastCancel!.isCancelled, isTrue);

      final late = await images.saveOutput(png);
      await images.emitSaved(late);
      await images.script.close();
      await generating;
      expect(await drawings().forSession('first'), isEmpty);
      expect(await store.metadata(late.fileId), isNull);
      expect(state().attempts.single.request.prompt, 'the second drawing');
    });

    test(
      'a new canvas can generate while the drawing left still does',
      () async {
        final first = await startParkedGeneration();
        final firstSession = controller().currentSessionId;
        final firstCancel = images.lastCancel!;
        controller().newCanvas();

        controller().setPrompt('a dog');
        final second = controller().generate();
        await images.scriptAt(1).listened;
        final secondSession = controller().currentSessionId;
        expect(state().generating, isTrue);
        expect(firstCancel.isCancelled, isFalse);

        await images.scriptAt(0).emit(ImageSaved(await images.saveOutput(png)));
        await images.scriptAt(1).emit(ImageSaved(await images.saveOutput(png)));
        await images.scriptAt(0).close();
        await images.scriptAt(1).close();
        await first;
        await second;

        expect(
          [for (final d in await drawings().forSession(firstSession)) d.prompt],
          ['a cat'],
        );
        expect(
          [
            for (final d in await drawings().forSession(secondSession))
              d.prompt,
          ],
          ['a dog'],
        );
        expect(state().attempts.single.request.prompt, 'a dog');
        expect(state().attempts.single.candidates, hasLength(1));
        expect(state().generating, isFalse);
      },
    );
  });

  // BD-DRAW-47 C (owner, 2026-12-01): a drawing with no picture yet (a new
  // canvas) isn't in History, so a failure there while you are elsewhere
  // left nothing behind and said nothing. One notice names its prompt and
  // the reason its card had; nothing is kept. The rest stays as built.
  group('a new drawing whose picture fails while you are elsewhere '
      '(BD-DRAW-47 C)', () {
    const refused = LlmError(LlmErrorKind.contentFiltered, 'blocked');

    /// The error notices raised, in order.
    List<String> errors() => [
      for (final notice in container.read(notificationServiceProvider).reversed)
        if (notice.level == NotificationLevel.error) notice.message,
    ];

    /// The container again, its words in [lang].
    void speak(String lang) {
      container.dispose();
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          imageServiceProvider.overrideWithValue(images),
          appLocalizationsProvider.overrideWithValue(
            lookupAppLocalizations(Locale(lang)),
          ),
        ],
      );
    }

    for (final (lang, said) in [
      (
        'en',
        "Draw couldn't make “a cat”: Blocked by the provider's safety "
            'filter.',
      ),
      ('zh', '画图未能生成“a cat”：已被服务商的安全过滤器拦截。'),
    ]) {
      for (final (left, leave) in <(String, Future<void> Function())>[
        ('New canvas', () async => controller().newCanvas()),
        ('another drawing', () => controller().openSession('saved')),
      ]) {
        test('($lang) left for $left: one notice names its prompt and '
            'the reason, and nothing is kept', () async {
          speak(lang);
          await seedSession('saved', 'an older drawing');
          final generating = await startParkedGeneration();
          final made = controller().currentSessionId;
          await leave();
          await pumpMicrotasks();

          await images.script.emit(const ImageServiceError(refused));
          await images.script.close();
          await generating;
          await pumpMicrotasks();

          final l10n = container.read(appLocalizationsProvider);
          expect(errors(), [said]);
          expect(
            said,
            l10n.drawFailedElsewhere(
              'a cat',
              drawFailureLabel(l10n, const DrawBackendFailure(refused))!,
            ),
          );
          expect(await drawings().forSession(made), isEmpty);
          expect(
            (await container.read(
              drawHistoryProvider.future,
            )).map((e) => e.sessionId),
            isNot(contains(made)),
          );
          expect(
            state().attempts.map((a) => a.request.prompt),
            left == 'New canvas' ? isEmpty : ['an older drawing'],
          );
        });
      }
    }

    test('a retry there that fails while you are elsewhere says so too, '
        'once', () async {
      // Retry asks the card's model, which must be there.
      final repo = container.read(providerRepoProvider);
      await repo.upsertProvider(
        const ent.Provider(
          id: 'p1',
          name: 'P1',
          kind: ProviderKind.openai,
          baseUrl: 'https://example.test',
          keyRef: 'k',
        ),
      );
      await repo.upsertModel(
        const ent.Model(
          id: 'm1',
          providerId: 'p1',
          apiName: 'm1',
          displayName: 'M1',
          caps: ent.ModelCapabilities(imageGen: true),
        ),
      );
      container.invalidate(providersControllerProvider);
      await container.read(providersControllerProvider.future);
      final first = await startParkedGeneration();
      await images.script.emit(const ImageServiceError(refused));
      await images.script.close();
      await first;
      expect(errors(), isEmpty, reason: 'the card on the canvas shows it');

      final retry = controller().regenerate(state().attempts.single);
      await images.scriptAt(1).listened;
      controller().newCanvas();
      await images
          .scriptAt(1)
          .emit(
            const ImageServiceError(
              LlmError(LlmErrorKind.rateLimited, 'later'),
            ),
          );
      await images
          .scriptAt(1)
          .emit(
            const ImageServiceError(
              LlmError(LlmErrorKind.rateLimited, 'later'),
            ),
          );
      await images.scriptAt(1).close();
      await retry;
      await pumpMicrotasks();

      final l10n = container.read(appLocalizationsProvider);
      expect(errors(), [
        l10n.drawFailedElsewhere('a cat', l10n.errorRateLimit),
      ]);
    });

    test('the Draw guide says so, in English and Chinese', () {
      String guide(String lang) => File(
        'website/content/$lang/tools/draw.md',
      ).readAsStringSync().replaceAll('\n', ' ');
      expect(
        guide('en'),
        contains(
          'A new canvas has nothing to open until its first picture '
          'arrives, so if that picture fails meanwhile, a notice says which '
          'prompt failed and why.',
        ),
      );
      expect(
        guide('zh'),
        contains('新画布在第一张图片到达前无法重新打开，因此这张图片在此期间失败时，会显示一条通知，写明哪个提示词失败以及原因。'),
      );
    });

    test('a long prompt is quoted on one line, its first 59 characters '
        'and "…"', () async {
      final ctl = controller();
      unawaited(ctl.setModel('p1/m1'));
      ctl.setPrompt(
        'A red dragon\n\nover a castle at dusk, ${'very ' * 20}detailed',
      );
      await pumpMicrotasks();
      final generating = ctl.generate();
      await images.script.listened;
      ctl.newCanvas();
      await images.script.emit(const ImageServiceError(refused));
      await images.script.close();
      await generating;
      await pumpMicrotasks();

      final l10n = container.read(appLocalizationsProvider);
      expect(errors(), [
        l10n.drawFailedElsewhere(
          'A red dragon over a castle at dusk, very very very very ver…',
          l10n.drawSafetyBlocked,
        ),
      ]);
    });

    test('a failure seen on the canvas isn\'t said when the next picture '
        'there ends with none while you are elsewhere', () async {
      final first = await startParkedGeneration();
      await images.script.emit(const ImageServiceError(refused));
      await images.script.close();
      await first;
      controller().setPrompt('a dog');
      final second = controller().generate();
      await images.scriptAt(1).listened;
      controller().newCanvas();
      await images.scriptAt(1).close();
      await second;
      await pumpMicrotasks();
      expect(errors(), isEmpty);
    });

    test(
      'a failure on the canvas says nothing more: its card shows it',
      () async {
        final generating = await startParkedGeneration();
        await images.script.emit(const ImageServiceError(refused));
        await images.script.close();
        await generating;
        controller().newCanvas();
        await pumpMicrotasks();
        expect(errors(), isEmpty);
      },
    );

    test('a drawing History lists says nothing: reopening it shows the '
        'failure, with Retry', () async {
      await seedSession('first', 'the first drawing');
      await seedSession('second', 'the second drawing');
      await controller().openSession('first');
      await pumpMicrotasks();
      final generating = await startParkedGeneration();
      await controller().openSession('second');
      await pumpMicrotasks();

      await images.script.emit(const ImageServiceError(refused));
      await images.script.close();
      await generating;
      await pumpMicrotasks();
      expect(errors(), isEmpty);

      await controller().openSession('first');
      await pumpMicrotasks();
      expect(state().attempts.last.failure, isA<DrawBackendFailure>());
    });

    test('a picture that arrived before the failure keeps its drawing, '
        'which says nothing', () async {
      final generating = await startParkedGeneration();
      final made = controller().currentSessionId;
      controller().newCanvas();
      await images.emitSaved(await images.saveOutput(png));
      await images.script.emit(const ImageServiceError(refused));
      await images.script.close();
      await generating;
      await pumpMicrotasks();

      expect(errors(), isEmpty);
      expect(await drawings().forSession(made), hasLength(1));
    });

    test('Stop says nothing', () async {
      final generating = await startParkedGeneration();
      controller().stop();
      controller().newCanvas();
      await images.script.close();
      await generating;
      await pumpMicrotasks();
      expect(errors(), isEmpty);
    });
  });

  group('a canvas switch mid-load', () {
    test('the slower session load does not overwrite the newer one', () async {
      // The first session's drawings are held on a gate until the second
      // open has finished: one in-memory database answers in the order it
      // was asked, so without the gate the first load is never the slower.
      container.dispose();
      final drawingsRepo = _GatedDrawings(db);
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          imageServiceProvider.overrideWithValue(images),
          drawingsRepoProvider.overrideWithValue(drawingsRepo),
        ],
      );
      await seedSession('first', 'the first drawing');
      await seedSession('second', 'the second drawing');
      final firstRead = drawingsRepo.hold('first');

      final ctl = controller();
      final slow = ctl.openSession('first');
      await firstRead.pending;
      await ctl.openSession('second');
      expect(state().attempts.single.request.prompt, 'the second drawing');

      firstRead.complete(null);
      await slow;
      await pumpMicrotasks();

      expect(ctl.currentSessionId, 'second');
      expect(state().attempts.single.request.prompt, 'the second drawing');
    });
  });

  group('stop()', () {
    test(
      'cancels the live generation and marks the attempt interrupted',
      () async {
        final generating = await startParkedGeneration();

        controller().stop();

        expect(images.lastCancel!.isCancelled, isTrue);
        expect(state().generating, isFalse);
        expect(
          state().attempts.single.failure,
          isA<DrawInterrupted>(),
          reason: 'a stopped attempt has to keep its Retry affordance',
        );

        await images.script.close();
        await generating;
      },
    );

    test('a candidate that arrived before the stop is kept', () async {
      final generating = await startParkedGeneration();
      await images.emitSaved(await images.saveOutput(png));
      expect(state().attempts.single.candidates, hasLength(1));

      controller().stop();

      expect(
        state().attempts.single.candidates,
        hasLength(1),
        reason: 'a stop is not an undo',
      );
      expect(state().attempts.single.failure, isNull);

      await images.script.close();
      await generating;
    });

    test('stop() on an idle canvas is harmless', () {
      expect(controller().stop, returnsNormally);
      expect(state().generating, isFalse);
    });

    test(
      'Stop preserves an accepted image while its database write finishes',
      () async {
        container.dispose();
        final held = _HeldDrawings(db);
        container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            imageServiceProvider.overrideWithValue(images),
            drawingsRepoProvider.overrideWithValue(held),
          ],
        );
        final generating = await startParkedGeneration();
        final session = controller().currentSessionId;
        final accepted = await images.saveOutput(png);
        final delivered = images.emitSaved(accepted);
        await held.entered.future;
        expect(state().attempts.single.candidates, hasLength(1));
        controller().stop();
        held.release.complete();
        await delivered;
        await images.script.close();
        await generating;
        expect(
          state().attempts.single.candidates.single.fileId,
          accepted.fileId,
        );
        expect(
          (await held.forSession(session)).single.attachmentId,
          accepted.fileId,
        );
        expect(await store.metadata(accepted.fileId), isNotNull);
      },
    );

    test(
      'Stop retains a billed late image but rejects late errors and progress',
      () async {
        final generating = await startParkedGeneration();
        final session = controller().currentSessionId;
        controller().stop();
        expect(images.lastCancel!.isCancelled, isTrue);
        final stopped = state();
        await images.script.emit(
          const ImageServiceError(
            LlmError(LlmErrorKind.authInvalid, 'late error'),
          ),
        );
        await images.script.emit(const ImageServiceProgress(fraction: 0.5));
        expect(state(), same(stopped));
        final late = await images.saveOutput(png);
        await images.emitSaved(late);
        expect(state().attempts.single.failure, isNull);
        final recovered = state();
        await images.script.emit(
          const ImageServiceError(
            LlmError(LlmErrorKind.network, 'late error after image'),
          ),
        );
        await images.script.emit(const ImageServiceProgress(fraction: 1));
        expect(state(), same(recovered));
        await images.script.close();
        await generating;
        expect(state().attempts.single.candidates.single.fileId, late.fileId);
        expect(state().attempts.single.failure, isNull);
        expect(state().generating, isFalse);
        expect(
          (await drawings().forSession(session)).single.attachmentId,
          late.fileId,
        );
        expect(await store.metadata(late.fileId), isNotNull);
      },
    );

    for (final action in ['New', 'History']) {
      test('Stop followed by $action keeps a billed late image in its '
          'drawing', () async {
        if (action == 'History') await seedSession('saved', 'older drawing');
        final generating = await startParkedGeneration();
        final originalSession = controller().currentSessionId;
        controller().stop();
        expect(images.lastCancel!.isCancelled, isTrue);
        switch (action) {
          case 'New':
            controller().newCanvas();
          case 'History':
            await controller().openSession('saved');
        }
        await pumpMicrotasks();
        final afterLeave = state();
        final late = await images.saveOutput(png);
        await images.emitSaved(late);
        await images.script.emit(
          const ImageServiceError(
            LlmError(LlmErrorKind.authInvalid, 'stale error'),
          ),
        );
        await images.script.emit(const ImageServiceProgress(fraction: 1));
        await images.script.close();
        await generating;
        expect(state(), same(afterLeave));
        expect(
          (await drawings().forSession(originalSession)).single.attachmentId,
          late.fileId,
        );
        expect(await store.metadata(late.fileId), isNotNull);
      });
    }

    test(
      'provider disposal cancels transport and cleans late saved output',
      () async {
        final generating = await startParkedGeneration();
        container.dispose();
        disposed = true;
        expect(images.lastCancel!.isCancelled, isTrue);
        final late = await images.saveOutput(png);
        await images.emitSaved(late);
        await images.script.close();
        await generating;
        expect(await store.metadata(late.fileId), isNull);
      },
    );

    testWidgets(
      'Draw generation continues when its screen is hidden or removed',
      (tester) async {
        late Future<void> generating;
        await tester.runAsync(() async {
          unawaited(controller().setModel('p1/m1'));
          controller().setPrompt('a cat');
          await pumpMicrotasks();
          generating = controller().generate();
          await images.script.listened;
        });
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            const TickerMode(enabled: true, child: DrawScreen()),
          ),
        );
        await tester.pump();
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            const TickerMode(enabled: false, child: DrawScreen()),
          ),
        );
        await tester.pump();
        expect(images.lastCancel!.isCancelled, isFalse);
        // A Draw page pushed over the Tools hub is removed when the user
        // leaves it; the controller still owns the billed generation.
        await tester.pumpWidget(
          l10nProviderHost(container, const SizedBox.shrink()),
        );
        await tester.pump();
        expect(images.lastCancel!.isCancelled, isFalse);
        expect(state().generating, isTrue);
        await tester.runAsync(() async {
          await images.script.close();
          await generating;
        });
        expect(state().generating, isFalse);
      },
    );
  });
}

/// The app's drawings repo, but the drawings of a session the test holds are
/// read only once the test opens its [Gate].
class _GatedDrawings extends DrawingsRepo {
  _GatedDrawings(super.db);

  final _gates = <String, Gate<void>>{};

  Gate<void> hold(String sessionId) => _gates[sessionId] = Gate<void>();

  @override
  Future<List<Drawing>> forSession(String sessionId) async {
    await _gates[sessionId]?.future;
    return super.forSession(sessionId);
  }
}

/// The app's drawings repo, but a session the test holds is read at once
/// and handed back only once the test opens its [Gate].
class _ReadThenHeld extends DrawingsRepo {
  _ReadThenHeld(super.db);

  final _gates = <String, Gate<void>>{};

  Gate<void> hold(String sessionId) => _gates[sessionId] = Gate<void>();

  @override
  Future<List<Drawing>> forSession(String sessionId) async {
    final rows = await super.forSession(sessionId);
    await _gates[sessionId]?.future;
    return rows;
  }
}

class _HeldDrawings extends DrawingsRepo {
  _HeldDrawings(super.db);
  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<T> transaction<T>(Future<T> Function() action) =>
      super.transaction(() async {
        if (!entered.isCompleted) {
          entered.complete();
          await release.future;
        }
        return action();
      });
}

/// [ImageService] with the network replaced by a script the test drives.
///
/// Subclassed rather than reimplemented so the controller sees the real type,
/// and only the two methods it calls are overridden.
class _ScriptedImages extends ImageService {
  _ScriptedImages(AppDatabase db, this._store)
    : super(
        backends: const {},
        providers: ProviderRepo(db),
        keys: _NoKeys(),
        attachments: _store,
      );

  final AttachmentStore _store;
  final _scripts = <ScriptedStream<ImageServiceEvent>>[];
  var _generations = 0;

  /// The script of generation [index] (0 the first), made on first use, so
  /// a test can hold one before the controller asks for it.
  ScriptedStream<ImageServiceEvent> scriptAt(int index) {
    while (_scripts.length <= index) {
      _scripts.add(ScriptedStream());
    }
    return _scripts[index];
  }

  /// The script of the most recent generation, or of the first before any.
  ScriptedStream<ImageServiceEvent> get script =>
      scriptAt(_generations == 0 ? 0 : _generations - 1);

  /// The cancel token of the most recent generation, so a test can assert the
  /// abandoned request was actually stopped.
  LlmCancelToken? lastCancel;

  @override
  Stream<ImageServiceEvent> generate(
    ImageRequest req, {
    LlmCancelToken? cancel,
  }) {
    lastCancel = cancel;
    return scriptAt(_generations++).stream;
  }

  @override
  Future<ImageCapabilities?> capabilitiesFor(String modelRef) async =>
      const ImageCapabilities(aspectRatios: ['1:1'], maxReferences: 2);

  /// Persists [bytes] the way the real service does, returning the saved image
  /// the controller will be handed.
  Future<SavedImage> saveOutput(Uint8List bytes) async {
    final fileId = await _store.save(bytes: bytes, mime: 'image/png');
    return SavedImage(fileId: fileId, mime: 'image/png', index: 0);
  }

  Future<void> emitSaved(SavedImage image) => script.emit(ImageSaved(image));
}

class _NoKeys implements SecureKeyStore {
  @override
  Future<void> write(String keyRef, String secret) async {}
  @override
  Future<String?> read(String keyRef) async => null;
  @override
  Future<void> delete(String keyRef) async {}
  @override
  Future<bool> has(String keyRef) async => false;
}

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}
