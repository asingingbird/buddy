import 'dart:convert';
import 'dart:io';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/changes_pane.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart';
import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// The Workshop's stored records found in the nineteenth-review rounds that
/// need no owner choice (round 85): each test fails at `0bf43ede`. Only
/// damaged or hand-made data has them.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('AGT-52 line 2: an agent\'s Apply record whose earlier version holds '
      'no agent is refused', () {
    const agentBefore = {
      'format': AgentSchema.agentFormat,
      'agent': {
        'id': 'a1',
        'identity': {'name': 'Coach'},
        'instructions': 'Be kind.',
      },
    };

    for (final before in <Object?>[
      <String, Object?>{},
      {'agent': 5},
      {'agent': 'Coach'},
      {
        'agent': ['Coach'],
      },
      {'format': AgentSchema.agentFormat},
    ]) {
      test('before: ${jsonEncode(before)}', () {
        expect(
          AppliedChange.fromJson({
            'type': 'agent',
            'id': 'a1',
            'at': 5,
            'before': before,
          }),
          isNull,
        );
      });
    }

    test('an agent\'s version and a skill\'s record are kept as before', () {
      final agent = AppliedChange.fromJson({
        'type': 'agent',
        'id': 'a1',
        'at': 5,
        'before': agentBefore,
      });
      expect(agent?.before, agentBefore);
      // A skill's empty version fails its restore with the check's own
      // error, which Undo reports: kept, as before.
      final skill = AppliedChange.fromJson({
        'type': 'skill',
        'id': 's1',
        'at': 5,
        'before': <String, Object?>{},
      });
      expect(skill?.before, isEmpty);
      // A record with no version is still an Apply that created the agent.
      expect(
        AppliedChange.fromJson({'type': 'agent', 'id': 'a1', 'at': 5})?.created,
        isTrue,
      );
    });

    for (final before in <Map<String, Object?>>[
      {},
      {'agent': 5},
    ]) {
      testWidgets('Undo of a round whose stored record has before: '
          '${jsonEncode(before)} takes the round back, leaving the agent', (
        tester,
      ) async {
        final w = await _Workshop.open(tester, before);
        await w.undo();
        expect(tester.takeException(), isNull);
        // The whole write ran: the round's messages are gone.
        expect(await w.stored(), isEmpty);
        expect((await w.agent())?.systemPrompt, 'Be kinder.');
        expect(
          w.notices().where((n) => n.level == NotificationLevel.error),
          isEmpty,
        );
        await w.close();
      });
    }
  });

  group('AGT-52 line 3: a stored proposal field of the wrong type reads as '
      'none', () {
    late Directory root;
    late PathProviderPlatform previous;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('r85-workshop-');
      previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(root.path);
    });

    tearDown(() async {
      PathProviderPlatform.instance = previous;
      if (root.path.startsWith(Directory.systemTemp.path)) {
        await root.delete(recursive: true);
      }
    });

    /// What each field reads as when it holds a value of the wrong type.
    final none = <String, Object? Function(ProposalPart)>{
      'id': (p) => p.id == '' ? null : p.id,
      'document': (p) => p.document.isEmpty ? null : p.document,
      'summary': (p) => p.summary == '' ? null : p.summary,
      'state': (p) =>
          p.state == ProposalState.parse(null) ? null : p.state.name,
      'baseVersion': (p) => p.baseVersion,
      'baseSnapshot': (p) => p.baseSnapshot,
      'rejectedSections': (p) =>
          p.rejectedSections.isEmpty ? null : p.rejectedSections,
      'supersedes': (p) => p.supersedes,
    };
    const wrong = <Object?>[
      5,
      true,
      {'x': 1},
      ['x'],
      'x',
    ];

    Map<String, Object?> proposal(String field, Object? value) => {
      't': 'proposal',
      'id': 'p1',
      'summary': 'Kinder',
      'state': 'open',
      'document': _skill,
      'baseVersion': 'v1',
      'baseSnapshot': _skill,
      'rejectedSections': ['instructions'],
      field: value,
    };

    test('read from stored parts, every field and wrong type', () {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final sessions = SessionRepo(db);
      for (final MapEntry(key: field, value: read) in none.entries) {
        for (final value in wrong) {
          // A string is right for some fields, a list or map for others.
          final right = switch (field) {
            'document' || 'baseSnapshot' => value is Map,
            'rejectedSections' || 'supersedes' => value is List,
            _ => value is String,
          };
          if (right) continue;
          final parts = sessions.partsFromJson([proposal(field, value)]);
          final p = parts.whereType<ProposalPart>().single;
          expect(read(p), isNull, reason: '$field: ${jsonEncode(value)}');
          // The other fields read as written.
          if (field != 'summary') expect(p.summary, 'Kinder');
          if (field != 'document') expect(p.document, _skill);
        }
      }
    });

    test('a stored session with such a proposal opens', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final sessions = SessionRepo(db);
      await sessions.upsertSession(
        const SessionRow(
          id: 'w1',
          title: 'Tune',
          defaultModelRef: '',
          createdAt: 1,
          updatedAt: 1,
          kind: SessionKind.workshop,
        ),
      );
      final fields = none.keys.toList();
      for (final (i, field) in fields.indexed) {
        await db.customStatement(
          'INSERT INTO messages (id, session_id, role, parts, created_at) '
          'VALUES (?, ?, ?, ?, ?)',
          [
            'r$i',
            'w1',
            'assistant',
            jsonEncode([
              {'t': 'text', 'text': 'Done.'},
              proposal(field, 5),
            ]),
            i + 1,
          ],
        );
      }
      final stored = await sessions.messagesFor('w1');
      expect(stored, hasLength(fields.length));
      for (final (i, m) in stored.indexed) {
        final p = m.message.parts.whereType<ProposalPart>().single;
        expect(none[fields[i]]!(p), isNull, reason: fields[i]);
      }
    });

    // Read as none, a proposal's document holds no agent: Changes shows
    // nothing to apply rather than throw (ChkAgt85).
    // Read as none, such a proposal tells the helper nothing; a send in its
    // session still reaches the model (ChkAgt85).
    for (final (label, document) in <(String, Object?)>[
      ('a wrong type', 5),
      ('none', null),
    ]) {
      for (final (kind, part) in [
        ('a discarded proposal', _part(state: 'discarded', document: document)),
        (
          'an open proposal with a base version',
          _part(state: 'open', document: document, base: true),
        ),
        (
          'an open proposal with a rejected section',
          _part(state: 'open', document: document, rejected: true),
        ),
      ]) {
        test('$kind, its document read as $label: a send reaches the '
            'model', () async {
          final s = await _Session.open(part);
          await s.ctl.send('Kinder still');
          await pumpEventQueue();
          expect(s.llm.requests, hasLength(1));
          expect(
            s.c
                .read(notificationServiceProvider)
                .where((n) => n.level == NotificationLevel.error),
            isEmpty,
          );
          await s.close();
        });
      }
    }

    test('such a proposal has no sections and no document to edit', () async {
      final s = await _Session.open(
        _part(state: 'open', document: 5, base: true),
      );
      final p = s.c.read(workshopControllerProvider).openProposal!;
      expect(s.ctl.sectionsOf(p), isEmpty);
      expect(s.ctl.editDocument(p), isEmpty);
      expect(s.ctl.checkedSections(p), isEmpty);
      await s.close();
    });

    for (final base in [false, true]) {
      testWidgets('an open proposal whose document reads as none leaves '
          'Changes empty${base ? ', with a base version' : ''}', (
        tester,
      ) async {
        final w = await _Workshop.open(
          tester,
          const {},
          reply: [
            {'t': 'text', 'text': 'Kinder.'},
            {
              't': 'proposal',
              'id': 'w1_p1',
              'summary': 'Kinder',
              'state': 'open',
              'document': 5,
              if (base)
                'baseSnapshot': {
                  'format': AgentSchema.agentFormat,
                  'agent': {
                    'id': 'a1',
                    'identity': {'name': 'Coach'},
                    'instructions': 'Be kind.',
                  },
                },
            },
          ],
        );
        final l10n = lookupAppLocalizations(const Locale('en'));
        expect(tester.takeException(), isNull);
        expect(find.text(l10n.workshopNoProposal), findsOneWidget);
        // Nothing to merge either.
        final c = ProviderScope.containerOf(
          tester.element(find.byType(ChangesPane)),
        );
        final p = c.read(workshopControllerProvider).openProposal!;
        expect(
          c.read(workshopControllerProvider.notifier).mergedDocument(p, {}),
          isEmpty,
        );
        await w.close();
      });
    }

    for (final mode in [ImportMode.merge, ImportMode.replace]) {
      test('${mode.name}: a backup with such proposals restores the '
          'session', () async {
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        addTearDown(() async {
          c.dispose();
          await db.close();
        });
        final reply = [
          {'t': 'text', 'text': 'Done.'},
          for (final field in none.keys) proposal(field, 5),
        ];
        final result = await restoreFixture(
          ConfigService(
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
          ),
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
                  'messages': [
                    {
                      'id': 'u1',
                      'role': 'user',
                      'createdAt': 1,
                      'parts': [
                        {'t': 'text', 'text': 'Make it kinder'},
                      ],
                    },
                    {
                      'id': 'r1',
                      'role': 'assistant',
                      'createdAt': 2,
                      'parts': reply,
                      'versions': [
                        {
                          'text': 'Done.',
                          'proposals': [
                            for (final field in none.keys) proposal(field, 5),
                          ],
                        },
                      ],
                    },
                  ],
                },
              ],
            },
          }),
          mode: mode,
          resolveDestinations: approveBackupDestinations,
        );
        expect(result.sessionsNew, 1);
        final stored = await c.read(sessionRepoProvider).messagesFor('w1');
        final last = stored.last;
        expect(last.message.parts.whereType<ProposalPart>(), hasLength(8));
        expect(last.versions!.single.proposals, hasLength(8));
      });
    }
  });
}

