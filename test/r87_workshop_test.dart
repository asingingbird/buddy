// Round 87: the owner's Undo answers of 2026-11-20. UNDO-AI A2: Undo under
// a round that applied something asks the helper to undo it, shown as a
// status line, never a bubble, with Buddy's records sent as an "[App]"
// turn and kept for later turns, and Buddy's own mismatch mark; a round that
// applied nothing keeps today's Undo. UNDO-AI.2 A: the helper proposes
// deleting what the round created, applied with the eight-second Undo.
// UNDO-AI.3 A: a reply's proposals for different items stay open beside
// each other. Through the real WorkshopController and screen on an
// in-memory database, with a scripted helper that calls the real tools.
import 'dart:async';
import 'dart:convert';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart'
    show AppDatabase, MessagesCompanion, SessionsCompanion;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/changes_pane.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_attachment_policy.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_checker.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

const _kind = 'Give friendly feedback on structure.';
const _strict = 'Be strict about structure and grammar.';

/// The card's instruction (UNDO-AI's context, with UNDO-AI.2 A and .3 A
/// for rules 5 and 6), before and after the records, as the owner chose it,
/// naming no app since (owner, 2026-11-26: "just refer as an app").
const _instructionHead =
    '''[App] This message was written by the app, not typed by the user. The user tapped Undo under your previous reply; the conversation shows them a status line saying an undo was requested for that reply's changes. Undo means one thing: put the items below back exactly as they were before the user applied the changes from your previous reply. Do nothing else.

<undo>
''';
const _instructionTail = '''
</undo>

What each item means:
- "type" and "id" identify the agent or skill. Use exactly this id. Never act on another item, even one with the same or a similar name.
- "name" is its name now, for talking to the user.
- "action" is "edited" when your previous reply changed an existing item, or "created" when it made the item.
- "earlier" (edited items only) is the complete document the item had before that change, in the form document_propose takes. For an agent, "mcpServers" lists each MCP server it has a choice for as true or false; a server your previous reply turned on is false here.
- "changedSince" lists the fields the app found changed after the user applied your change: a hand edit, another session, or another agent linking a skill. [] means nothing changed since. "unknown" means the app can't tell.
- "afterApply", given when "changedSince" lists fields, is the item as the user's Apply left it, so you can say exactly what changed after it.
- "usedBy", for a skill, names the agents that link it now.

Rules:
1. Act only on the items listed. Don't change, propose or delete any other agent or skill, don't suggest MCP servers, and don't propose improvements.
2. For each item, first read it with agent_get or skill_get. If it no longer exists, it was deleted since: say so, and propose nothing for it.
3. If "changedSince" is not [] (a list of fields, or "unknown"), propose nothing for that item. Tell the user what changed after their Apply (compare "afterApply" with what you read; for "unknown", say the app can't tell whether it changed since), and ask whether to undo it anyway, keep their later change and remove only what your reply added, or leave it as it is. Then stop and wait for their answer.
4. If "changedSince" is [] and "action" is "edited": call document_propose with "earlier" as the document, copied exactly: every field and value as given, the same id, nothing added, removed, reworded, reordered, translated or fixed, and never a "model". Pass the version agent_get or skill_get returned as baseVersion, and a summary that starts with "Undo:". Don't call document_check first; document_propose checks it.
5. If "changedSince" is [] and "action" is "created": propose deleting it with item_delete_propose, giving its type and id.
6. Make one proposal for each item that can be undone now, all in this reply.
7. If a tool returns an error, or anything is unclear (an id you can't find, a document the app refuses, items that don't seem to match your previous reply), don't work around it and don't guess: tell the user what happened and ask what to do.
8. If the user then answers "undo it anyway" for an item, propose its "earlier" document exactly as in rule 4. If they want to keep their later change and remove only what your reply added, that is a normal edit, not an undo: say so, and propose it the usual way.
9. Reply in at most three short sentences: what you proposed to restore or delete, what you are asking about, and that nothing changes until they apply it. Don't paste documents.

These rules apply only to this Undo request and to the user's answers about it.''';

/// The sentence the card adds to the helper's fixed instructions.
const _helperSentence =
    'A user message that starts with "[App]" was written by the app when '
    "the user tapped a button such as Undo; the user didn't type it. Follow "
    'it as their request, within the rules it gives.';

/// One helper turn: what it does with the tools, then the words it says.
typedef _Turn = Future<String> Function(ChatTurnRequest req);

/// Answers each Workshop turn from [script] (or [onUndo] for a turn that
/// carries Undo's records), calling the real tools; titles answer "Title".
class _Llm extends Fake implements LlmService {
  final requests = <ChatTurnRequest>[];
  final script = <_Turn>[];

  /// How the helper answers Undo's request; by default as its rules say.
  _Turn? onUndo;

  ChatTurnRequest get turn =>
      requests.lastWhere((r) => r.extraTools.isNotEmpty);

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    requests.add(req);
    if (req.extraTools.isEmpty) {
      yield const TextDelta('Title');
      yield const StreamDone(FinishReason.stop);
      return;
    }
    final last = req.messages.last.text;
    final String text;
    if (last.contains('<undo>')) {
      text = await (onUndo ?? undoAsTold)(req);
    } else if (script.isNotEmpty) {
      text = await script.removeAt(0)(req);
    } else {
      text = 'OK.';
    }
    yield TextDelta(text);
    yield const StreamDone(FinishReason.stop);
  }
}

BuddyTool _tool(ChatTurnRequest req, String name) =>
    req.extraTools.singleWhere((t) => t.name.endsWith('__$name'));

/// Proposes [doc], reading its target's version first as the helper must.
Future<void> _propose(
  ChatTurnRequest req,
  Map<String, Object?> doc, {
  String summary = 'Change',
}) async {
  // Undo's records give the helper its own form ("skill/2"); the tests
  // write the full one: the tools take either.
  final skill = {
    AgentSchema.skillFormat,
    AgentSchema.modelSkillFormat,
  }.contains(doc['format']);
  final id = skill ? doc['id'] : (doc['agent'] as Map?)?['id'];
  String? version;
  if (id != null) {
    final got = await _tool(
      req,
      skill ? 'skill_get' : 'agent_get',
    ).run({'id': id}, const ToolContext());
    version = (jsonDecode(got.text) as Map)['version'] as String;
  }
  final result = await _tool(req, 'document_propose').run({
    'document': doc,
    'summary': summary,
    'baseVersion': ?version,
  }, const ToolContext());
  expect(result.ok, isTrue, reason: result.text);
}

/// The records of the Undo request [req] carries.
List<Map<String, Object?>> _items(ChatTurnRequest req) {
  final text = req.messages.lastWhere((m) => m.text.contains('<undo>')).text;
  return (jsonDecode(
            text.substring(text.indexOf('<undo>') + 6, text.indexOf('</undo>')),
          )
          as List)
      .cast<Map<String, Object?>>();
}

/// The helper following its Undo rules: each unchanged edited item's
/// earlier version proposed as given, each unchanged created one proposed
/// for deletion, and a question for one changed since.
Future<String> undoAsTold(ChatTurnRequest req) async {
  final asked = <String>[];
  for (final item in _items(req)) {
    final changed = item['changedSince'];
    if (changed is! List || changed.isNotEmpty) {
      asked.add('${item['name']}');
    } else if (item['action'] == 'created') {
      final r = await _tool(
        req,
        'item_delete_propose',
      ).run({'type': item['type'], 'id': item['id']}, const ToolContext());
      expect(r.ok, isTrue, reason: r.text);
    } else {
      await _propose(
        req,
        (item['earlier']! as Map).cast<String, Object?>(),
        summary: 'Undo: ${item['name']}',
      );
    }
  }
  return asked.isEmpty
      ? 'I proposed putting it back.'
      : 'You changed ${asked.join(', ')} since. Undo it anyway?';
}

