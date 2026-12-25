import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _sizeCaps = ImageCapabilities(
  sizes: ['1024x1024', '1536x1024', 'auto'],
  qualities: ImageQuality.values,
);
const _aspectCaps = ImageCapabilities(
  aspectRatios: ['1:1', '16:9'],
  imageSizes: ['1K', '4K'],
);

class _Models extends ProvidersController {
  @override
  Future<ProvidersState> build() async => const ProvidersState(
    models: [
      ent.Model(
        id: 'size',
        providerId: 'p',
        apiName: 'gpt-image-1',
        displayName: 'Size',
        caps: ent.ModelCapabilities(imageGen: true),
      ),
      ent.Model(
        id: 'aspect',
        providerId: 'p',
        apiName: 'gemini-image',
        displayName: 'Aspect',
        lastUsedAt: 100,
        caps: ent.ModelCapabilities(imageGen: true),
      ),
    ],
  );

  @override
  Future<void> markModelUsed(String modelRef) async {}
}

class _Images extends Fake implements ImageService {
  ImageRequest? last;
  @override
  Future<ImageCapabilities?> capabilitiesFor(String modelRef) async =>
      modelRef == 'p/size' ? _sizeCaps : _aspectCaps;

  @override
  Stream<ImageServiceEvent> generate(
    ImageRequest req, {
    LlmCancelToken? cancel,
  }) {
    last = req;
    return Stream.value(const ImageServiceDone());
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late ProviderContainer c;
  late _Images images;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    images = _Images();
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providersControllerProvider.overrideWith(_Models.new),
        imageServiceProvider.overrideWithValue(images),
      ],
    );
    await c.read(providersControllerProvider.future);
    c.read(drawControllerProvider);
    await pumpEventQueue();
    await c.read(drawControllerProvider.notifier).setModel('p/size');
  });
  tearDown(() async {
    await pumpEventQueue();
    c.dispose();
    await db.close();
  });

  DrawController controller() => c.read(drawControllerProvider.notifier);
  DrawDraft draft() => c.read(drawControllerProvider).draft;
  Future<void> select(Agent agent) async {
    await c.read(agentRepoProvider).upsert(agent);
    await c.read(agentRegistryProvider.notifier).refresh();
    await c.read(drawAgentIdProvider.notifier).set(agent.id);
  }

  Future<ImageRequest> request() async {
    controller().setPrompt('a bicycle');
    await controller().generate();
    return images.last!;
  }

  test(
    'explicit size, quality and count apply locally without preference writes',
    () async {
      controller().setSize('1024x1024');
      controller().setQuality(ImageQuality.low);
      controller().setN(1);
      await select(
        const Agent(
          id: 'a',
          name: 'A',
          surface: AgentSurface.draw,
          settings: AgentSettings(
            draw: {'size': '1536x1024', 'quality': 'high', 'n': 4},
          ),
        ),
      );
      final req = await request();
      expect(
        (req.size, req.quality, req.n),
        ('1536x1024', ImageQuality.high, 4),
      );
      expect((req.aspectRatio, req.imageSize), (null, null));
      final prefs = c.read(settingsRepoProvider);
      expect(await prefs.getString('draw.size'), '1024x1024');
      expect(await prefs.getString('draw.quality'), 'low');
      expect(await prefs.getInt('draw.n'), 1);
    },
  );

  test(
    'missing options keep current and null options omit model parameters',
    () async {
      controller().setSize('1536x1024');
      controller().setQuality(ImageQuality.high);
      controller().setN(4);
      await select(
        const Agent(id: 'keep', name: 'Keep', surface: AgentSurface.draw),
      );
      expect(
        (draft().size, draft().quality, draft().n),
        ('1536x1024', ImageQuality.high, 4),
      );
      await select(
        const Agent(
          id: 'default',
          name: 'Default',
          surface: AgentSurface.draw,
          settings: AgentSettings(
            draw: {'size': null, 'quality': null, 'n': null},
          ),
        ),
      );
      final req = await request();
      expect((req.size, req.quality, req.n), (null, ImageQuality.auto, 1));
      expect(
        await c.read(settingsRepoProvider).getString('draw.size'),
        '1536x1024',
      );
    },
  );

  test(
    'aspect family defaults use supported shape and resolution only',
    () async {
      await select(
        const Agent(
          id: 'a',
          name: 'A',
          surface: AgentSurface.draw,
          modelRef: 'p/aspect',
          settings: AgentSettings(
            draw: {
              'aspectRatio': '16:9',
              'imageSize': '4K',
              'size': '1536x1024',
              'quality': 'high',
              'n': 3,
            },
          ),
        ),
      );
      final req = await request();
      expect(
        (req.modelRef, req.aspectRatio, req.imageSize),
        ('p/aspect', '16:9', '4K'),
      );
      expect((req.size, req.quality, req.n), (null, ImageQuality.auto, 3));
      expect(
        await c.read(settingsRepoProvider).getString('draw.modelRef'),
        'p/size',
      );
    },
  );

  test(
    'unsupported stored values remain saved and never enter the request',
    () async {
      await select(
        const Agent(
          id: 'a',
          name: 'A',
          surface: AgentSurface.draw,
          settings: AgentSettings(
            draw: {
              'size': 'future-size',
              'aspectRatio': '99:1',
              'imageSize': '8K',
              'quality': 'future-quality',
              'n': -2,
            },
          ),
        ),
      );
      // Also defend dispatch against stale canvas options after capability changes.
      controller().setSize('invalid');
      controller().setAspectRatio('16:9');
      controller().setImageSize('4K');
      controller().setN(0);
      final req = await request();
      expect(
        (req.size, req.aspectRatio, req.imageSize, req.n),
        (null, null, null, 1),
      );
      final stored = (await c.read(agentRepoProvider).byId('a'))!;
      expect(stored.settings.draw['size'], 'future-size');
      expect(stored.settings.draw['quality'], 'future-quality');
      expect(stored.settings.draw['n'], -2);
    },
  );

  test(
    'model has Keep, Default and explicit pin without overwriting canvas preference',
    () async {
      await select(
        const Agent(id: 'keep', name: 'Keep', surface: AgentSurface.draw),
      );
      expect(draft().modelRef, 'p/size');
      await select(
        const Agent(
          id: 'default',
          name: 'Default',
          surface: AgentSurface.draw,
          modelRef: '',
        ),
      );
      expect(draft().modelRef, 'p/aspect');
      await select(
        const Agent(
          id: 'pin',
          name: 'Pin',
          surface: AgentSurface.draw,
          modelRef: 'p/size',
        ),
      );
      expect(draft().modelRef, 'p/size');
      await select(
        const Agent(
          id: 'missing',
          name: 'Missing',
          surface: AgentSurface.draw,
          modelRef: 'p/deleted',
        ),
      );
      expect(draft().modelRef, 'p/size');
      expect(
        await c.read(settingsRepoProvider).getString('draw.modelRef'),
        'p/size',
      );
    },
  );

  test(
    'skills are ordered, live-linked Markdown and do not replace the Draw prefix',
    () async {
      final repo = c.read(agentRepoProvider);
      await repo.upsertSkill(
        const Skill(id: 'first', name: 'Palette', instructions: 'Use blue.'),
      );
      await repo.upsertSkill(
        const Skill(
          id: 'second',
          name: 'Composition',
          instructions: 'Wide framing.',
        ),
      );
      await select(
        const Agent(
          id: 'a',
          name: 'A',
          surface: AgentSurface.draw,
          systemPrompt: 'Dormant Chat instruction must not leak.',
          promptPrefix: 'Watercolor.',
          skillIds: ['second', 'first'],
        ),
      );
      final first = await request();
      expect(first.agentInstruction, startsWith('Watercolor.\n\n'));
      expect(
        first.agentInstruction.indexOf('Wide framing.'),
        lessThan(first.agentInstruction.indexOf('Use blue.')),
      );
      expect(first.agentInstruction, isNot(contains('Dormant Chat')));
      expect(first.effectivePrompt, endsWith('\n\na bicycle'));
      await repo.upsertSkill(
        const Skill(id: 'first', name: 'Palette', instructions: 'Use green.'),
      );
      final registry = c.read(agentRegistryProvider.notifier);
      await Future.wait([registry.refresh(), registry.refresh()]);
      final second = await request();
      expect(second.agentInstruction, contains('Use green.'));
      expect(second.agentInstruction, isNot(contains('Use blue.')));
      expect(second.raw, isNull); // Markdown adds prompt text, not tool grants.
      await repo.deleteSkill('second');
      await c.read(agentRegistryProvider.notifier).refresh();
      expect(
        (await request()).agentInstruction,
        isNot(contains('Wide framing.')),
      );
    },
  );
}
