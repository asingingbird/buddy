import 'dart:async';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_history_controller.dart';
import 'package:buddy/features/draw/draw_history_drawer.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/settings/title_model_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Canvas extends DrawController {
  String session = 'open';
  @override
  String get currentSessionId => session;
  @override
  DrawState build() => const DrawState();
  @override
  void newCanvas() {
    session = 'new';
    state = const DrawState();
  }

  @override
  Future<void> openSession(String id) async {
    session = id;
    state = const DrawState();
  }
}

class _LiveCanvas extends DrawController {
  @override
  DrawState build() => const DrawState(draft: DrawDraft(modelRef: 'p/m'));
}

class _Models extends ProvidersController {
  @override
  Future<ProvidersState> build() async => const ProvidersState();
  @override
  Future<void> markModelUsed(String modelRef) async {}
}

class _Keys extends Fake implements SecureKeyStore {}

class _GatedImages extends ImageService {
  _GatedImages(AppDatabase db)
    : super(
        backends: {},
        providers: ProviderRepo(db),
        keys: _Keys(),
        attachments: AttachmentStore(db),
      );
  final started = Completer<void>();
  final finish = Completer<void>();
  LlmCancelToken? token;
  @override
  Stream<ImageServiceEvent> generate(
    ImageRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    token = cancel;
    started.complete();
    await finish.future;
    yield const ImageServiceDone();
  }
}

class _History extends DrawHistoryController {
  late Completer<void> deletion;
  var calls = 0;
  String sessionId = 'open';
  @override
  Future<List<DrawSessionEntry>> build() async => [
    DrawSessionEntry(
      sessionId: sessionId,
      title: 'Open drawing',
      imageCount: 1,
      updatedAt: 1,
      thumbnailId: '',
    ),
  ];
  @override
  Future<void> deleteSession(String id) async {
    deletion = Completer<void>();
    calls++;
    await deletion.future;
    state = const AsyncData([]);
  }
}

