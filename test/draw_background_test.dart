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
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/llm/stream_background.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/fault_injection.dart';

/// The background coordinator, recording what each part of Buddy tells it,
/// with the OS's "time ran out" in the test's hands.
class _Background implements StreamBackgroundCoordinator {
  final updates = <(StreamSource, int)>[];
  final _expired = StreamController<void>.broadcast(sync: true);

  void expire() => _expired.add(null);

  @override
  Future<void> updateActiveStreams(StreamSource source, int activeStreams) {
    updates.add((source, activeStreams));
    return Future.value();
  }

  @override
  Stream<void> get expired => _expired.stream;

  @override
  Stream<void> get backgrounded => const Stream.empty();

  @override
  Future<void> dispose() => _expired.close();
}

/// DRAW-48 A (owner, 2026-11-30): on a phone, a running Draw generation keeps
/// Buddy running in the background as Chat's and the Workshop's replies do
/// (Android's notification, iOS's background time): Draw reports it to the
/// background coordinator, and when the OS's time runs out the generation
/// stops as Stop leaves it, a picture that has arrived kept, with Retry.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late AttachmentStore store;
  late _Images images;
  late _Background background;
  late ProviderContainer container;
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('draw_background');
    PathProviderPlatform.instance = _Paths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    store = AttachmentStore(db);
    images = _Images(db, store);
    background = _Background();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        imageServiceProvider.overrideWithValue(images),
        streamBackgroundCoordinatorProvider.overrideWithValue(background),
      ],
    );
  });

  tearDown(() async {
    await pumpMicrotasks();
    container.dispose();
    await db.close();
    root.deleteSync(recursive: true);
  });

  DrawController controller() =>
      container.read(drawControllerProvider.notifier);
  DrawState state() => container.read(drawControllerProvider);
  final png = Uint8List.fromList(List<int>.generate(64, (i) => i));
  List<int> drawCounts() => [
    for (final (source, count) in background.updates)
      if (source == StreamSource.draw) count,
  ];

  /// Starts a generation and parks it before its first picture.
  Future<Future<void>> startParked(String prompt) async {
    final ctl = controller();
    unawaited(ctl.setModel('p1/m1'));
    ctl.setPrompt(prompt);
    await pumpMicrotasks();
    final generating = ctl.generate();
    await images.scriptAt(images.generations).listened;
    return Future.value(generating);
  }

  test('a generation counts while it runs, and stops counting when it '
      'ends', () async {
    final generating = await startParked('a cat');
    expect(drawCounts(), [1]);
    await images.script.emit(ImageSaved(await images.saveOutput(png)));
    await images.script.close();
    await generating;
    expect(drawCounts(), [1, 0]);
    // Only Draw's own count: Chat's and the Workshop's are theirs.
    expect(background.updates.map((u) => u.$1).toSet(), {StreamSource.draw});
  });

  test('Stop stops it counting', () async {
    final generating = await startParked('a cat');
    controller().stop();
    expect(drawCounts(), [1, 0]);
    await images.script.close();
    await generating;
    expect(drawCounts(), [1, 0]);
  });

  test('one generation in each of two drawings counts two', () async {
    final first = await startParked('a cat');
    controller().newCanvas();
    final second = await startParked('a dog');
    expect(drawCounts(), [1, 2]);
    await images.scriptAt(0).close();
    await first;
    expect(drawCounts(), [1, 2, 1]);
    await images.scriptAt(1).close();
    await second;
    expect(drawCounts(), [1, 2, 1, 0]);
  });

  test('when the time runs out, a generation with no picture yet stops '
      'as Stop leaves it, with Retry', () async {
    final generating = await startParked('a cat');
    background.expire();
    expect(images.lastCancel!.isCancelled, isTrue);
    expect(state().generating, isFalse);
    expect(state().attempts.single.generating, isFalse);
    expect(state().attempts.single.failure, isA<DrawInterrupted>());
    expect(drawCounts(), [1, 0]);
    await images.script.close();
    await generating;
    expect(state().attempts.single.failure, isA<DrawInterrupted>());
  });

  test('when the time runs out, a picture that has arrived is kept', () async {
    final generating = await startParked('a cat');
    final session = controller().currentSessionId;
    final saved = await images.saveOutput(png);
    await images.script.emit(ImageSaved(saved));
    background.expire();
    await images.script.close();
    await generating;
    expect(state().attempts.single.candidates.single.fileId, saved.fileId);
    expect(state().attempts.single.failure, isNull);
    expect(
      (await DrawingsRepo(db).forSession(session)).single.attachmentId,
      saved.fileId,
    );
  });

  test('when the time runs out, a generation in a drawing off the canvas '
      'stops too, and shows so when it is reopened', () async {
    final fileId = await store.save(bytes: png, mime: 'image/png');
    await store.incRef(fileId);
    await container
        .read(drawingsRepoProvider)
        .insert(
          Drawing(
            id: 'first-900.0',
            sessionId: 'first',
            prompt: 'the first drawing',
            modelRef: 'p1/m1',
            attachmentId: fileId,
            createdAt: 900,
            size: 'auto',
            request: const {'prompt': 'the first drawing', 'n': 1},
          ),
        );
    await controller().openSession('first');
    await pumpMicrotasks();
    final generating = await startParked('a cat');
    controller().newCanvas();

    background.expire();
    expect(images.lastCancel!.isCancelled, isTrue);
    expect(drawCounts(), [1, 0]);
    await images.script.close();
    await generating;

    await controller().openSession('first');
    await pumpMicrotasks();
    final card = state().attempts.singleWhere(
      (a) => a.request.prompt == 'a cat',
    );
    expect(card.failure, isA<DrawInterrupted>());
    expect(card.generating, isFalse);
    expect(state().generating, isFalse);
  });

  // BD2-DRAW-47 C (owner, 2026-12-01): a new canvas has nothing to reopen
  // until its first picture arrives, so when the phone's background time
  // stops that picture while you are in another drawing, the notice a
  // failure there raises says so, with the card's own word for a stopped
  // picture. Before, the picture was dropped without a word.
  group('a new drawing whose picture the time stops while you are '
      'elsewhere (BD2-DRAW-47 C)', () {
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
          streamBackgroundCoordinatorProvider.overrideWithValue(background),
          appLocalizationsProvider.overrideWithValue(
            lookupAppLocalizations(Locale(lang)),
          ),
        ],
      );
    }

    Future<void> seed(String id, String prompt) async {
      final fileId = await store.save(bytes: png, mime: 'image/png');
      await store.incRef(fileId);
      await container
          .read(drawingsRepoProvider)
          .insert(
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

    for (final (lang, said) in [
      ('en', "Draw couldn't make “a cat”: Interrupted"),
      ('zh', '画图未能生成“a cat”：已中断'),
    ]) {
      for (final (left, leave) in <(String, Future<void> Function())>[
        ('New canvas', () async => controller().newCanvas()),
        ('another drawing', () => controller().openSession('saved')),
      ]) {
        test('($lang) left for $left: one notice says it was interrupted, '
            'and nothing is kept', () async {
          speak(lang);
          await seed('saved', 'an older drawing');
          final generating = await startParked('a cat');
          final made = controller().currentSessionId;
          await leave();
          await pumpMicrotasks();

          background.expire();
          expect(images.lastCancel!.isCancelled, isTrue);
          await images.script.close();
          await generating;
          await pumpMicrotasks();

          final l10n = container.read(appLocalizationsProvider);
          expect(errors(), [said]);
          expect(
            said,
            l10n.drawFailedElsewhere('a cat', l10n.drawErrorInterrupted),
          );
          expect(await DrawingsRepo(db).forSession(made), isEmpty);
          expect(
            state().attempts.map((a) => a.request.prompt),
            left == 'New canvas' ? isEmpty : ['an older drawing'],
          );
        });
      }
    }

    test('a picture that arrives after the time ran out keeps its drawing, '
        'which says nothing', () async {
      final generating = await startParked('a cat');
      final made = controller().currentSessionId;
      controller().newCanvas();
      background.expire();
      await images.script.emit(ImageSaved(await images.saveOutput(png)));
      await images.script.close();
      await generating;
      await pumpMicrotasks();
      expect(errors(), isEmpty);
      expect(await DrawingsRepo(db).forSession(made), hasLength(1));
    });

    test('the canvas\'s own picture says nothing more: its card shows '
        'Interrupted', () async {
      final generating = await startParked('a cat');
      background.expire();
      await images.script.close();
      await generating;
      await pumpMicrotasks();
      expect(errors(), isEmpty);
      expect(state().attempts.single.failure, isA<DrawInterrupted>());
    });

    test('a drawing History lists says nothing: reopening it shows '
        'Interrupted, with Retry', () async {
      await seed('first', 'the first drawing');
      await controller().openSession('first');
      await pumpMicrotasks();
      final generating = await startParked('a cat');
      controller().newCanvas();
      background.expire();
      await images.script.close();
      await generating;
      await pumpMicrotasks();
      expect(errors(), isEmpty);
      await controller().openSession('first');
      await pumpMicrotasks();
      expect(state().attempts.last.failure, isA<DrawInterrupted>());
    });

    test('a picture stopped with Stop before leaving says nothing when '
        'the time runs out', () async {
      final generating = await startParked('a cat');
      controller().stop();
      controller().newCanvas();
      background.expire();
      await images.script.close();
      await generating;
      await pumpMicrotasks();
      expect(errors(), isEmpty);
    });

    test('the Draw guide says so, in English and Chinese', () {
      String guide(String lang) => File(
        'website/content/$lang/tools/draw.md',
      ).readAsStringSync().replaceAll('\n', ' ');
      expect(
        guide('en'),
        contains(
          'If that time stops the first picture of a new canvas while you '
          'are in another drawing, the same notice says it was interrupted. '
          'If you come back after it has gone from the screen, find it in '
          '**Settings → Notifications**.',
        ),
      );
      expect(
        guide('zh'),
        contains(
          '如果这段时间用完时新画布的第一张图片还在生成，而你在另一个画图里，同样会显示这条通知，'
          '说明它已中断。如果你回来时它已从屏幕上消失，可以在**设置 → 通知**中找到它。',
        ),
      );
    });
  });
}

