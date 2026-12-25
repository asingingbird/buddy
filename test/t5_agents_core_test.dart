import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/agents/agent_checker.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:buddy/services/mcp/buddy_agents_server.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const library = AgentLibrary(
    agents: [Agent(id: 'd1', name: 'Draw', surface: AgentSurface.draw)],
    skills: [],
  );
  for (final skill in [false, true]) {
    for (final id in [7, false, null, <String, Object?>{}]) {
      test('rejects ${skill ? 'skill' : 'agent'} non-string id $id', () async {
        final accepted = <ProposalDraft>[];
        final server = BuddyAgentsServer(
          library: () => library,
          onPropose: (draft) {
            accepted.add(draft);
            return draft.id;
          },
        );
        final document = <String, Object?>{
          'format': skill ? 'buddy.skill/2' : 'buddy.agent/2',
          if (skill) ...{
            'id': id,
            'name': 'New skill',
          } else
            'agent': {
              'id': id,
              'identity': {'name': 'New agent'},
            },
        };

        final result = await server.callTool('document_propose', {
          'document': document,
          'summary': 'Invalid edit',
        });

        expect(result.isError, isTrue);
        expect(accepted, isEmpty);
      });
    }
  }
  test('Draw documents pass Workshop checking', () async {
    final accepted = <ProposalDraft>[];
    final server = BuddyAgentsServer(
      library: () => library,
      onPropose: (draft) {
        accepted.add(draft);
        return draft.id;
      },
    );

    final result = await server.callTool('document_check', {
      'document': {
        'format': 'buddy.agent/2',
        'agent': {
          'id': 'd1',
          'identity': {'name': 'Draw'},
        },
      },
      'summary': 'Edit draw agent',
    });

    expect(result.isError, isFalse);
    expect(accepted, isEmpty);
  });
  test('Draw targets remain valid outside Workshop', () {
    final doc = <String, Object?>{
      'format': 'buddy.agent/2',
      'agent': {
        'id': 'd1',
        'identity': {'name': 'Draw'},
      },
    };
    final ctx = CheckContext(skills: {}, agents: {'d1': library.agents.first});

    final result = const AgentChecker().check(doc, ctx, CheckMode.editor);

    expect(result.ok, isTrue);
  });

  group('Draw pin selection', () {
    late AppDatabase db;
    late ProviderContainer container;
    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          imageServiceProvider.overrideWithValue(_Images()),
        ],
      );
      final repo = container.read(providerRepoProvider);
      await repo.upsertProvider(
        const ent.Provider(
          id: 'p',
          name: 'Provider',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://example.com',
          keyRef: 'k',
        ),
      );
      await repo.upsertModel(
        const ent.Model(
          id: 'image',
          providerId: 'p',
          apiName: 'image',
          displayName: 'Image',
          kind: ModelKind.image,
          caps: ent.ModelCapabilities(imageGen: true),
        ),
      );
      await repo.upsertModel(
        const ent.Model(
          id: 'chat',
          providerId: 'p',
          apiName: 'chat',
          displayName: 'Chat',
        ),
      );
      await container.read(providersControllerProvider.future);
      await container.read(agentRegistryProvider.future);
    });
    tearDown(() async {
      await pumpEventQueue();
      container.dispose();
      await db.close();
    });
    for (final pin in ['p/image', 'p/missing', 'p/chat']) {
      test(
        'selecting Draw agent with $pin applies only a usable image pin',
        () async {
          await container
              .read(agentsProvider.notifier)
              .save(
                Agent(
                  id: 'd',
                  name: 'Painter',
                  surface: AgentSurface.draw,
                  modelRef: pin,
                ),
              );
          final draw = container.read(drawControllerProvider.notifier);
          unawaited(draw.setModel('p/current'));

          await container.read(drawAgentIdProvider.notifier).set('d');

          expect(
            container.read(drawControllerProvider).draft.modelRef,
            pin == 'p/image' ? pin : 'p/current',
          );
        },
      );
    }
  });
}

class _Images implements ImageService {
  @override
  Future<ImageCapabilities?> capabilitiesFor(String modelRef) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
