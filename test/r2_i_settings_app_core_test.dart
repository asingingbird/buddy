import 'dart:convert';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/services/agents/agent_checker.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _FailingSettings extends SettingsRepo {
  _FailingSettings(super.db, {this.failRead = false});
  final bool failRead;
  int attempts = 0;
  final saved = <String>[];

  @override
  Future<String?> getString(String key) async {
    if (failRead) throw StateError('read unavailable');
    return null;
  }

  @override
  Future<void> setString(String key, String value) async {
    attempts++;
    if (attempts == 1) throw StateError('write unavailable');
    saved.add(value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final skillDocument in [false, true]) {
    test(
      'null id error tells the helper to omit it (skill=$skillDocument)',
      () {
        final result = const AgentChecker().check(
          skillDocument
              ? {'format': AgentSchema.skillFormat, 'id': null, 'name': 'New'}
              : {
                  'format': AgentSchema.agentFormat,
                  'agent': <String, Object?>{
                    'id': null,
                    'identity': <String, Object?>{'name': 'New'},
                  },
                },
          const CheckContext(skills: {}, agents: {}),
          CheckMode.workshop,
        );
        expect(result.errors.first.message, contains('Omit id'));
      },
    );
  }
  for (final failRead in [false, true]) {
    test('notification saves recover after failure (read=$failRead)', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final settings = _FailingSettings(db, failRead: failRead);
      final container = ProviderContainer(
        overrides: [settingsRepoProvider.overrideWithValue(settings)],
      );
      addTearDown(container.dispose);
      final service = container.read(notificationServiceProvider.notifier);
      service.push('first');
      await pumpEventQueue();

      service.push('second');
      await pumpEventQueue();

      expect(settings.attempts, 2);
      expect((jsonDecode(settings.saved.single) as List).first['m'], 'second');
    });
  }

  const skill = Skill(id: 's', name: 'Cite', instructions: 'Cite sources');
  const agent = Agent(
    id: 'a',
    name: 'Tutor',
    avatar: 'avatar',
    description: 'description',
    surface: AgentSurface.chat,
    systemPrompt: 'Keep these instructions',
    skillIds: ['s'],
  );
  for (final clear in [false, true]) {
    test(
      'agent edit ${clear ? 'clears present' : 'preserves omitted'} fields',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            agentLibraryProvider.overrideWithValue(
              const AgentLibrary(agents: [agent], skills: [skill]),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.listen(workshopControllerProvider, (_, _) {});
        final controller = container.read(workshopControllerProvider.notifier);
        await pumpEventQueue();
        final proposal = ProposalPart(
          id: 'p',
          summary: 'Rename',
          document: {
            'format': AgentSchema.agentFormat,
            'agent': <String, Object?>{
              'id': 'a',
              'identity': <String, Object?>{
                'name': 'Renamed',
                if (clear) 'avatar': '',
                if (clear) 'description': '',
              },
              if (clear) 'instructions': '',
              if (clear) 'skills': <Object?>[],
            },
          },
        );

        final merged = AgentSchema.parseAgent(
          controller.mergedDocument(
            proposal,
            controller.sectionsOf(proposal).toSet(),
          ),
        );

        expect(merged.nameText, 'Renamed');
        expect(merged.avatarText, clear ? '' : agent.avatar);
        expect(merged.descriptionText, clear ? '' : agent.description);
        expect(merged.instructionsText, clear ? '' : agent.systemPrompt);
        expect(
          merged.skills.map((entry) => entry.refId),
          clear ? <String>[] : ['s'],
        );
      },
    );
  }
  test('skill edit preserves omitted optional fields', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        agentLibraryProvider.overrideWithValue(
          const AgentLibrary(skills: [skill]),
        ),
      ],
    );
    addTearDown(container.dispose);
    container.listen(workshopControllerProvider, (_, _) {});
    final controller = container.read(workshopControllerProvider.notifier);
    await pumpEventQueue();
    const proposal = ProposalPart(
      id: 'p',
      summary: 'Rename',
      document: {
        'format': AgentSchema.skillFormat,
        'id': 's',
        'name': 'Renamed',
      },
    );

    final merged = AgentSchema.parseSkill(
      controller.mergedDocument(
        proposal,
        controller.sectionsOf(proposal).toSet(),
      ),
    ).toSkill(id: 's');

    expect(merged.name, 'Renamed');
    expect(merged.instructions, skill.instructions);
  });
  test(
    'restoring deletion revision recreates the skill and its link',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = AgentRepo(db);
      final loader = AgentLoader(repo);
      await loader.saveSkill(skill);
      await loader.saveAgent(agent);
      await loader.deleteSkill(skill.id);
      final revision = (await repo.revisionsFor('agent', agent.id)).first;

      await loader.restoreRevision(revision);

      expect(
        (await repo.skillById(skill.id))?.instructions,
        skill.instructions,
      );
      expect((await repo.byId(agent.id))?.skillIds, [skill.id]);
    },
  );
}