/// A History row's Delete, which names its row (XC-50.13).
final _delete = find.byWidgetPredicate(
  (w) => w is Tooltip && (w.message ?? '').startsWith('Delete '),
);

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late _History history;
  late _Canvas canvas;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    history = _History();
    canvas = _Canvas();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        drawControllerProvider.overrideWith(() => canvas),
        drawHistoryProvider.overrideWith(() => history),
      ],
    );
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> show(WidgetTester tester) async {
    await tester.pumpWidget(
      l10nProviderHost(container, const Scaffold(body: DrawHistoryDrawer())),
    );
    await tester.pumpAndSettle();
    expect(find.text('Open drawing'), findsOneWidget);
    await tester.tap(_delete);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(canvas.currentSessionId, 'new');
    expect(find.text('Open drawing'), findsNothing);
  }

  testWidgets(
    'real Draw drawer Undo restores the row and reopens the detached session',
    (tester) async {
      await show(tester);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(canvas.currentSessionId, 'open');
      expect(find.text('Open drawing'), findsOneWidget);
      expect(history.calls, 0);
    },
  );

  testWidgets(
    'CHAT25 Draw pending delete remains hidden after drawer remount',
    (tester) async {
      await show(tester);
      await tester.pumpWidget(
        l10nProviderHost(container, const Scaffold(body: SizedBox())),
      );
      await tester.pumpAndSettle();
      await tester.pumpWidget(
        l10nProviderHost(container, const Scaffold(body: DrawHistoryDrawer())),
      );
      await tester.pumpAndSettle();
      expect(find.text('Open drawing'), findsNothing);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(find.text('Open drawing'), findsOneWidget);
      expect(history.calls, 0);
    },
  );

  testWidgets(
    'real Draw drawer keeps the row hidden during deletion and restores it on failure',
    (tester) async {
      await show(tester);
      await tester.pump(const Duration(seconds: 9));
      await tester.pump(const Duration(seconds: 1));
      expect(history.calls, 1);
      expect(find.text('Open drawing'), findsNothing);
      history.deletion.completeError(StateError('disk denied'));
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.text('Open drawing'), findsOneWidget);
      expect(canvas.currentSessionId, 'new');
      expect(find.textContaining('disk denied'), findsNothing);
      expect(
        find.text(AppLocalizationsEn().removalHistoryFailed),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('failed old deletion leaves a real replacement generation live', (
    tester,
  ) async {
    container.dispose();
    final live = _LiveCanvas();
    final images = _GatedImages(db);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        drawControllerProvider.overrideWith(() => live),
        drawHistoryProvider.overrideWith(() => history),
        imageServiceProvider.overrideWithValue(images),
        providersControllerProvider.overrideWith(_Models.new),
      ],
    );
    container.read(drawControllerProvider);
    history.sessionId = live.currentSessionId;
    await tester.pumpWidget(
      l10nProviderHost(container, const Scaffold(body: DrawHistoryDrawer())),
    );
    await tester.pumpAndSettle();
    await tester.tap(_delete);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final replacement = live.currentSessionId;
    live.setPrompt('replacement drawing');
    // This gated service emits no saved image and has no reference input, so
    // generation performs no file or database work under the fake clock.
    final generation = live.generate();
    await tester.pump();
    expect(images.started.isCompleted, isTrue);
    await tester.pump(const Duration(seconds: 9));
    await tester.pump(const Duration(seconds: 1));
    expect(history.calls, 1);
    history.deletion.completeError(StateError('disk denied'));
    await tester.pumpAndSettle();
    expect(find.text('Open drawing'), findsOneWidget);
    expect(live.currentSessionId, replacement);
    expect(images.token!.isCancelled, isFalse);
    expect(container.read(drawControllerProvider).generating, isTrue);
    images.finish.complete();
    await tester.pump();
    expect(container.read(drawControllerProvider).generating, isFalse);
    await generation;
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'REG111 Draw Undo restores history without cancelling replacement generation',
    (tester) async {
      container.dispose();
      final live = _LiveCanvas();
      final images = _GatedImages(db);
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          drawControllerProvider.overrideWith(() => live),
          drawHistoryProvider.overrideWith(() => history),
          imageServiceProvider.overrideWithValue(images),
          providersControllerProvider.overrideWith(_Models.new),
        ],
      );
      // Keep Undo visible while replacement work begins: a missing Title model
      // raises an unrelated toast, whose replacement correctly commits deletion.
      await tester.runAsync(() async {
        await container
            .read(settingsRepoProvider)
            .setString(titleModelSettingKey, 'title/small');
        final providers = container.read(providerRepoProvider);
        await providers.upsertProvider(
          const ent.Provider(
            id: 'title',
            name: 'Title provider',
            kind: ProviderKind.openai,
            baseUrl: 'https://example.test',
            keyRef: 'title-key',
          ),
        );
        await providers.upsertModel(
          const ent.Model(
            id: 'small',
            providerId: 'title',
            apiName: 'small',
            displayName: 'Small',
          ),
        );
      });
      container.read(drawControllerProvider);
      history.sessionId = live.currentSessionId;
      await tester.pumpWidget(
        l10nProviderHost(container, const Scaffold(body: DrawHistoryDrawer())),
      );
      await tester.pumpAndSettle();
      await tester.tap(_delete);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      final replacement = live.currentSessionId;
      live.setPrompt('replacement drawing');
      final generation = live.generate();
      await tester.pump();
      expect(images.started.isCompleted, isTrue);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(find.text('Open drawing'), findsOneWidget);
      expect(history.calls, 0);
      expect(live.currentSessionId, replacement);
      expect(images.token!.isCancelled, isFalse);
      expect(container.read(drawControllerProvider).generating, isTrue);
      images.finish.complete();
      await tester.pump();
      await generation;
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'REG111 Draw Undo does not replace a newer empty canvas or draft',
    (tester) async {
      await show(tester);
      canvas.setPrompt('new draft');
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(canvas.currentSessionId, 'new');
      expect(container.read(drawControllerProvider).draft.prompt, 'new draft');
      expect(find.text('Open drawing'), findsOneWidget);
    },
  );

  testWidgets('REG111 Draw Undo leaves a newer empty canvas selected', (
    tester,
  ) async {
    container.dispose();
    final live = _LiveCanvas();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        drawControllerProvider.overrideWith(() => live),
        drawHistoryProvider.overrideWith(() => history),
      ],
    );
    container.read(drawControllerProvider);
    history.sessionId = live.currentSessionId;
    await tester.pumpWidget(
      l10nProviderHost(container, const Scaffold(body: DrawHistoryDrawer())),
    );
    await tester.pumpAndSettle();
    await tester.tap(_delete);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    live.newCanvas();
    final newer = live.currentSessionId;
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(live.currentSessionId, newer);
    expect(find.text('Open drawing'), findsOneWidget);
    expect(history.calls, 0);
  });
}
