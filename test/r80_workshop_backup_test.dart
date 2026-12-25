import 'dart:io';

import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart';

const _passphrase = 'Tr0ubad0ur&3';

/// Round 80: saved content and automatic title provenance travel with their
/// own Workshop round; older records without either field remain readable.
/// Since the owner's UNDO-AI A2 (2026-11-20) the record keeps only what Undo
/// tells the helper: the fields Buddy's own revert used are read past.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory root;
  late PathProviderPlatform previousPaths;
  final dbs = <AppDatabase>[];
  final containers = <ProviderContainer>[];

  setUp(() async {
    root = await Directory.systemTemp.createTemp('r78-data-');
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TempPaths(root.path);
  });

  tearDown(() async {
    await pumpEventQueue();
    for (final c in containers) {
      c.dispose();
    }
    containers.clear();
    for (final db in dbs) {
      await db.close();
    }
    dbs.clear();
    PathProviderPlatform.instance = previousPaths;
    await root.delete(recursive: true);
  });

  /// A Buddy with its own database.
  (ProviderContainer, AppDatabase) device() {
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    dbs.add(db);
    containers.add(c);
    return (c, db);
  }

  ConfigService config(ProviderContainer c) => ConfigService(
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

  Future<File> backupOf(ProviderContainer c) async {
    final plan = await config(
      c,
    ).prepareBackup(const BackupSelection(chatIds: null));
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

  /// Workshop session w1: a request and a retried reply whose two versions
  /// propose [p], stored as the Workshop stores them (every version's
  /// proposals in its version, the shown one's in the parts too).
  Future<void> saveSession(
    ProviderContainer c,
    ProposalPart p, {
    bool titleRecord = true,
  }) async {
    final sessions = c.read(sessionRepoProvider);
    await sessions.upsertSession(
      const SessionRow(
        id: 'w1',
        title: 'Tune',
        createdAt: 1,
        updatedAt: 1,
        kind: SessionKind.workshop,
      ),
    );
    await sessions.insertMessage(
      const StoredMessage(
        id: 'u1',
        sessionId: 'w1',
        createdAt: 1,
        message: Message(role: Role.user, parts: [TextPart('Make a tutor')]),
      ),
    );
    await sessions.insertMessage(
      StoredMessage(
        id: 'a1',
        sessionId: 'w1',
        createdAt: 2,
        selectedVersion: 1,
        versions: [
          StoredMessageVersion(text: 'First.', proposals: [p]),
          StoredMessageVersion(text: 'Second.', proposals: [p]),
        ],
        message: Message(
          role: Role.assistant,
          parts: [
            const TextPart('Second.'),
            if (titleRecord) const TextPart('\u0000\u0003Generated title'),
            p,
          ],
        ),
      ),
    );
  }

  for (final legacy in [false, true]) {
    for (final mode in [ImportMode.merge, ImportMode.replace]) {
      test(
        'REG-289 and REG-284.1 round metadata backup ${mode.name} legacy=$legacy',
        () async {
          final (source, _) = device();
          await source
              .read(agentRepoProvider)
              .upsertSkill(const Skill(id: 'X', name: 'Cite sources'));
          final change = AppliedChange.fromJson({
            'type': 'skill',
            'id': 'X',
            'at': 1,
            if (!legacy) 'beforeProposalId': 'removed-proposal',
            if (!legacy) 'beforeRoundUndone': true,
            'before': {
              'format': AgentSchema.skillFormat,
              'id': 'X',
              'name': 'Cite sources',
              'instructions': 'Before',
            },
            'saved': 2,
            'savedSkills': {'X': 2},
            'skillUsers': {
              'X': ['a'],
            },
            if (!legacy)
              'savedContent': {
                'skill:X': {
                  'format': AgentSchema.skillFormat,
                  'id': 'X',
                  'name': 'Cite sources',
                  'instructions': 'After',
                },
                'agent:a': {
                  'format': AgentSchema.agentFormat,
                  'agent': {
                    'id': 'a',
                    'skills': [
                      {'ref': 'X'},
                    ],
                  },
                },
              },
          })!;
          await saveSession(
            source,
            ProposalPart(
              id: 'p1',
              summary: 'Skill',
              state: ProposalState.applied,
              document: {
                'format': AgentSchema.skillFormat,
                'id': 'X',
                'name': 'Cite sources',
                'instructions': 'After',
              },
              applied: change,
            ),
            titleRecord: !legacy,
          );
          final backup = await backupOf(source);
          final (dest, db) = device();
          await dest
              .read(agentRepoProvider)
              .upsertSkill(const Skill(id: 'Y', name: 'Cite sources'));
          await config(dest).importBackup(
            backup,
            _passphrase,
            db,
            mode: mode,
            resolveDestinations: approveBackupDestinations,
          );
          final skills = await dest.read(agentRepoProvider).allSkills();
          final id = skills.single.id;
          final messages = await dest
              .read(sessionRepoProvider)
              .messagesFor('w1');
          final restored = messages
              .last
              .versions!
              .first
              .proposals
              .single
              .applied!
              .toJson();
          expect(restored['id'], id);
          for (final gone in [
            'saved',
            'savedSkills',
            'beforeProposalId',
            'beforeRoundUndone',
          ]) {
            expect(restored.containsKey(gone), isFalse, reason: gone);
          }
          expect(restored['skillUsers'], {
            id: ['a'],
          });
          if (legacy) {
            expect(restored.containsKey('savedContent'), isFalse);
          } else {
            expect((restored['savedContent'] as Map)['skill:$id'], {
              'format': AgentSchema.skillFormat,
              'id': id,
              'name': 'Cite sources',
              'instructions': 'After',
            });
            expect(
              (((restored['savedContent'] as Map)['agent:a'] as Map)['agent']
                  as Map)['skills'],
              [
                {'ref': id},
              ],
            );
          }
          expect(
            messages.last.message.parts.whereType<TextPart>().map(
              (p) => p.text,
            ),
            legacy
                ? isNot(contains('\u0000\u0003Generated title'))
                : contains('\u0000\u0003Generated title'),
          );
          expect(
            AppliedChange.fromJson({
              'type': 'agent',
              'id': 'old',
              'at': 1,
            })!.toJson().containsKey('savedContent'),
            isFalse,
          );
        },
      );
    }
  }
}

class _TempPaths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _TempPaths(this._dir);
  final String _dir;
  @override
  Future<String?> getApplicationSupportPath() async => _dir;
}
