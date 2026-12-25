import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart';

/// REG-276.1 A (owner, 2026-11-18), with what each proposal keeps of the
/// ones its filing superseded ([ProposalPart.supersedes]): switching a
/// reply's versions restates exactly those, and an Apply an Undo wiped
/// stays Superseded among them (REG-273 B, REG-303 line 6), as with the
/// rule before. A record of the wrong type, in a stored session or a
/// backup, reads as none, so the rule from before applies and the session
/// opens and restores. The rest of the round's tests are in
/// r83_workshop_helper_test.dart; these set the record directly.
void main() {
  // A backup is written with the bundled password list, an asset.
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late ProviderContainer c;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
  });

  tearDown(() async {
    await pumpEventQueue();
    c.dispose();
    await db.close();
  });

  WorkshopController ctl() => c.read(workshopControllerProvider.notifier);
  WorkshopState st() => c.read(workshopControllerProvider);

  const skill = {
    'format': AgentSchema.skillFormat,
    'name': 'Packing lists',
    'instructions': 'When the user asks for a packing list, group it by day.',
  };

  test('switching versions leaves an Apply an Undo wiped Superseded, and '
      'restates the others', () {
    c.listen(workshopControllerProvider, (_, _) {});
    ctl().start();
    final wiped = ProposalPart(
      id: 'wiped',
      summary: 'Strict',
      document: skill,
      state: ProposalState.superseded,
      applied: AppliedChange.fromJson({'type': 'skill', 'id': 's', 'at': 1}),
    );
    const replaced = ProposalPart(
      id: 'replaced',
      summary: 'Plain',
      document: skill,
      state: ProposalState.superseded,
    );
    const later = ProposalPart(
      id: 'later',
      summary: 'Firm',
      document: skill,
      supersedes: ['wiped', 'replaced'],
    );
    ctl().state = st().copyWith(
      messages: [
        const WorkshopMessage(
          id: 'u1',
          role: Role.user,
          text: 'Please',
          createdAt: 1,
        ),
        const WorkshopMessage(
          id: 'a1',
          role: Role.assistant,
          text: 'Here it is.',
          createdAt: 2,
        ).copyWith(proposals: [wiped, replaced]),
        const WorkshopMessage(
          id: 'u2',
          role: Role.user,
          text: 'Firmer',
          createdAt: 3,
        ),
        const WorkshopMessage(
          id: 'a2',
          role: Role.assistant,
          text: '',
          createdAt: 4,
        ).showing(const [
          WorkshopReplyVersion(text: 'Firmer.', proposals: [later]),
          WorkshopReplyVersion(text: 'Nothing to change.'),
        ], 0),
      ],
    );
    Map<String, ProposalState> states() => {
      for (final m in st().messages)
        for (final p in m.proposals) p.id: p.state,
    };
    ctl().selectVersion('a2', 1);
    expect(states(), {
      'wiped': ProposalState.superseded,
      'replaced': ProposalState.open,
    });
    ctl().selectVersion('a2', 0);
    expect(states(), {
      'wiped': ProposalState.superseded,
      'replaced': ProposalState.superseded,
      'later': ProposalState.open,
    });
  });

  group('a record of the wrong type reads as none', () {
    late Directory root;

    setUp(() {
      root = Directory.systemTemp.createTempSync('r83-restate');
      PathProviderPlatform.instance = _Paths(root.path);
    });

    tearDown(() {
      if (root.path.startsWith(Directory.systemTemp.path)) {
        root.deleteSync(recursive: true);
      }
    });

    /// A Workshop session whose reply's proposal keeps [supersedes] as
    /// saved, after an earlier one it superseded.
    List<Map<String, Object?>> messages(Object? supersedes) {
      Map<String, Object?> proposal(String id, String state) => {
        't': 'proposal',
        'id': id,
        'summary': id,
        'state': state,
        'document': skill,
        if (id == 'p1') 'supersedes': supersedes,
      };
      return [
        {
          'id': 'u0',
          'role': 'user',
          'createdAt': 1,
          'parts': [
            {'t': 'text', 'text': 'First'},
          ],
        },
        {
          'id': 'r0',
          'role': 'assistant',
          'createdAt': 2,
          'parts': [
            {'t': 'text', 'text': 'One.'},
            proposal('p0', 'superseded'),
          ],
        },
        {
          'id': 'u1',
          'role': 'user',
          'createdAt': 3,
          'parts': [
            {'t': 'text', 'text': 'Make it kinder'},
          ],
        },
        {
          'id': 'r1',
          'role': 'assistant',
          'createdAt': 4,
          'parts': [
            {'t': 'text', 'text': 'Done.'},
            proposal('p1', 'open'),
          ],
        },
      ];
    }

    for (final (what, damaged) in [
      ('a string', 'p0' as Object),
      ('a number', 5),
      ('a map', {'p0': true}),
    ]) {
      test('$what, read from a stored session', () async {
        await c
            .read(sessionRepoProvider)
            .upsertSession(
              const SessionRow(
                id: 'w1',
                title: 'Tune',
                defaultModelRef: '',
                createdAt: 1,
                updatedAt: 1,
                kind: SessionKind.workshop,
              ),
            );
        for (final m in messages(damaged)) {
          await db.customStatement(
            'INSERT INTO messages (id, session_id, role, parts, created_at) '
            'VALUES (?, ?, ?, ?, ?)',
            [m['id'], 'w1', m['role'], jsonEncode(m['parts']), m['createdAt']],
          );
        }
        final stored = await c.read(sessionRepoProvider).messagesFor('w1');
        final p1 = stored.last.message.parts.whereType<ProposalPart>().single;
        expect(p1.id, 'p1');
        expect(p1.supersedes, isNull);
      });

      for (final mode in [ImportMode.merge, ImportMode.replace]) {
        test('$what, in a backup restored by ${mode.name}', () async {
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
            jsonEncode({
              'version': ConfigService.exportVersion,
              'payload': {
                'sessions': [
                  {
                    'id': 'w1',
                    'title': 'Tune',
                    'createdAt': 1,
                    'updatedAt': 1,
                    'kind': 'workshop',
                    'messages': messages(damaged),
                  },
                ],
              },
            }),
            mode: mode,
            resolveDestinations: approveBackupDestinations,
          );
          final stored = await c.read(sessionRepoProvider).messagesFor('w1');
          final p1 = stored.last.message.parts.whereType<ProposalPart>().single;
          expect(p1.supersedes, isNull);
          expect(stored.length, 4);
        });
      }
    }
  });
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}
