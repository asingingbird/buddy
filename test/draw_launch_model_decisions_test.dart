import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Images extends Fake implements ImageService {
  @override
  Future<ImageCapabilities?> capabilitiesFor(String modelRef) async =>
      const ImageCapabilities();
}

class _Settings extends SettingsRepo {
  _Settings(super.db);
  final canvasRead = Completer<void>();
  final releaseCanvas = Completer<void>();
  @override
  Future<String?> getString(String key) async {
    final value = await super.getString(key);
    if (key == 'draw.modelRef') {
      canvasRead.complete();
      await releaseCanvas.future;
    }
    return value;
  }
}

class _Models extends ProvidersController {
  _Models(this.release);
  final Future<void> release;
  @override
  Future<ProvidersState> build() async {
    await release;
    return const ProvidersState(
      models: [
        ent.Model(
          id: 'pin',
          providerId: 'p',
          apiName: 'pin',
          displayName: 'Pin',
          caps: ent.ModelCapabilities(imageGen: true),
        ),
        ent.Model(
          id: 'canvas',
          providerId: 'p',
          apiName: 'canvas',
          displayName: 'Canvas',
          caps: ent.ModelCapabilities(imageGen: true),
        ),
        ent.Model(
          id: 'recent',
          providerId: 'p',
          apiName: 'recent',
          displayName: 'Recent',
          caps: ent.ModelCapabilities(imageGen: true),
          lastUsedAt: 100,
        ),
      ],
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final providersFirst in [false, true]) {
    for (final saved in ['p/canvas', 'p/removed', null]) {
      test(
        'DRAW-15 launch keeps canvas or falls back to pin: saved=$saved, providersFirst=$providersFirst',
        () async {
          final db = AppDatabase(NativeDatabase.memory());
          final settings = _Settings(db);
          final providers = Completer<void>();
          final c = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              settingsRepoProvider.overrideWithValue(settings),
              providersControllerProvider.overrideWith(
                () => _Models(providers.future),
              ),
              imageServiceProvider.overrideWithValue(_Images()),
            ],
          );
          try {
            await c
                .read(agentRepoProvider)
                .upsert(
                  const Agent(
                    id: 'a',
                    name: 'A',
                    surface: AgentSurface.draw,
                    promptPrefix: 'Instructions',
                    modelRef: 'p/pin',
                    settings: AgentSettings(draw: {'n': 4}),
                  ),
                );
            await settings.setString('draw.agentId', 'a');
            if (saved != null) await settings.setString('draw.modelRef', saved);
            c.read(drawControllerProvider);
            await settings.canvasRead.future;
            if (providersFirst) {
              providers.complete();
              await c.read(providersControllerProvider.future);
              await c.read(drawAgentIdProvider.notifier).ready;
              expect(c.read(drawControllerProvider).draft.modelRef, isNull);
              settings.releaseCanvas.complete();
            } else {
              settings.releaseCanvas.complete();
              await c.read(drawAgentIdProvider.notifier).ready;
              expect(c.read(drawControllerProvider).draft.modelRef, isNull);
              providers.complete();
            }
            await pumpEventQueue(times: 50);
            final expected = saved == 'p/canvas' ? saved : 'p/pin';
            expect(c.read(drawControllerProvider).draft.modelRef, expected);
            expect(c.read(drawAgentIdProvider), 'a');
            expect(c.read(drawControllerProvider).draft.n, 4);
            expect(
              (await c.read(agentRepoProvider).byId('a'))!.promptPrefix,
              'Instructions',
            );
            // Read through a non-gated repo to check persistence.
            expect(await SettingsRepo(db).getString('draw.modelRef'), expected);
            await c.read(drawAgentIdProvider.notifier).set('a');
            expect(c.read(drawControllerProvider).draft.modelRef, 'p/pin');
            expect(await SettingsRepo(db).getString('draw.modelRef'), expected);
            expect(await SettingsRepo(db).getInt('draw.n'), isNull);
          } finally {
            await pumpEventQueue();
            c.dispose();
            await db.close();
          }
        },
      );
    }
  }

  test(
    'DRAW-15 unavailable saved canvas and pin use normal recent model fallback',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providersControllerProvider.overrideWith(
            () => _Models(Future.value()),
          ),
          imageServiceProvider.overrideWithValue(_Images()),
        ],
      );
      try {
        await c
            .read(agentRepoProvider)
            .upsert(
              const Agent(
                id: 'a',
                name: 'A',
                surface: AgentSurface.draw,
                modelRef: 'p/missing',
              ),
            );
        await c.read(settingsRepoProvider).setString('draw.agentId', 'a');
        await c
            .read(settingsRepoProvider)
            .setString('draw.modelRef', 'p/removed');
        c.read(drawControllerProvider);
        await pumpEventQueue(times: 50);
        expect(c.read(drawControllerProvider).draft.modelRef, 'p/recent');
        expect(c.read(drawControllerProvider).modelUnavailable, isTrue);
      } finally {
        c.dispose();
        await db.close();
      }
    },
  );
}
