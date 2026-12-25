import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/features/chat/chat_controller.dart'
    show ChatController, ChatState, chatControllerProvider;
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/l10n/app_localizations_zh.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Images extends Fake implements ImageService {
  @override
  Future<ImageCapabilities?> capabilitiesFor(String modelRef) async =>
      const ImageCapabilities(sizes: ['auto', '1024x1024']);
}

class _EmptyChat extends ChatController {
  @override
  ChatState build() => const ChatState();
}

ent.Model _model(String id, {bool image = true, int lastUsedAt = 0}) =>
    ent.Model(
      id: id,
      providerId: 'p',
      apiName: id,
      displayName: id,
      caps: ent.ModelCapabilities(imageGen: image),
      lastUsedAt: lastUsedAt,
    );

/// Providers & models as Draw reads them; [add] is a model saved there.
class _Models extends ProvidersController {
  @override
  Future<ProvidersState> build() async =>
      ProvidersState(models: [_model('chat', image: false)]);

  void add(List<ent.Model> models) => state = AsyncData(
    ProvidersState(models: [...state.value!.models, ...models]),
  );
}

/// DRAW-49 A (owner, 2026-11-30): while Draw has no model and an image model
/// appears (the first-run path: Draw opened, then its Providers & models
/// button), Draw picks one by itself, the most recently used, else the
/// first, as Chat's model row does; a model the user chose is never
/// replaced.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late ProviderContainer c;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providersControllerProvider.overrideWith(_Models.new),
        imageServiceProvider.overrideWithValue(_Images()),
      ],
    );
  });

  tearDown(() async {
    await pumpEventQueue();
    c.dispose();
    await db.close();
  });

  DrawState draw() => c.read(drawControllerProvider);
  _Models models() => c.read(providersControllerProvider.notifier) as _Models;

  /// Draw opened with no image model, its launch pick over.
  Future<void> openDraw() async {
    c.read(drawControllerProvider);
    await pumpEventQueue(times: 50);
    expect(draw().draft.modelRef, isNull);
  }

  test('an image model added while Draw has none is picked', () async {
    await openDraw();
    models().add([_model('gpt-image-1')]);
    await pumpEventQueue(times: 50);
    expect(draw().draft.modelRef, 'p/gpt-image-1');
    // Its sizes are read, so Generate can send them.
    expect(draw().capabilities?.sizes, ['auto', '1024x1024']);
    expect(draw().capabilitiesLoading, isFalse);
  });

  test('of several added, the most recently used is picked', () async {
    await openDraw();
    models().add([_model('first'), _model('recent', lastUsedAt: 100)]);
    await pumpEventQueue(times: 50);
    expect(draw().draft.modelRef, 'p/recent');
  });

  test('a chat model added picks nothing', () async {
    await openDraw();
    models().add([_model('another-chat', image: false)]);
    await pumpEventQueue(times: 50);
    expect(draw().draft.modelRef, isNull);
  });

  test('a model the user chose is never replaced', () async {
    // Not by the most recent, nor by the Draw agent's own model.
    await c
        .read(agentRepoProvider)
        .upsert(
          const Agent(
            id: 'a',
            name: 'A',
            surface: AgentSurface.draw,
            modelRef: 'p/pin',
          ),
        );
    await c.read(settingsRepoProvider).setString('draw.agentId', 'a');
    await openDraw();
    models().add([_model('chosen')]);
    await pumpEventQueue(times: 50);
    await c.read(drawControllerProvider.notifier).setModel('p/chosen');
    models().add([_model('newer', lastUsedAt: 500), _model('pin')]);
    await pumpEventQueue(times: 50);
    expect(draw().draft.modelRef, 'p/chosen');
  });

  test(
    "the Draw agent's own model is picked when it is the one added",
    () async {
      await c
          .read(agentRepoProvider)
          .upsert(
            const Agent(
              id: 'a',
              name: 'A',
              surface: AgentSurface.draw,
              modelRef: 'p/pin',
            ),
          );
      await c.read(settingsRepoProvider).setString('draw.agentId', 'a');
      await openDraw();
      models().add([_model('pin'), _model('recent', lastUsedAt: 100)]);
      await pumpEventQueue(times: 50);
      expect(draw().draft.modelRef, 'p/pin');
    },
  );

  for (final (locale, AppLocalizations l10n) in [
    (const Locale('en'), AppLocalizationsEn()),
    (const Locale('zh'), AppLocalizationsZh()),
  ]) {
    testWidgets('the empty canvas stops asking for a model once one is '
        'added (${locale.languageCode})', (tester) async {
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providersControllerProvider.overrideWith(_Models.new),
          imageServiceProvider.overrideWithValue(_Images()),
          chatControllerProvider.overrideWith(_EmptyChat.new),
        ],
      );
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      Future<void> settle() async {
        for (var i = 0; i < 10; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
      }

      await tester.pumpWidget(
        l10nProviderHost(c, const DrawScreen(), locale: locale),
      );
      await settle();
      expect(find.text(l10n.drawNoModelTitle), findsOneWidget);
      expect(find.text(l10n.drawEmptyState), findsNothing);

      models().add([_model('gpt-image-1')]);
      await settle();
      expect(find.text(l10n.drawNoModelTitle), findsNothing);
      expect(find.text(l10n.drawEmptyState), findsOneWidget);
      expect(find.text('gpt-image-1'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await settle();
    });
  }
}