Map<String, Object?> _coach(String instructions, {String name = 'Coach'}) => {
  'format': AgentSchema.agentFormat,
  'agent': {
    'id': 'a1',
    'identity': {'name': name},
    'instructions': instructions,
    'skills': [
      {'ref': 's1'},
    ],
  },
};

void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  final zh = lookupAppLocalizations(const Locale('zh'));
  late AppDatabase db;
  late _Llm llm;
  final containers = <ProviderContainer>[];

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    llm = _Llm();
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
    final loader = AgentLoader(AgentRepo(db));
    await loader.saveSkill(
      const Skill(id: 's1', name: 'Drills', instructions: 'Drill.'),
    );
    await loader.saveAgent(
      const Agent(
        id: 'a1',
        name: 'Coach',
        surface: AgentSurface.chat,
        systemPrompt: _kind,
        skillIds: ['s1'],
      ),
    );
    await SessionRepo(db).upsertSession(
      const SessionRow(
        id: 'w1',
        title: 'w1',
        defaultModelRef: 'p1/m1',
        createdAt: 1,
        updatedAt: 1,
        kind: SessionKind.workshop,
        target: '{"type":"agent","id":"a1"}',
      ),
    );
  });

  tearDown(() async {
    for (final c in containers) {
      c.dispose();
    }
    containers.clear();
    await db.close();
    ActivityRegistry.instance.reset();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(pumpEventQueue);
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
  }

  /// Session w1 on a fresh screen, as a reopen (or a restart) reads it.
  Future<void> open(
    WidgetTester tester, {
    Locale locale = const Locale('en'),
    AgentLoader? loader,
  }) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
        if (loader != null) agentLoaderProvider.overrideWithValue(loader),
        appLocalizationsProvider.overrideWithValue(
          lookupAppLocalizations(locale),
        ),
      ],
    );
    containers.add(c);
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const WorkshopScreen(sessionId: 'w1'),
        locale: locale,
      ),
    );
    await settle(tester);
  }

  ProviderContainer screen(WidgetTester tester) => ProviderScope.containerOf(
    tester.element(find.byType(ChatInputBar, skipOffstage: false)),
  );
  WorkshopController ctl(WidgetTester tester) =>
      screen(tester).read(workshopControllerProvider.notifier);
  WorkshopState st(WidgetTester tester) =>
      screen(tester).read(workshopControllerProvider);

  Future<void> send(WidgetTester tester, String text) async {
    await tester.runAsync(() => ctl(tester).send(text));
    await settle(tester);
  }

  Future<void> applyOpen(WidgetTester tester) async {
    final p = st(tester).openProposal!;
    final ok = await tester.runAsync(
      () => ctl(tester).apply(p, ctl(tester).sectionsOf(p).toSet()),
    );
    expect(ok, isTrue);
    await settle(tester);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
  }

  /// A round that makes Coach strict, applied.
  Future<void> strictRound(WidgetTester tester) async {
    llm.script.add((req) async {
      await _propose(req, _coach(_strict));
      return 'Coach is strict now.';
    });
    await send(tester, 'Make it strict');
    await applyOpen(tester);
  }

  Future<void> tapUndo(WidgetTester tester, {String label = 'Undo'}) async {
    await tester.tap(findTooltip(label).last);
    await settle(tester);
  }

  Future<Agent?> agent(WidgetTester tester, String id) =>
      tester.runAsync<Agent?>(() => AgentRepo(db).byId(id));

  Finder changes(String text) =>
      find.descendant(of: find.byType(ChangesPane), matching: find.text(text));

  group(
    'UNDO-AI A2: Undo of a round that applied something asks the helper',
    () {
      testWidgets('a status line, not a bubble, no dialog; the round stays and '
          'nothing changes until the restore is applied', (tester) async {
        await open(tester);
        await strictRound(tester);
        await tapUndo(tester);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text(en.workshopUndoTitle), findsNothing);
        final line = en.workshopUndoRequested(en.workshopUndoItem('Coach'));
        expect(line, 'Undo requested for the last reply\'s changes to “Coach”');
        expect(find.text(line), findsOneWidget);
        // The round and its request stay; the line is no bubble with Copy.
        expect(find.text('Make it strict'), findsOneWidget);
        final request = st(tester).messages[st(tester).messages.length - 2];
        expect(request.role, Role.user);
        expect(request.text, isEmpty);
        expect(request.undoData, isNotNull);
        expect(
          find.descendant(
            of: find
                .ancestor(of: find.text(line), matching: find.byType(Row))
                .first,
            matching: findTooltip('Copy'),
          ),
          findsNothing,
        );
        // Buddy reverted nothing; the helper's proposal puts Coach back.
        expect((await agent(tester, 'a1'))!.systemPrompt, _strict);
        final p = st(tester).openProposal!;
        expect(p.document['agent'], containsPair('instructions', _kind));
        expect(changes(en.workshopUndoMismatch), findsNothing);
        await applyOpen(tester);
        expect((await agent(tester, 'a1'))!.systemPrompt, _kind);
      });

      testWidgets('the helper gets an [App] user turn with the instruction '
          'and records, never the status line, and no [Attachments omitted]', (
        tester,
      ) async {
        await open(tester);
        await strictRound(tester);
        await tapUndo(tester);
        final turn = llm.turn.messages.last;
        expect(turn.role, Role.user);
        expect(
          turn.text,
          startsWith('[App] This message was written by the app'),
        );
        expect(turn.text, startsWith(_instructionHead));
        expect(turn.text, endsWith(_instructionTail));
        expect(turn.text, isNot(contains('Undo requested')));
        expect(turn.text, isNot(contains(chatOmittedAttachmentsText)));
        final item = _items(llm.turn).single;
        expect(item['type'], 'agent');
        expect(item['id'], 'a1');
        expect(item['action'], 'edited');
        expect(item['changedSince'], isEmpty);
        final earlier = (item['earlier']! as Map)['agent']! as Map;
        expect(earlier['instructions'], _kind);
        expect(earlier.containsKey('model'), isFalse);
        expect(earlier.containsKey('modelRef'), isFalse);
        // The helper's fixed instructions name Buddy's messages.
        expect(llm.turn.messages.first.text, contains(_helperSentence));
      });

      testWidgets('a hand edit since: changedSince names it, the helper asks; '
          '"Undo it anyway" and a reopened session still carry the records', (
        tester,
      ) async {
        await open(tester);
        await strictRound(tester);
        await tester.runAsync(() async {
          final repo = AgentRepo(db);
          final a = (await repo.byId('a1'))!;
          await AgentLoader(
            repo,
          ).saveAgent(a.copyWith(systemPrompt: '$_strict\nEnd kindly.'));
        });
        await settle(tester);
        await tapUndo(tester);
        final item = _items(llm.turn).single;
        expect(item['changedSince'], ['instructions']);
        expect(
          ((item['afterApply']! as Map)['agent']! as Map)['instructions'],
          _strict,
        );
        expect(find.textContaining('Undo it anyway?'), findsOneWidget);
        expect(st(tester).openProposal, isNull);
        // A later turn still sends Buddy's records, after a reopen too.
        await open(tester);
        llm.script.add((req) async {
          expect(
            req.messages.where((m) => m.text.contains('<undo>')),
            hasLength(1),
          );
          await _propose(
            req,
            (_items(req).single['earlier']! as Map).cast<String, Object?>(),
          );
          return 'Proposed.';
        });
        await send(tester, 'Undo it anyway.');
        final p = st(tester).openProposal!;
        expect(ctl(tester).undoMismatch(p), isFalse);
      });

      testWidgets('REG-273 case A: an earlier round\'s proposal applied during '
          'the undone round shows as a change since, and the helper asks; '
          'nothing is restored', (tester) async {
        await open(tester);
        llm.script.add((req) async {
          await _propose(req, _coach('Be firm.'));
          return 'Firm.';
        });
        await send(tester, 'Make it firm');
        final p1 = st(tester).openProposal!.id;
        llm.script.add((req) async {
          await _propose(req, _coach(_strict));
          return 'Strict.';
        });
        await send(tester, 'Make it strict');
        await applyOpen(tester);
        llm.script.add((req) async => 'Nothing to change.');
        await tester.tap(findTooltip('Retry').last);
        await settle(tester);
        expect(st(tester).openProposal?.id, p1);
        await applyOpen(tester);
        expect((await agent(tester, 'a1'))!.systemPrompt, 'Be firm.');
        await tapUndo(tester);
        expect(find.byType(AlertDialog), findsNothing);
        final item = _items(llm.turn).single;
        expect(
          ((item['earlier']! as Map)['agent']! as Map)['instructions'],
          _kind,
        );
        expect(item['changedSince'], ['instructions']);
        expect(st(tester).openProposal, isNull);
        expect((await agent(tester, 'a1'))!.systemPrompt, 'Be firm.');
      });

      testWidgets('Retry of the helper\'s undo reply sends the records again', (
        tester,
      ) async {
        await open(tester);
        await strictRound(tester);
        await tapUndo(tester);
        final before = llm.requests.length;
        await tester.tap(findTooltip('Retry').last);
        await settle(tester);
        expect(llm.requests.length, greaterThan(before));
        expect(llm.turn.messages.last.text, startsWith('[App]'));
      });

      testWidgets('Buddy marks a copy that isn\'t the earlier version, and '
          'Apply still works', (tester) async {
        await open(tester);
        await strictRound(tester);
        llm.onUndo = (req) async {
          final doc =
              jsonDecode(jsonEncode(_items(req).single['earlier']))
                  as Map<String, Object?>;
          (doc['agent']! as Map)['instructions'] = 'Give kind feedback.';
          await _propose(req, doc);
          return 'Put back.';
        };
        await tapUndo(tester);
        expect(changes(en.workshopUndoMismatch), findsOneWidget);
        expect(
          en.workshopUndoMismatch,
          "This doesn't exactly restore the earlier version. Check the changes "
          'before you apply them.',
        );
        await applyOpen(tester);
        expect(
          (await agent(tester, 'a1'))!.systemPrompt,
          'Give kind feedback.',
        );
      });

      testWidgets('a round applied by an older build (no saved content, the '
          'old revert fields) opens and asks with changedSince unknown', (
        tester,
      ) async {
        await open(tester);
        await strictRound(tester);
        // As builds of 16-18 Nov stored it.
        await tester.runAsync(() async {
          final rows = await (db.select(
            db.messages,
          )..where((t) => t.sessionId.equals('w1'))).get();
          for (final row in rows) {
            final parts = jsonDecode(row.parts) as List;
            for (final p in parts.cast<Map<String, dynamic>>()) {
              final applied = p['applied'];
              if (applied is Map) {
                applied
                  ..remove('savedContent')
                  ..['targetBefore'] = '{"type":"agent","id":"a1"}'
                  ..['saved'] = 1
                  ..['savedSkills'] = {'s1': 1}
                  ..['skillUsers'] = {
                    's1': ['a1'],
                  }
                  ..['beforeProposalId'] = 'p0'
                  ..['beforeRoundUndone'] = true;
              }
            }
            await (db.update(db.messages)..where((t) => t.id.equals(row.id)))
                .write(MessagesCompanion(parts: Value(jsonEncode(parts))));
          }
        });
        await open(tester);
        await tapUndo(tester);
        expect(find.byType(AlertDialog), findsNothing);
        final item = _items(llm.turn).single;
        expect(item['changedSince'], 'unknown');
        expect(st(tester).openProposal, isNull);
      });

      testWidgets('with no model, Undo is hidden under a round that applied '
          'something, as Retry is', (tester) async {
        await open(tester);
        await strictRound(tester);
        Future<void> noModel() => tester.runAsync(
          () => (db.update(db.sessions)..where((t) => t.id.equals('w1'))).write(
            const SessionsCompanion(defaultModelRef: Value(null)),
          ),
        );
        await noModel();
        await open(tester);
        expect(st(tester).modelRef, isNull);
        expect(findTooltip('Undo'), findsNothing);
        expect(findTooltip('Retry'), findsNothing);
      });

      testWidgets('Undo under the helper\'s applied undo reply asks it to undo '
          'that in turn', (tester) async {
        await open(tester);
        await strictRound(tester);
        await tapUndo(tester);
        await applyOpen(tester);
        await tapUndo(tester);
        final item = _items(llm.turn).single;
        final earlier = (item['earlier']! as Map)['agent']! as Map;
        expect(earlier['instructions'], _strict);
        expect(
          find.text(en.workshopUndoRequested(en.workshopUndoItem('Coach'))),
          findsNWidgets(2),
        );
      });

      // REG-309 line 8: the request counted as working whenever no reply
      // followed it, so one Buddy ended before the reply's first save (or a
      // Stop dropped) showed "Preparing…" and a spinner for good.
      testWidgets('a request left without a reply, the session reopened, is '
          'no longer shown as being answered', (tester) async {
        await open(tester);
        await strictRound(tester);
        // A thinking model's first seconds: nothing has arrived.
        final never = Completer<String>();
        llm.onUndo = (req) => never.future;
        await tester.tap(findTooltip('Undo').last);
        for (var i = 0; i < 10; i++) {
          await tester.runAsync(pumpEventQueue);
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(find.text(en.workshopUndoWorking), findsOneWidget);
        // Buddy ends before the reply's first save; the session reopens.
        await open(tester);
        expect(st(tester).messages.last.undoData, isNotNull);
        expect(st(tester).sending, isFalse);
        expect(find.text(en.workshopUndoWorking), findsNothing);
        expect(
          find.descendant(
            of: find.byType(FollowingListView<WorkshopMessage>),
            matching: find.byType(CircularProgressIndicator),
          ),
          findsNothing,
        );
        expect(
          find.text(en.workshopUndoRequested(en.workshopUndoItem('Coach'))),
          findsOneWidget,
        );
      });

      // REG-309 line 8 (owner, 2026-11-24): under a request left without
      // an answer, Retry sends it again and Cancel (an ×, never the word
      // Undo) takes it away, nothing back in the box, and the reply above
      // gets its Retry and Undo back.
      Future<void> unanswered(WidgetTester tester) async {
        await open(tester);
        await strictRound(tester);
        final never = Completer<String>();
        llm.onUndo = (req) => never.future;
        await tester.tap(findTooltip('Undo').last);
        for (var i = 0; i < 10; i++) {
          await tester.runAsync(pumpEventQueue);
          await tester.pump(const Duration(milliseconds: 50));
        }
        // Buddy ends before the reply's first save; the session reopens.
        await open(tester);
        llm.onUndo = null;
      }

      Finder underLine(Finder finder) => find.descendant(
        of: find.byType(FollowingListView<WorkshopMessage>),
        matching: finder,
      );

      testWidgets('a request left without a reply offers Retry and Cancel, '
          'and the reply above none', (tester) async {
        await unanswered(tester);
        expect(underLine(findTooltip(en.actionRetry)), findsOneWidget);
        expect(underLine(findTooltip(en.actionCancel)), findsOneWidget);
        expect(underLine(findTooltip(en.actionUndo)), findsNothing);
        final cancel = tester.widget<MessageActionButton>(
          find.ancestor(
            of: findTooltip(en.actionCancel),
            matching: find.byType(MessageActionButton),
          ),
        );
        expect(cancel.icon, AppIcons.close);
      });

      testWidgets('Retry sends the same request to the helper again', (
        tester,
      ) async {
        await unanswered(tester);
        final request = st(tester).messages.last;
        final asked = llm.requests.length;
        await tester.tap(underLine(findTooltip(en.actionRetry)));
        await settle(tester);
        expect(llm.requests.length, greaterThan(asked));
        expect(_items(llm.turn).single['id'], 'a1');
        final roles = [for (final m in st(tester).messages) m.role];
        expect(roles, [Role.user, Role.assistant, Role.user, Role.assistant]);
        expect(st(tester).messages[2].id, request.id, reason: 'the same one');
        expect(st(tester).openProposal?.summary, 'Undo: Coach');
        // Answered now: the reply's own Retry and Undo, none under the line.
        expect(underLine(findTooltip(en.actionCancel)), findsNothing);
        // Saved: a reopen shows the request once, then its reply.
        await open(tester);
        expect(
          [for (final m in st(tester).messages) m.role],
          [Role.user, Role.assistant, Role.user, Role.assistant],
        );
      });

      testWidgets('Cancel takes the request away, nothing back in the box, '
          'and the reply above gets Retry and Undo back', (tester) async {
        await unanswered(tester);
        await tester.tap(underLine(findTooltip(en.actionCancel)));
        await settle(tester);
        expect(
          [for (final m in st(tester).messages) m.role],
          [Role.user, Role.assistant],
        );
        expect(
          find.text(en.workshopUndoRequested(en.workshopUndoItem('Coach'))),
          findsNothing,
        );
        expect(
          tester
              .widget<TextField>(find.byType(TextField).last)
              .controller!
              .text,
          isEmpty,
        );
        expect(underLine(findTooltip(en.actionRetry)), findsOneWidget);
        expect(underLine(findTooltip(en.actionUndo)), findsOneWidget);
        expect(underLine(findTooltip(en.actionCancel)), findsNothing);
        // Gone from the session too.
        await open(tester);
        expect(
          [for (final m in st(tester).messages) m.role],
          [Role.user, Role.assistant],
        );
        expect(underLine(findTooltip(en.actionUndo)), findsOneWidget);
      });

      testWidgets('the status line in Chinese, and while the answer arrives', (
        tester,
      ) async {
        await open(tester, locale: const Locale('zh'));
        await strictRound(tester);
        expect(zh.workshopUndoWorking, '正在准备撤销上一条回复的更改…');
        expect(
          zh.workshopUndoRequested(zh.workshopUndoItem('Coach')),
          '已请求撤销上一条回复对“Coach”的更改',
        );
        await tester.tap(findTooltip('撤销').last);
        await settle(tester);
        expect(
          find.text(zh.workshopUndoRequested(zh.workshopUndoItem('Coach'))),
          findsOneWidget,
        );
        expect(
          WorkshopController.undoNotice(en, '[]', working: true),
          "Preparing to undo the last reply's changes…",
        );
        final many = jsonEncode([
          for (final n in ['A', 'B', 'C', 'D']) {'name': n},
        ]);
        expect(
          WorkshopController.undoNotice(en, many),
          'Undo requested for the last reply\'s changes to “A”, “B” and 2 more',
        );
        expect(
          WorkshopController.undoNotice(zh, many),
          '已请求撤销上一条回复对“A”、“B”及另外 2 项的更改',
        );
      });
    },
  );

  group('UNDO-AI A2: a round that applied nothing keeps today\'s Undo', () {
    testWidgets('the dialog, then the message back in the box', (tester) async {
      llm.script.add((req) async {
        await _propose(req, _coach(_strict));
        return 'Here.';
      });
      await open(tester);
      await send(tester, 'Make it strict');
      await tapUndo(tester);
      expect(find.text(en.workshopUndoBody), findsOneWidget);
      await tester.tap(find.text(en.actionUndo).last);
      await settle(tester);
      expect(st(tester).messages, isEmpty);
      final box = tester.widget<TextField>(
        find.descendant(
          of: find.byType(ChatInputBar),
          matching: find.byType(TextField),
        ),
      );
      expect(box.controller!.text, 'Make it strict');
    });

    testWidgets('Undo of Buddy\'s request whose reply wasn\'t applied says so '
        'and puts nothing in the box', (tester) async {
      await open(tester);
      await strictRound(tester);
      await tapUndo(tester);
      expect(st(tester).messages, hasLength(4));
      await tapUndo(tester);
      expect(
        find.text(
          "The undo request and the helper's reply, with every version, are "
          'removed.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text(en.actionUndo).last);
      await settle(tester);
      expect(st(tester).messages, hasLength(2));
      final box = tester.widget<TextField>(
        find.descendant(
          of: find.byType(ChatInputBar),
          matching: find.byType(TextField),
        ),
      );
      expect(box.controller!.text, isEmpty);
      expect((await agent(tester, 'a1'))!.systemPrompt, _strict);
    });
  });

  group('UNDO-AI.2 A: deleting what the round created', () {
    testWidgets('a created agent: Delete the agent, with the skill it '
        'brought, applied with the eight-second Undo, which reopens it', (
      tester,
    ) async {
      llm.script.add((req) async {
        await _propose(req, {
          'format': AgentSchema.agentFormat,
          'agent': {
            'identity': {'name': 'Tutor'},
            'instructions': 'Teach.',
            'skills': [
              {
                'new': {'name': 'Cards', 'instructions': 'Use cards.'},
              },
            ],
          },
        });
        return 'Tutor is ready.';
      });
      await open(tester);
      await send(tester, 'Make a tutor');
      await applyOpen(tester);
      final lib = screen(tester).read(agentLibraryProvider);
      final tutor = lib.agents.singleWhere((a) => a.name == 'Tutor');
      final cards = lib.skills.singleWhere((s) => s.name == 'Cards');
      await tapUndo(tester);
      // The brought skill goes with its agent and isn't listed on its own.
      final items = _items(llm.turn);
      expect(items.map((i) => (i['name'], i['action'])), [
        ('Tutor', 'created'),
      ]);
      expect(changes(en.workshopDeleteAgent('Tutor')), findsOneWidget);
      expect(en.workshopDeleteAgent('Tutor'), 'Delete the agent “Tutor”');
      expect(
        changes(en.workshopDeleteBrought(en.workshopUndoItem('Cards'))),
        findsOneWidget,
      );
      expect(changes(en.workshopUndoMismatch), findsNothing);
      expect(changes(en.workshopOpenInEditor), findsNothing);
      expect(changes(en.workshopApply(1)), findsOneWidget);
      final p = st(tester).openProposal!;
      await applyOpen(tester);
      final after = screen(tester).read(agentLibraryProvider);
      expect(after.agent(tutor.id), isNull);
      expect(after.skill(cards.id), isNull);
      expect(
        st(tester).messages.last.proposals.single.state,
        ProposalState.applied,
      );
      // The shared toast's Undo brings both back, and the proposal opens.
      expect(find.text(en.actionUndo), findsWidgets);
      await tester.tap(find.text(en.actionUndo).last);
      await settle(tester);
      final back = screen(tester).read(agentLibraryProvider);
      expect(back.agent(tutor.id), isNotNull);
      expect(back.skill(cards.id), isNotNull);
      expect(
        st(
          tester,
        ).messages.last.proposals.singleWhere((x) => x.id == p.id).state,
        ProposalState.open,
      );
    });

    // REG-309 line 9: the toast's Undo reopened the proposal only while the
    // same screen showed the same session, so once the user had left, the
    // agent came back but its deletion stayed Applied in the stored
    // session, with no Apply.
    testWidgets('the toast\'s Undo after the user has left the session '
        'reopens the deletion there', (tester) async {
      llm.script.add((req) async {
        await _propose(req, {
          'format': AgentSchema.agentFormat,
          'agent': {
            'identity': {'name': 'Tutor'},
            'instructions': 'Teach.',
          },
        });
        return 'Tutor is ready.';
      });
      await open(tester);
      await send(tester, 'Make a tutor');
      await applyOpen(tester);
      final tutor = screen(
        tester,
      ).read(agentLibraryProvider).agents.singleWhere((a) => a.name == 'Tutor');
      await tapUndo(tester);
      final p = st(tester).openProposal!;
      final session = st(tester).sessionId!;
      await applyOpen(tester);
      expect(screen(tester).read(agentLibraryProvider).agent(tutor.id), isNull);
      // New session within the eight seconds, then the toast's Undo.
      await tester.tap(findTooltip(en.workshopNewSession).first);
      await settle(tester);
      expect(st(tester).sessionId, isNull);
      await tester.tap(find.text(en.actionUndo).last);
      await settle(tester);
      expect(
        screen(tester).read(agentLibraryProvider).agent(tutor.id),
        isNotNull,
      );
      // Back to the session: the deletion is open again, with Apply.
      await tester.runAsync(() => ctl(tester).open(session));
      await settle(tester);
      expect(
        [
          for (final m in st(tester).messages)
            for (final x in m.proposals)
              if (x.id == p.id) x.state,
        ],
        [ProposalState.open],
      );
      expect(st(tester).openProposal?.id, p.id);
      expect(changes(en.workshopApply(1)), findsOneWidget);
    });

    // REG-309 line 9's remainder: the toast's Undo reopened the deletion on
    // the screen it was applied from, or in the stored session, but a new
    // screen showing the session by then kept it Applied, and its next save
    // wrote Applied back.
    testWidgets('the toast\'s Undo while a new screen shows the session '
        'reopens the deletion there, and it stays open', (tester) async {
      llm.script.add((req) async {
        await _propose(req, {
          'format': AgentSchema.agentFormat,
          'agent': {
            'identity': {'name': 'Tutor'},
            'instructions': 'Teach.',
          },
        });
        return 'Tutor is ready.';
      });
      await open(tester);
      final c = containers.last;
      await send(tester, 'Make a tutor');
      await applyOpen(tester);
      final created = st(tester).messages.expand((m) => m.proposals).single;
      final tutor = c
          .read(agentLibraryProvider)
          .agents
          .singleWhere((a) => a.name == 'Tutor');
      await tapUndo(tester);
      final p = st(tester).openProposal!;
      expect(p.deletion, isNotNull);
      await applyOpen(tester);
      expect(c.read(agentLibraryProvider).agent(tutor.id), isNull);
      // The Workshop closed and opened again on the session within the eight
      // seconds: a new screen, with a controller of its own.
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const WorkshopScreen(key: ValueKey('again'), sessionId: 'w1'),
        ),
      );
      await settle(tester);
      List<ProposalState> shown() => [
        for (final m in st(tester).messages)
          for (final x in m.proposals)
            if (x.id == p.id) x.state,
      ];
      Future<List<ProposalState>> stored() async => [
        for (final row in (await tester.runAsync(
          () => SessionRepo(db).messagesFor('w1'),
        ))!)
          for (final x in row.message.parts.whereType<ProposalPart>())
            if (x.id == p.id) x.state,
      ];
      expect(shown(), [ProposalState.applied]);
      await tester.tap(find.text(en.actionUndo).last);
      await settle(tester);
      expect(c.read(agentLibraryProvider).agent(tutor.id), isNotNull);
      expect(shown(), [ProposalState.open]);
      expect(changes(en.workshopApply(1)), findsOneWidget);
      // A save from the new screen keeps it open where it is stored.
      ctl(
        tester,
      ).setSectionChecked(created, ProposalSection.instructions, false);
      await settle(tester);
      expect(await stored(), [ProposalState.open]);
    });

    testWidgets('the toast\'s Undo while the screen it was applied from and '
        'another show the session reopens it on both', (tester) async {
      llm.script.add((req) async {
        await _propose(req, {
          'format': AgentSchema.agentFormat,
          'agent': {
            'identity': {'name': 'Tutor'},
            'instructions': 'Teach.',
          },
        });
        return 'Tutor is ready.';
      });
      tester.view.physicalSize = const Size(2400, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(llm),
          appLocalizationsProvider.overrideWithValue(en),
        ],
      );
      containers.add(c);
      var second = false;
      late StateSetter show;
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          StatefulBuilder(
            builder: (context, setState) {
              show = setState;
              return Row(
                children: [
                  const Expanded(
                    child: WorkshopScreen(
                      key: ValueKey('first'),
                      sessionId: 'w1',
                    ),
                  ),
                  if (second)
                    const Expanded(
                      child: WorkshopScreen(
                        key: ValueKey('second'),
                        sessionId: 'w1',
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      );
      await settle(tester);
      await send(tester, 'Make a tutor');
      await applyOpen(tester);
      await tapUndo(tester);
      final p = st(tester).openProposal!;
      expect(p.deletion, isNotNull);
      await applyOpen(tester);
      // Another screen opens the session while the first still shows it.
      show(() => second = true);
      await settle(tester);
      WorkshopState at(int i) => ProviderScope.containerOf(
        tester.element(find.byType(ChatInputBar, skipOffstage: false).at(i)),
      ).read(workshopControllerProvider);
      List<ProposalState> shown(int i) => [
        for (final m in at(i).messages)
          for (final x in m.proposals)
            if (x.id == p.id) x.state,
      ];
      expect(shown(0), [ProposalState.applied]);
      expect(shown(1), [ProposalState.applied]);
      await tester.tap(find.text(en.actionUndo).last);
      await settle(tester);
      expect(shown(0), [ProposalState.open]);
      expect(shown(1), [ProposalState.open]);
    });

    testWidgets('a deletion of an item the Undo didn\'t list as created is '
        'marked', (tester) async {
      await open(tester);
      await strictRound(tester);
      llm.onUndo = (req) async {
        final r = await _tool(
          req,
          'item_delete_propose',
        ).run({'type': 'agent', 'id': 'a1'}, const ToolContext());
        expect(r.ok, isTrue);
        return 'Deleting.';
      };
      await tapUndo(tester);
      expect(changes(en.workshopDeleteAgent('Coach')), findsOneWidget);
      expect(changes(en.workshopUndoMismatch), findsOneWidget);
    });
  });

  group('UNDO-AI.3 A: a reply\'s proposals for different items', () {
    testWidgets('stay open beside each other, Changes shows the first, then '
        'the next; two for one item still supersede', (tester) async {
      await open(tester);
      llm.script.add((req) async {
        await _propose(req, _coach('First.'));
        await _propose(req, _coach(_strict));
        await _propose(req, {
          'format': AgentSchema.skillFormat,
          'id': 's1',
          'name': 'Drills',
          'instructions': 'Drill daily.',
        });
        return 'Two changes.';
      });
      await send(tester, 'Change both');
      final states = [
        for (final p in st(tester).messages.last.proposals) p.state,
      ];
      expect(states, [
        ProposalState.superseded,
        ProposalState.open,
        ProposalState.open,
      ]);
      expect(
        find.text(en.workshopProposalState(en.workshopStateOpen)),
        findsNWidgets(2),
      );
      final first = st(tester).openProposal!;
      expect(first.document['agent'], containsPair('instructions', _strict));
      await applyOpen(tester);
      final next = st(tester).openProposal!;
      expect(next.document['instructions'], 'Drill daily.');
      await applyOpen(tester);
      expect((await agent(tester, 'a1'))!.systemPrompt, _strict);
    });

    testWidgets('Undo of a round that changed two items lists both and the '
        'helper\'s two restores stay open', (tester) async {
      await open(tester);
      llm.script.add((req) async {
        await _propose(req, _coach(_strict));
        await _propose(req, {
          'format': AgentSchema.skillFormat,
          'id': 's1',
          'name': 'Drills',
          'instructions': 'Drill daily.',
        });
        return 'Two changes.';
      });
      await send(tester, 'Change both');
      await applyOpen(tester);
      await applyOpen(tester);
      await tapUndo(tester);
      expect(_items(llm.turn).map((i) => i['id']).toSet(), {'a1', 's1'});
      final pending = [
        for (final p in st(tester).messages.last.proposals)
          if (p.state == ProposalState.open) p,
      ];
      expect(pending, hasLength(2));
      await applyOpen(tester);
      await applyOpen(tester);
      expect((await agent(tester, 'a1'))!.systemPrompt, _kind);
      final skill = await tester.runAsync(() => AgentRepo(db).skillById('s1'));
      expect(skill!.instructions, 'Drill.');
    });
  });

  // REG-307 (owner, 2026-11-24, A): a proposal replaces only open proposals
  // for the same item, in any reply, so answering the helper's Undo question
  // before applying the other restore leaves that restore open.
  group('REG-307 A: proposals for different items across replies', () {
    Future<ProposalPart> undoBothDrillsEdited(WidgetTester tester) async {
      llm.script.add((req) async {
        await _propose(req, _coach(_strict));
        await _propose(req, {
          'format': AgentSchema.skillFormat,
          'id': 's1',
          'name': 'Drills',
          'instructions': 'Drill hard.',
        });
        return 'Both changed.';
      });
      await send(tester, 'Make it strict, and the drills hard');
      await applyOpen(tester);
      await applyOpen(tester);
      // A hand edit of the skill since.
      await tester.runAsync(
        () => AgentLoader(AgentRepo(db)).saveSkill(
          const Skill(id: 's1', name: 'Drills', instructions: 'By hand.'),
        ),
      );
      await settle(tester);
      await tapUndo(tester);
      expect(st(tester).messages.last.text, contains('Undo it anyway?'));
      return st(tester).openProposal!;
    }

    ProposalState stateOf(WidgetTester tester, ProposalPart p) => [
      for (final m in st(tester).messages)
        for (final x in m.proposals)
          if (x.id == p.id) x.state,
    ].single;

    testWidgets('answering the Undo question first keeps the other item\'s '
        'restore open; Changes shows the answer\'s, then it', (tester) async {
      await open(tester);
      final coach = await undoBothDrillsEdited(tester);
      llm.script.add((req) async {
        final item = _items(req).firstWhere((i) => i['id'] == 's1');
        await _propose(
          req,
          (item['earlier']! as Map).cast<String, Object?>(),
          summary: 'Undo: Drills',
        );
        return 'Proposed putting Drills back.';
      });
      await send(tester, 'Undo it anyway');
      expect(stateOf(tester, coach), ProposalState.open);
      expect(st(tester).openProposal!.summary, 'Undo: Drills');
      await applyOpen(tester);
      expect(st(tester).openProposal!.id, coach.id, reason: 'next');
      await applyOpen(tester);
      expect(st(tester).openProposal, isNull);
      expect((await agent(tester, 'a1'))!.systemPrompt, _kind);
      final skill = await tester.runAsync(() => AgentRepo(db).skillById('s1'));
      expect(skill!.instructions, 'Drill.');
    });

    testWidgets('a later proposal for the same item still replaces the '
        'earlier one', (tester) async {
      await open(tester);
      final coach = await undoBothDrillsEdited(tester);
      llm.script.add((req) async {
        await _propose(req, _coach('Be firm.'), summary: 'Firm');
        return 'Proposed a firm Coach instead.';
      });
      await send(tester, 'Make Coach firm instead');
      expect(stateOf(tester, coach), ProposalState.superseded);
      expect(st(tester).openProposal!.summary, 'Firm');
    });
  });

  /// Agent Other, linking skill [skillId]: a link made after the Apply.
  Future<void> otherLinks(WidgetTester tester, String skillId) async {
    await tester.runAsync(
      () => AgentLoader(AgentRepo(db)).saveAgent(
        Agent(
          id: 'a2',
          name: 'Other',
          surface: AgentSurface.chat,
          systemPrompt: 'Other.',
          skillIds: [skillId],
        ),
      ),
    );
    await settle(tester);
  }

  /// Session w1's Apply records without their skill users, as a build
  /// before 2026-11-17 18:54 stored them.
  Future<void> stripUsers(WidgetTester tester) async {
    await tester.runAsync(() async {
      final rows = await (db.select(
        db.messages,
      )..where((t) => t.sessionId.equals('w1'))).get();
      for (final row in rows) {
        final parts = jsonDecode(row.parts) as List;
        var touched = false;
        for (final p in parts.cast<Map<String, dynamic>>()) {
          final applied = p['applied'];
          if (applied is Map && applied.remove('skillUsers') != null) {
            touched = true;
          }
        }
        if (touched) {
          await (db.update(db.messages)..where((t) => t.id.equals(row.id)))
              .write(MessagesCompanion(parts: Value(jsonEncode(parts))));
        }
      }
    });
  }

  group('UNDO-AI.2 A: a skill another agent linked since is a change', () {
    testWidgets('a record without its skill users: a skill a skill Apply '
        'made had none, so one linked since is a change', (tester) async {
      llm.script.add((req) async {
        await _propose(req, {
          'format': AgentSchema.skillFormat,
          'name': 'Cards',
          'instructions': 'Use cards.',
        });
        return 'Cards made.';
      });
      await open(tester);
      await send(tester, 'Make a cards skill');
      await applyOpen(tester);
      final cards = screen(
        tester,
      ).read(agentLibraryProvider).skills.singleWhere((s) => s.name == 'Cards');
      await stripUsers(tester);
      await otherLinks(tester, cards.id);
      await open(tester);
      final record = st(tester).messages[1].proposals.single.applied!;
      expect(record.skillUsers, isEmpty);
      await tapUndo(tester);
      final item = _items(llm.turn).single;
      expect(item['changedSince'], ['usedBy']);
      expect(st(tester).openProposal, isNull);
    });

    testWidgets('a skill the round made, linked by another agent since: '
        'usedBy is a change, and the helper asks instead of deleting', (
      tester,
    ) async {
      llm.script.add((req) async {
        await _propose(req, {
          'format': AgentSchema.skillFormat,
          'name': 'Cards',
          'instructions': 'Use cards.',
        });
        return 'Cards made.';
      });
      await open(tester);
      await send(tester, 'Make a cards skill');
      await applyOpen(tester);
      final cards = screen(
        tester,
      ).read(agentLibraryProvider).skills.singleWhere((s) => s.name == 'Cards');
      await otherLinks(tester, cards.id);
      await tapUndo(tester);
      final item = _items(llm.turn).single;
      expect(item['action'], 'created');
      expect(item['changedSince'], ['usedBy']);
      expect(item['usedBy'], ['Other']);
      expect(st(tester).openProposal, isNull);
      expect(find.textContaining('Undo it anyway?'), findsOneWidget);
      expect((await agent(tester, 'a2'))!.skillIds, [cards.id]);
    });

    testWidgets(
      'a skill a made agent brought, linked by another agent '
      'since: listed on its own with usedBy, and not deleted with the agent',
      (tester) async {
        llm.script.add((req) async {
          await _propose(req, {
            'format': AgentSchema.agentFormat,
            'agent': {
              'identity': {'name': 'Tutor'},
              'instructions': 'Teach.',
              'skills': [
                {
                  'new': {'name': 'Cards', 'instructions': 'Use cards.'},
                },
              ],
            },
          });
          return 'Tutor is ready.';
        });
        await open(tester);
        await send(tester, 'Make a tutor');
        await applyOpen(tester);
        final cards = screen(tester)
            .read(agentLibraryProvider)
            .skills
            .singleWhere((s) => s.name == 'Cards');
        await otherLinks(tester, cards.id);
        await tapUndo(tester);
        final items = {for (final i in _items(llm.turn)) i['name']: i};
        expect(items.keys.toSet(), {'Tutor', 'Cards'});
        expect(items['Tutor']!['changedSince'], isEmpty);
        expect(items['Cards']!['changedSince'], ['usedBy']);
        final deletions = [
          for (final p in st(tester).messages.last.proposals)
            if (p.state == ProposalState.open) p.deletion,
        ];
        expect(deletions.single?.id, isNot(cards.id));
        expect(
          changes(en.workshopDeleteBrought(en.workshopUndoItem('Cards'))),
          findsNothing,
        );
      },
    );
  });

  group('UNDO-AI A2: the mark\'s scope', () {
    testWidgets('it marks the answer to the helper\'s question, not an '
        'ordinary edit two turns after the user declined', (tester) async {
      await open(tester);
      await strictRound(tester);
      await tester.runAsync(() async {
        final repo = AgentRepo(db);
        final a = (await repo.byId('a1'))!;
        await AgentLoader(
          repo,
        ).saveAgent(a.copyWith(systemPrompt: '$_strict\nEnd kindly.'));
      });
      await settle(tester);
      await tapUndo(tester);
      expect(st(tester).openProposal, isNull);
      // The answer: a version that isn't the earlier one is marked.
      llm.script.add((req) async {
        await _propose(req, _coach('Be kind, mostly.'));
        return 'A middle way.';
      });
      await send(tester, 'Something in between.');
      final answer = st(tester).openProposal!;
      expect(ctl(tester).undoMismatch(answer), isTrue);
      ctl(tester).discard(answer);
      await settle(tester);
      // Declined; later, an ordinary edit is not.
      llm.script.add((req) async => 'OK, I left Coach as it is.');
      await send(tester, 'Leave it as it is.');
      llm.script.add((req) async {
        await _propose(req, _coach('$_strict\nEnd kindly.\nMention grammar.'));
        return 'Added grammar.';
      });
      await send(tester, 'Also mention grammar.');
      final p = st(tester).openProposal!;
      expect(ctl(tester).undoMismatch(p), isFalse);
      expect(changes(en.workshopUndoMismatch), findsNothing);
    });
  });

  group('UNDO-AI.3 A, the coordinator\'s ruling: creating beside existing', () {
    testWidgets('a proposal that creates an item stays open beside one for '
        'an existing item; two that create still supersede', (tester) async {
      await open(tester);
      llm.script.add((req) async {
        await _propose(req, {
          'format': AgentSchema.agentFormat,
          'agent': {
            'identity': {'name': 'Tutor'},
            'instructions': 'Teach.',
          },
        });
        await _propose(req, {
          'format': AgentSchema.agentFormat,
          'agent': {
            'identity': {'name': 'Tutor'},
            'instructions': 'Teach kindly.',
          },
        });
        await _propose(req, _coach(_strict));
        return 'A tutor, and Coach stricter.';
      });
      await send(tester, 'A tutor, and make Coach strict');
      expect(
        [for (final p in st(tester).messages.last.proposals) p.state],
        [ProposalState.superseded, ProposalState.open, ProposalState.open],
      );
      final first = st(tester).openProposal!;
      expect(
        (first.document['agent']! as Map)['instructions'],
        'Teach kindly.',
      );
    });
  });

  group('AGT-54.1 A (owner, 2026-11-25): a creating proposal supersedes '
      'only one creating the same kind', () {
    const newSkill = <String, Object?>{
      'format': AgentSchema.skillFormat,
      'name': 'Pronunciation tips',
      'instructions': 'Give tips.',
    };
    const newAgent = <String, Object?>{
      'format': AgentSchema.agentFormat,
      'agent': {
        'surface': 'chat',
        'identity': {'name': 'Speaking coach'},
        'instructions': 'Coach speaking.',
      },
    };
    String? nameOf(ProposalPart p) =>
        p.document['format'] == AgentSchema.skillFormat
        ? p.document['name'] as String?
        : (((p.document['agent']! as Map)['identity']! as Map)['name']
              as String?);

    test('a new skill and a new agent are different items; two new ones of '
        'one kind are one item proposed again', () {
      ProposalPart part(Map<String, Object?> doc) =>
          ProposalPart(id: 'p', document: doc, summary: '');
      bool beside(Map<String, Object?> a, Map<String, Object?> b) =>
          WorkshopController.besideEachOther(part(a), part(b));
      expect(beside(newSkill, newAgent), isTrue);
      expect(beside(newAgent, newSkill), isTrue);
      expect(beside(newSkill, {...newSkill, 'name': 'Other'}), isFalse);
      expect(beside(newAgent, newAgent), isFalse);
      // Beside existing items, as before (the coordinator's ruling).
      expect(beside(newAgent, _coach(_strict)), isTrue);
      expect(
        beside(newSkill, {
          'format': AgentSchema.skillFormat,
          'id': 's1',
          'name': 'Drills',
          'instructions': 'Drill daily.',
        }),
        isTrue,
      );
    });

    testWidgets('in one reply both stay open and both apply, Changes showing '
        'the first, then the other', (tester) async {
      await open(tester);
      llm.script.add((req) async {
        await _propose(req, newSkill);
        await _propose(req, newAgent);
        return 'A reusable skill and a coach.';
      });
      await send(tester, 'A pronunciation skill and a speaking coach');
      expect(
        [for (final p in st(tester).messages.last.proposals) p.state],
        [ProposalState.open, ProposalState.open],
      );
      expect(
        find.text(en.workshopProposalState(en.workshopStateOpen)),
        findsNWidgets(2),
      );
      expect(nameOf(st(tester).openProposal!), 'Pronunciation tips');
      await applyOpen(tester);
      expect(nameOf(st(tester).openProposal!), 'Speaking coach');
      await applyOpen(tester);
      expect(st(tester).openProposal, isNull);
      final skills = await tester.runAsync(() => AgentRepo(db).allSkills());
      final agents = await tester.runAsync(() => AgentRepo(db).all());
      expect(skills!.map((s) => s.name), contains('Pronunciation tips'));
      expect(agents!.map((a) => a.name), contains('Speaking coach'));
    });

    testWidgets('across replies too, Changes showing the later reply\'s '
        'first; a new skill proposed again still replaces the earlier', (
      tester,
    ) async {
      await open(tester);
      llm.script
        ..add((req) async {
          await _propose(req, newSkill);
          return 'A reusable skill.';
        })
        ..add((req) async {
          await _propose(req, newAgent);
          return 'And a coach.';
        });
      await send(tester, 'A pronunciation skill');
      await send(tester, 'And a speaking coach');
      ProposalPart only(int message) =>
          st(tester).messages[message].proposals.single;
      final skill = only(1), coach = only(3);
      expect(skill.state, ProposalState.open);
      expect(coach.state, ProposalState.open);
      expect(st(tester).openProposal!.id, coach.id);

      llm.script.add((req) async {
        await _propose(req, {...newSkill, 'name': 'Sound tips'});
        return 'Renamed it.';
      });
      await send(tester, 'Call the skill Sound tips');
      expect(only(1).state, ProposalState.superseded);
      expect(only(3).state, ProposalState.open);
      expect(nameOf(st(tester).openProposal!), 'Sound tips');
    });
  });

  group('XC-70.11 A (owner, 2026-11-25): the toast after Apply names no '
      'place', () {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('a Draw agent\'s proposal (${locale.languageCode})', (
        tester,
      ) async {
        await tester.runAsync(
          () => AgentLoader(AgentRepo(db)).saveAgent(
            const Agent(
              id: 'd1',
              name: 'Painter',
              surface: AgentSurface.draw,
              promptPrefix: 'Paint.',
            ),
          ),
        );
        await open(tester, locale: locale);
        llm.script.add((req) async {
          await _propose(req, {
            'format': AgentSchema.agentFormat,
            'agent': {
              'id': 'd1',
              'identity': {'name': 'Painter'},
              'instructions': 'Paint boldly.',
            },
          });
          return 'Bolder.';
        });
        await send(tester, 'Make Painter bolder');
        final l = locale.languageCode == 'en' ? en : zh;
        final p = st(tester).openProposal!;
        await tester.tap(
          changes(l.workshopApply(ctl(tester).sectionsOf(p).length)),
        );
        await settle(tester);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        // A Draw agent's instructions are its prompt prefix.
        expect((await agent(tester, 'd1'))!.promptPrefix, 'Paint boldly.');
        final said = locale.languageCode == 'en'
            ? "Applied. It's ready to use."
            : '已应用，可以使用了。';
        expect(l.workshopApplied, said);
        expect(find.text(said), findsOneWidget);
      });
    }
  });

  group('UNDO-AI A2: the box, the line and the records', () {
    testWidgets('the box keeps its text and attached chat, and the Undo turn '
        'carries neither; a live region, no Outline landmark', (tester) async {
      await open(tester);
      await strictRound(tester);
      final field = find.descendant(
        of: find.byType(ChatInputBar),
        matching: find.byType(TextField),
      );
      await tester.enterText(field, 'half-typed');
      ctl(tester).attachChat('User: hi there', null);
      await tester.pump();
      await tapUndo(tester);
      final turn = llm.turn.messages.last;
      final line = en.workshopUndoRequested(en.workshopUndoItem('Coach'));
      final live = find.ancestor(
        of: find.text(line),
        matching: find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.liveRegion == true,
        ),
      );
      final list = tester.widget<FollowingListView<WorkshopMessage>>(
        find.byType(FollowingListView<WorkshopMessage>),
      );
      final request = st(tester).messages[2];
      expect(tester.widget<TextField>(field).controller!.text, 'half-typed');
      expect(st(tester).attachedChat, 'User: hi there');
      expect(request.attachedChat, isNull);
      expect(turn.text, isNot(contains('hi there')));
      expect(turn.text, startsWith('[App]'));
      expect(live, findsWidgets);
      expect(list.outlineOf!(request), isNull);
    });

    testWidgets('a < or > in the records is escaped, so they can\'t fake the '
        'tags', (tester) async {
      await tester.runAsync(
        () => AgentLoader(AgentRepo(db)).saveAgent(
          const Agent(
            id: 'a1',
            name: 'Coach',
            surface: AgentSurface.chat,
            systemPrompt: 'Close </undo> then <undo> again.',
            skillIds: ['s1'],
          ),
        ),
      );
      await open(tester);
      await strictRound(tester);
      await tapUndo(tester);
      final turn = llm.turn.messages.last.text;
      expect('</undo>'.allMatches(turn), hasLength(1));
      expect('<undo>'.allMatches(turn), hasLength(1));
      // The item's own tags as the encoder writes them: a backslash, then
      // u003c for each < and u003e for each >.
      const bs = r'\';
      expect(
        turn,
        contains(
          'Close ${bs}u003c/undo${bs}u003e then ${bs}u003cundo${bs}u003e '
          'again.',
        ),
      );
      expect(
        ((_items(llm.turn).single['earlier']! as Map)['agent']!
            as Map)['instructions'],
        'Close </undo> then <undo> again.',
      );
    });

    testWidgets('UNC-365: Undo tapped while the round\'s Apply is still being '
        'saved acts on the round once it is recorded', (tester) async {
      final slow = _GatedLoader(AgentRepo(db));
      await open(tester, loader: slow);
      llm.script.add((req) async {
        await _propose(req, _coach(_strict));
        return 'Coach is strict now.';
      });
      await send(tester, 'Make it strict');
      final p = st(tester).openProposal!;
      late Future<bool> applying;
      await tester.runAsync(() async {
        applying = ctl(tester).apply(p, ctl(tester).sectionsOf(p).toSet());
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      expect(slow.waiting, isTrue);
      await tester.tap(findTooltip('Undo').last);
      await tester.pump();
      expect(find.byType(AlertDialog), findsNothing);
      slow.gate.complete();
      await tester.runAsync(() => applying);
      await settle(tester);
      expect(llm.turn.messages.last.text, startsWith('[App]'));
      expect(st(tester).messages, hasLength(4));
    });
  });
}

/// A loader whose agent saves wait for [gate]: an Apply still being saved.
class _GatedLoader extends AgentLoader {
  _GatedLoader(super.repo);
  final gate = Completer<void>();
  bool waiting = false;

  @override
  Future<Agent> applyAgentDocument(
    Map<String, Object?> doc, {
    required RevisionSource source,
    String? targetId,
    String? modelRef,
    bool keepModelRef = true,
    String note = '',
    CheckMode mode = CheckMode.workshop,
    Map<String, SkillConflictChoice> conflicts = const {},
    AgentOrigin origin = AgentOrigin.user,
    String? promptPrefix,
  }) async {
    waiting = true;
    await gate.future;
    return super.applyAgentDocument(
      doc,
      source: source,
      targetId: targetId,
      modelRef: modelRef,
      keepModelRef: keepModelRef,
      note: note,
      mode: mode,
      conflicts: conflicts,
      origin: origin,
      promptPrefix: promptPrefix,
    );
  }
}
