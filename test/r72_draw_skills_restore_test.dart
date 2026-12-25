import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart';

/// Draw's skills choice (`draw.skills`, owner 2026-11-16) travels with the
/// settings. A merge that gives a restored skill another id (it is merged
/// into the library's own) moves Draw's choice to that id, as a chat's is,
/// so the user's own Draw skill stays on.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform previousPaths;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('drawskills-');
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TempPaths(root.path);
  });
  tearDown(() async {
    PathProviderPlatform.instance = previousPaths;
    await root.delete(recursive: true);
  });

  ({AppDatabase db, AgentRepo agents, SettingsRepo settings, ConfigService c})
  make() {
    final db = AppDatabase(NativeDatabase.memory());
    final agents = AgentRepo(db);
    final settings = SettingsRepo(db);
    final c = ConfigService(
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
    );
    return (db: db, agents: agents, settings: settings, c: c);
  }

  /// The skill ids Draw's saved choice has on.
  Future<List<String>> drawSkillsOn(SettingsRepo settings) async {
    final raw = await settings.getString('draw.skills');
    final skills = (jsonDecode(raw!) as Map)['skills'] as Map;
    return [for (final id in skills['on'] as List) id as String];
  }

  test('a merge that remaps a skill keeps it on in Draw', () async {
    final src = make();
    addTearDown(src.db.close);
    await AgentLoader(src.agents).saveSkill(
      const Skill(id: 's1', name: 'Cite sources', instructions: 'Cite them.'),
    );
    // The user's own skill, on in Draw with no agent.
    await src.settings.setString(
      'draw.skills',
      '{"agentId":null,"skills":{"on":["s1"],"fromAgent":[]}}',
    );
    final json = await src.c.exportConfig();

    final dst = make();
    addTearDown(dst.db.close);
    await AgentLoader(dst.agents).saveSkill(
      const Skill(id: 'mine', name: 'cite sources', instructions: 'Mine.'),
    );
    await restoreFixture(
      dst.c,
      dst.db,
      json,
      resolveSkillConflicts: (conflicts) async => {
        conflicts.single.key: SkillConflictChoice.keepMine,
      },
      resolveDestinations: approveBackupDestinations,
    );

    expect(await dst.agents.allSkills(), hasLength(1));
    expect(await drawSkillsOn(dst.settings), ['mine']);
  });

  test('a restore without Draw skills leaves the local choice alone', () async {
    final src = make();
    addTearDown(src.db.close);
    await AgentLoader(src.agents).saveSkill(
      const Skill(id: 's1', name: 'Cite sources', instructions: 'Cite them.'),
    );
    final json = await src.c.exportConfig();

    final dst = make();
    addTearDown(dst.db.close);
    await AgentLoader(dst.agents).saveSkill(
      const Skill(id: 'mine', name: 'cite sources', instructions: 'Mine.'),
    );
    // A local skill whose id is the backup's: no remap may touch it.
    await AgentLoader(
      dst.agents,
    ).saveSkill(const Skill(id: 's1', name: 'Ink', instructions: 'Ink.'));
    await dst.settings.setString(
      'draw.skills',
      '{"agentId":null,"skills":{"on":["s1"],"fromAgent":[]}}',
    );
    await restoreFixture(
      dst.c,
      dst.db,
      json,
      resolveSkillConflicts: (conflicts) async => {
        for (final conflict in conflicts)
          conflict.key: SkillConflictChoice.keepMine,
      },
      resolveDestinations: approveBackupDestinations,
    );

    expect(await drawSkillsOn(dst.settings), ['s1']);
  });
}

class _TempPaths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _TempPaths(this._dir);
  final String _dir;
  @override
  Future<String?> getApplicationSupportPath() async => _dir;
}