const _skill = {
  'format': AgentSchema.skillFormat,
  'name': 'Packing lists',
  'instructions': 'When the user asks for a packing list, group it by day.',
};

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

/// No helper turn is asked for here.
class _Llm extends Fake implements LlmService {}

/// Session w1 in the Workshop on agent Coach, whose last round applied
/// "Be kinder." with a hand-made record whose earlier version is [before].
class _Workshop {
  _Workshop._(this.tester, this.db, this.c);

  final WidgetTester tester;
  final AppDatabase db;
  final ProviderContainer c;

  static Future<_Workshop> open(
    WidgetTester tester,
    Map<String, Object?> before, {
    List<Map<String, Object?>>? reply,
  }) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    await tester.runAsync(() async {
      await markWorkshopIntroSeen(db);
      final providers = ProviderRepo(db);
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
          caps: ent.ModelCapabilities(tools: true),
        ),
      );
      await AgentLoader(AgentRepo(db)).saveAgent(
        const Agent(
          id: 'a1',
          name: 'Coach',
          surface: AgentSurface.chat,
          systemPrompt: 'Be kinder.',
        ),
      );
      final sessions = SessionRepo(db);
      await sessions.upsertSession(
        const SessionRow(
          id: 'w1',
          title: 'Coach',
          defaultModelRef: 'p1/m1',
          createdAt: 1,
          updatedAt: 1,
          kind: SessionKind.workshop,
          target: '{"type":"agent","id":"a1"}',
        ),
      );
      await sessions.insertMessage(
        const StoredMessage(
          id: 'w1_u1',
          sessionId: 'w1',
          createdAt: 1,
          message: Message(role: Role.user, parts: [TextPart('Kinder')]),
        ),
      );
      if (reply != null) {
        // Stored as a damaged backup or database holds it.
        await db.customStatement(
          'INSERT INTO messages (id, session_id, role, parts, created_at) '
          'VALUES (?, ?, ?, ?, ?)',
          ['w1_a1', 'w1', 'assistant', jsonEncode(reply), 2],
        );
        return;
      }
      await sessions.insertMessage(
        StoredMessage(
          id: 'w1_a1',
          sessionId: 'w1',
          createdAt: 2,
          message: Message(
            role: Role.assistant,
            modelRef: 'p1/m1',
            parts: [
              const TextPart('Kinder.'),
              ProposalPart(
                id: 'w1_p1',
                summary: 'Kinder',
                state: ProposalState.applied,
                document: const {
                  'format': AgentSchema.agentFormat,
                  'agent': {
                    'id': 'a1',
                    'identity': {'name': 'Coach'},
                    'instructions': 'Be kinder.',
                  },
                },
                // Stored as written; read back through the record's checks.
                applied: AppliedChange(
                  targetType: 'agent',
                  targetId: 'a1',
                  before: before,
                  at: DateTime.now().millisecondsSinceEpoch,
                ),
              ),
            ],
          ),
        ),
      );
    });
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(_Llm()),
      ],
    );
    await tester.pumpWidget(
      l10nProviderHost(c, const WorkshopScreen(sessionId: 'w1')),
    );
    final w = _Workshop._(tester, db, c);
    await w._settle();
    return w;
  }

  Future<void> _settle() async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(pumpEventQueue);
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
  }

  /// Undo of the last round, confirmed.
  Future<void> undo() async {
    final l10n = lookupAppLocalizations(const Locale('en'));
    await tester.tap(findTooltip(l10n.actionUndo));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, l10n.actionUndo));
    await _settle();
  }

  Future<List<StoredMessage>> stored() async =>
      (await tester.runAsync(() => SessionRepo(db).messagesFor('w1')))!;

  Future<Agent?> agent() =>
      tester.runAsync<Agent?>(() => AgentRepo(db).byId('a1'));

  List<AppNotification> notices() => ProviderScope.containerOf(
    tester.element(find.byType(ChangesPane)),
  ).read(notificationServiceProvider);

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await pumpEventQueue();
      c.dispose();
      await db.close();
    });
    ActivityRegistry.instance.reset();
  }
}

