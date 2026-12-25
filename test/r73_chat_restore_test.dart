import 'dart:io';

import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart' show SessionRow;
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart';

const _passphrase = 'Tr0ubad0ur&3';

const _tutor = Agent(
  id: 'tutor',
  name: 'Tutor',
  surface: AgentSurface.chat,
  systemPrompt: 'Be patient.',
  skillIds: ['T'],
);

/// A restore made while a chat is open keeps the restored chat's agent and
/// skills: the open chat holds its pre-restore choice until the restart, and
/// the restored agents must not make it save that over the restored row.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory root;
  late PathProviderPlatform previousPaths;
  late AppDatabase db;
  late ProviderContainer c;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('r73-chatrestore-');
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TempPaths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(_Llm()),
      ],
    );
    final providers = c.read(providerRepoProvider);
    await providers.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'P',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.com',
        keyRef: 'k',
      ),
    );
    await providers.upsertModel(
      const ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'm1',
        displayName: 'M1',
        // The Workshop's helper needs a model that takes tools.
        caps: ent.ModelCapabilities(tools: true),
      ),
    );
    await c.read(providersControllerProvider.future);
    final repo = c.read(agentRepoProvider);
    for (final id in const ['T', 'L']) {
      await repo.upsertSkill(Skill(id: id, name: id, instructions: '$id.'));
    }
    await c.read(agentsProvider.notifier).save(_tutor);
    await c.read(agentRegistryProvider.notifier).refresh();
    await c.read(agentsProvider.future);
  });

  tearDown(() async {
    await pumpEventQueue();
    c.dispose();
    await db.close();
    PathProviderPlatform.instance = previousPaths;
    await root.delete(recursive: true);
  });

  ChatController chat() => c.read(chatControllerProvider.notifier);

  ConfigService config() => ConfigService(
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

  /// Restores [backup] as the restore page does, then lets the agents
  /// reload reach the open chat.
  Future<void> restore(File backup, ImportMode mode) async {
    final result = await config().importBackup(
      backup,
      _passphrase,
      db,
      mode: mode,
      resolveDestinations: approveBackupDestinations,
    );
    expect(result.sessionsUpdated, 1, reason: 'the backup\'s chat is longer');
    await c.read(agentRegistryProvider.notifier).refresh();
    await pumpEventQueue();
  }

  /// The one chat, as stored.
  Future<SessionRow> stored() async =>
      (await c.read(sessionRepoProvider).allSessions()).single;

  /// A backup of everything on this device now.
  Future<File> backupFile() async {
    final plan = await config().prepareBackup(
      const BackupSelection(chatIds: null),
    );
    final backup = File('${root.path}/backup.bbk');
    await BackupV3.write(
      backup,
      passphrase: _passphrase,
      header: plan.header,
      entries: Stream.fromIterable(plan.entries),
      secrets: plan.secrets,
      iterations: 100000,
    );
    return backup;
  }

  /// A chat with Tutor and the user's own skill L, two turns, backed up;
  /// then its second turn deleted here, so the backup's copy of this chat
  /// is longer and a restore writes it over this one.
  Future<File> chatBackedUp() async {
    c.listen(chatControllerProvider, (_, _) {});
    chat()
      ..setModel('p1/m1')
      ..setAgent('tutor')
      ..setSkill('L', true);
    await chat().send('one');
    await chat().send('two');
    await pumpEventQueue();
    expect((await stored()).skills?.on, {'T', 'L'});
    final backup = await backupFile();
    final messages = c.read(chatControllerProvider).messages;
    await c.read(sessionRepoProvider).deleteMessages([
      for (final m in messages.skip(2)) m.id,
    ]);
    return backup;
  }

  test('a merge while the chat is open keeps the restored chat\'s '
      'skills', () async {
    final backup = await chatBackedUp();
    // Since the backup: Tutor lost T, and the user turned L off here.
    await c.read(agentsProvider.notifier).save(_tutor.copyWith(skillIds: []));
    await c.read(agentRegistryProvider.notifier).refresh();
    await pumpEventQueue();
    chat().setSkill('L', false);
    await pumpEventQueue();
    expect((await stored()).skills?.on, isEmpty);

    await restore(backup, ImportMode.merge);
    final row = await stored();
    expect(row.agentId, 'tutor');
    expect(row.skills?.on, {'T', 'L'});
  });

  test('a replace while the chat is open keeps the restored chat\'s '
      'agent', () async {
    final backup = await chatBackedUp();
    // Since the backup: the chat moved to Coach, an agent the backup lacks.
    await c
        .read(agentsProvider.notifier)
        .save(
          const Agent(
            id: 'coach',
            name: 'Coach',
            surface: AgentSurface.chat,
            systemPrompt: 'Be brief.',
          ),
        );
    await c.read(agentRegistryProvider.notifier).refresh();
    chat().setAgent('coach');
    await pumpEventQueue();
    expect((await stored()).agentId, 'coach');

    await restore(backup, ImportMode.replace);
    final row = await stored();
    expect(row.agentId, 'tutor');
    expect(row.skills?.on, {'T', 'L'});
  });

  test('a merge while the Workshop is open keeps the restored session\'s '
      'skills', () async {
    // A Workshop session on Tutor with the user's own L, two turns, backed
    // up; then its second turn deleted, so the backup's copy is longer.
    c.listen(workshopControllerProvider, (_, _) {});
    final ws = c.read(workshopControllerProvider.notifier);
    ws
      ..start(target: const WorkshopTarget('agent', 'tutor'))
      ..setSkill('L', true);
    await ws.send('one');
    await ws.send('two');
    await pumpEventQueue();
    final id = c.read(workshopControllerProvider).sessionId!;
    final sessions = c.read(sessionRepoProvider);
    expect((await sessions.sessionById(id))!.skills?.on, {'T', 'L'});
    final backup = await backupFile();
    await sessions.deleteMessages([
      for (final m in c.read(workshopControllerProvider).messages.skip(2)) m.id,
    ]);
    // Since the backup: Tutor lost T, and the user turned L off here.
    await c.read(agentsProvider.notifier).save(_tutor.copyWith(skillIds: []));
    await c.read(agentRegistryProvider.notifier).refresh();
    await pumpEventQueue();
    ws.setSkill('L', false);
    await pumpEventQueue();
    expect((await sessions.sessionById(id))!.skills?.on, isEmpty);

    await restore(backup, ImportMode.merge);
    expect((await sessions.sessionById(id))!.skills?.on, {'T', 'L'});
  });
}

class _Llm implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) =>
      Stream.fromIterable(const [
        TextDelta('ok'),
        StreamDone(FinishReason.stop),
      ]);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TempPaths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _TempPaths(this._dir);
  final String _dir;
  @override
  Future<String?> getApplicationSupportPath() async => _dir;
}
