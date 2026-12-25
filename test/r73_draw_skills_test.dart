import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/draw/draw_skills.dart';
import 'package:buddy/services/agents/agent_backup.dart'
    show SkillConflictResolver;
import 'package:buddy/services/agents/agent_loader.dart'
    show SkillConflictChoice;
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart';

const _ink = Skill(id: 'ink', name: 'Ink', instructions: 'Use ink lines.');
const _light = Skill(id: 'light', name: 'Light', instructions: 'Soft light.');

/// REG-266: a restore made after Draw was opened keeps the backup's Draw
/// agent and skills. Draw's notifiers hold the pre-restore choice until the
/// restart; the restored agents must not make them save it over the restored
/// one.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory root;
  late PathProviderPlatform previousPaths;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('r73-drawskills-');
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TempPaths(root.path);
  });
  tearDown(() async {
    PathProviderPlatform.instance = previousPaths;
    await root.delete(recursive: true);
  });

  /// A backup from a device whose Draw agent is [agent] (with Ink) and whose
  /// Draw has Ink (from the agent) and Light (the user's own) on.
  Future<String> backupWith(Agent agent) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final agents = AgentRepo(db);
    final settings = SettingsRepo(db);
    for (final skill in const [_ink, _light]) {
      await agents.upsertSkill(skill);
    }
    await agents.upsert(agent);
    await settings.setString('draw.agentId', agent.id);
    await settings.setString(
      'draw.skills',
      jsonEncode({
        'agentId': agent.id,
        'skills': {
          'on': ['ink', 'light'],
          'fromAgent': ['ink'],
        },
      }),
    );
    return ConfigService(
      ProviderRepo(db),
      SessionRepo(db),
      DrawingsRepo(db),
      AttachmentStore(db),
      null,
      settings,
      null,
      null,
      null,
      agents,
    ).exportConfig();
  }

  ProviderContainer containerOn(AppDatabase db) {
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(c.dispose);
    return c;
  }

  /// Opens Draw's choice in [c] (as the Draw screen does) and waits until it
  /// has loaded.
  Future<void> openDraw(ProviderContainer c) async {
    c.listen(drawAgentIdProvider, (_, _) {});
    c.listen(drawSkillsProvider, (_, _) {});
    await c.read(drawAgentIdProvider.notifier).ready;
    await c.read(drawSkillsProvider.notifier).ready;
  }

  /// Restores [backup] with [c]'s repositories, as the restore page does,
  /// then lets the agents reload reach Draw's notifiers.
  Future<void> restore(
    ProviderContainer c,
    AppDatabase db,
    String backup,
    ImportMode mode, {
    SkillConflictResolver? resolveSkillConflicts,
  }) async {
    final config = ConfigService(
      c.read(providerRepoProvider),
      c.read(sessionRepoProvider),
      c.read(drawingsRepoProvider),
      c.read(attachmentStoreProvider),
      null,
      c.read(settingsRepoProvider),
      null,
      null,
      null,
      c.read(agentRepoProvider),
    );
    await restoreFixture(
      config,
      db,
      backup,
      mode: mode,
      resolveSkillConflicts: resolveSkillConflicts,
      resolveDestinations: approveBackupDestinations,
    );
    await c.read(agentRegistryProvider.notifier).refresh();
    await pumpEventQueue();
  }

  /// The skill ids on in Draw's saved choice.
  Future<Set<String>> savedOn(AppDatabase db) async {
    final raw = await SettingsRepo(db).getString('draw.skills');
    final skills = (jsonDecode(raw!) as Map)['skills'] as Map;
    return {for (final id in skills['on'] as List) id as String};
  }

  test('a merge after Draw was opened keeps the backup\'s own Draw skills, '
      'and so does the restart', () async {
    const painter = Agent(
      id: 'painter',
      name: 'Painter',
      surface: AgentSurface.draw,
      promptPrefix: 'watercolor',
      skillIds: ['ink'],
    );
    final backup = await backupWith(painter);

    // This device: the same skills, Painter without them, Draw open with it.
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final c = containerOn(db);
    for (final skill in const [_ink, _light]) {
      await c.read(agentRepoProvider).upsertSkill(skill);
    }
    await c.read(agentsProvider.notifier).save(painter.copyWith(skillIds: []));
    await c.read(settingsRepoProvider).setString('draw.agentId', 'painter');
    await openDraw(c);
    expect(c.read(drawSkillsProvider).on, isEmpty);

    await restore(c, db, backup, ImportMode.merge);
    expect(await savedOn(db), {'ink', 'light'});

    // The restart: a fresh scope loads the restored choice.
    final fresh = containerOn(db);
    await openDraw(fresh);
    expect(fresh.read(drawSkillsProvider).on, {'ink', 'light'});
  });

  test('a restore that rolls back leaves Draw following the agents', () async {
    const painter = Agent(
      id: 'painter',
      name: 'Painter',
      surface: AgentSurface.draw,
      promptPrefix: 'watercolor',
    );
    final backup = await backupWith(painter.copyWith(skillIds: ['ink']));

    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final c = containerOn(db);
    final repo = c.read(agentRepoProvider);
    await repo.upsertSkill(_ink.copyWith(instructions: 'My ink.'));
    await repo.upsertSkill(_light);
    await c.read(agentsProvider.notifier).save(painter);
    await c.read(settingsRepoProvider).setString('draw.agentId', 'painter');
    await openDraw(c);

    // The skill changes while the user answers the clash: the restore
    // stops inside its transaction and nothing commits.
    await expectLater(
      restore(
        c,
        db,
        backup,
        ImportMode.merge,
        resolveSkillConflicts: (conflicts) async {
          await repo.upsertSkill(_ink.copyWith(instructions: 'Changed.'));
          return {
            for (final conflict in conflicts)
              conflict.key: SkillConflictChoice.keepMine,
          };
        },
      ),
      throwsStateError,
    );
    expect(c.read(settingsRepoProvider).restored, isFalse);

    await c
        .read(agentsProvider.notifier)
        .save(painter.copyWith(skillIds: ['light']));
    await c.read(agentRegistryProvider.notifier).refresh();
    await pumpEventQueue();
    expect(c.read(drawSkillsProvider).on, {'light'});
    expect(await savedOn(db), {'light'});
  });

  test('a replace from another device after Draw was opened keeps the '
      'backup\'s Draw agent and skills', () async {
    const sketcher = Agent(
      id: 'sketcher',
      name: 'Sketcher',
      surface: AgentSurface.draw,
      promptPrefix: 'pencil',
      skillIds: ['ink'],
    );
    final backup = await backupWith(sketcher);

    // This device: Painter (not in the backup) is Draw's agent, Draw open.
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final c = containerOn(db);
    await c
        .read(agentsProvider.notifier)
        .save(
          const Agent(
            id: 'painter',
            name: 'Painter',
            surface: AgentSurface.draw,
            promptPrefix: 'watercolor',
          ),
        );
    await c.read(settingsRepoProvider).setString('draw.agentId', 'painter');
    await openDraw(c);
    expect(c.read(drawAgentIdProvider), 'painter');

    await restore(c, db, backup, ImportMode.replace);
    expect(
      await SettingsRepo(db).getString('draw.agentId'),
      'sketcher',
      reason: 'the restored Draw agent stays',
    );
    expect(await savedOn(db), {'ink', 'light'});

    final fresh = containerOn(db);
    await openDraw(fresh);
    expect(fresh.read(drawAgentIdProvider), 'sketcher');
    expect(fresh.read(drawSkillsProvider).on, {'ink', 'light'});
  });
}

class _TempPaths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _TempPaths(this._dir);
  final String _dir;
  @override
  Future<String?> getApplicationSupportPath() async => _dir;
}