/// [ImageService] with the network replaced by a script per generation.
class _Images extends ImageService {
  _Images(AppDatabase db, this._store)
    : super(
        backends: const {},
        providers: ProviderRepo(db),
        keys: _NoKeys(),
        attachments: _store,
      );

  final AttachmentStore _store;
  final _scripts = <ScriptedStream<ImageServiceEvent>>[];
  var generations = 0;
  LlmCancelToken? lastCancel;

  ScriptedStream<ImageServiceEvent> scriptAt(int index) {
    while (_scripts.length <= index) {
      _scripts.add(ScriptedStream());
    }
    return _scripts[index];
  }

  ScriptedStream<ImageServiceEvent> get script =>
      scriptAt(generations == 0 ? 0 : generations - 1);

  @override
  Stream<ImageServiceEvent> generate(
    ImageRequest req, {
    LlmCancelToken? cancel,
  }) {
    lastCancel = cancel;
    return scriptAt(generations++).stream;
  }

  @override
  Future<ImageCapabilities?> capabilitiesFor(String modelRef) async =>
      const ImageCapabilities(aspectRatios: ['1:1'], maxReferences: 2);

  Future<SavedImage> saveOutput(Uint8List bytes) async {
    final fileId = await _store.save(bytes: bytes, mime: 'image/png');
    return SavedImage(fileId: fileId, mime: 'image/png', index: 0);
  }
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

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}