/// A stored proposal part of reply w1_a1, as damaged data holds it.
Map<String, Object?> _part({
  required String state,
  required Object? document,
  bool base = false,
  bool rejected = false,
}) => {
  't': 'proposal',
  'id': 'w1_p1',
  'summary': 'Kinder',
  'state': state,
  'document': ?document,
  if (base) ...{
    'baseVersion': 'v1',
    'baseSnapshot': {
      'format': AgentSchema.agentFormat,
      'agent': {
        'id': 'a1',
        'identity': {'name': 'Coach'},
        'instructions': 'Be kind.',
      },
    },
  },
  if (rejected) 'rejectedSections': ['instructions'],
};

/// A helper that answers every request with "Ok.", keeping them.
class _Replying extends Fake implements LlmService {
  final requests = <ChatTurnRequest>[];

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    requests.add(req);
    yield const TextDelta('Ok.');
    yield const StreamDone(FinishReason.stop);
  }
}

/// Session w1 on agent Coach, opened in the Workshop's controller, its
/// reply holding [part].
class _Session {
  _Session._(this.db, this.c, this.llm);

  final AppDatabase db;
  final ProviderContainer c;
  final _Replying llm;

  WorkshopController get ctl => c.read(workshopControllerProvider.notifier);

  static Future<_Session> open(Map<String, Object?> part) async {
    final db = AppDatabase(NativeDatabase.memory());
    final llm = _Replying();
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
      ],
    );
    await markWorkshopIntroSeen(db);
    final providers = ProviderRepo(db);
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
        caps: ent.ModelCapabilities(tools: true),
      ),
    );
    await AgentLoader(AgentRepo(db)).saveAgent(
      const Agent(
        id: 'a1',
        name: 'Coach',
        surface: AgentSurface.chat,
        systemPrompt: 'Be kinder.',
      ),
    );
    await SessionRepo(db).upsertSession(
      const SessionRow(
        id: 'w1',
        title: 'Coach',
        defaultModelRef: 'p1/m1',
        createdAt: 1,
        updatedAt: 1,
        kind: SessionKind.workshop,
        target: '{"type":"agent","id":"a1"}',
      ),
    );
    for (final (id, role, parts, at) in [
      (
        'w1_u1',
        'user',
        [
          {'t': 'text', 'text': 'Kinder'},
        ],
        1,
      ),
      (
        'w1_a1',
        'assistant',
        [
          {'t': 'text', 'text': 'Done.'},
          part,
        ],
        2,
      ),
    ]) {
      await db.customStatement(
        'INSERT INTO messages (id, session_id, role, parts, created_at) '
        'VALUES (?, ?, ?, ?, ?)',
        [id, 'w1', role, jsonEncode(parts), at],
      );
    }
    c.listen(workshopControllerProvider, (_, _) {});
    final ctl = c.read(workshopControllerProvider.notifier);
    await ctl.open('w1');
    if (c.read(workshopControllerProvider).modelRef == null) {
      ctl.setModel('p1/m1');
    }
    return _Session._(db, c, llm);
  }

  Future<void> close() async {
    await pumpEventQueue();
    c.dispose();
    await db.close();
  }
}
