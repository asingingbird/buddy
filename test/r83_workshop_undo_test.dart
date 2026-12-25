// Round 83 built the owner's REG-293 B for Workshop rounds applied by the
// builds of 2026-11-16 20:10 to 2026-11-18 13:02: Buddy's own Undo read
// what their Applies saved from Versions before it reverted them. The
// owner's UNDO-AI A2 (2026-11-20) retired Buddy's revert: Undo now asks the
// helper, and these older records (stored back here in the shapes those
// builds wrote, with the fields Buddy's revert used) must still open and
// follow it: the helper is told what each Apply replaced, and "unknown"
// for what changed since where the record kept no content; no Versions are
// read and nothing is reverted. Through the real WorkshopController and
// its screen's Undo on an in-memory database.
import 'dart:async';
import 'dart:convert';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart'
    show AppDatabase, MessagesCompanion;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

class _Answer {
  const _Answer(this.text, {this.document});
  final String text;
  final Map<String, Object?>? document;
}

class _Background implements StreamBackgroundCoordinator {
  final timeOut = StreamController<void>.broadcast(sync: true);
  @override
  Stream<void> get expired => timeOut.stream;
  @override
  Stream<void> get backgrounded => const Stream.empty();
  @override
  Future<void> updateActiveStreams(
    StreamSource source,
    int activeStreams,
  ) async {}
  @override
  Future<void> dispose() => timeOut.close();
}

/// Answers each Workshop turn from [script], proposing its document as the
/// helper does (reading the target's version first); titles answer "Title".
class _Llm extends Fake implements LlmService {
  final script = <_Answer>[];

  /// The records each Undo request carried, as the helper read them.
  final undone = <List<Map<String, Object?>>>[];

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    if (req.extraTools.isEmpty) {
      yield const TextDelta('Title');
      yield const StreamDone(FinishReason.stop);
      return;
    }
    final asked = req.messages.last.text;
    if (asked.contains('<undo>')) {
      undone.add(
        (jsonDecode(
                  asked.substring(
                    asked.indexOf('<undo>') + 6,
                    asked.indexOf('</undo>'),
                  ),
                )
                as List)
            .cast<Map<String, Object?>>(),
      );
      yield const TextDelta('What changed since? Shall I undo it anyway?');
      yield const StreamDone(FinishReason.stop);
      return;
    }
    final a = script.isEmpty ? const _Answer('Again.') : script.removeAt(0);
    if (a.document case final doc?) {
      final skillDoc = doc['format'] == AgentSchema.skillFormat;
      final id = skillDoc ? doc['id'] : (doc['agent'] as Map?)?['id'];
      String? version;
      if (id != null) {
        final read = req.extraTools.singleWhere(
          (t) => t.name.endsWith(skillDoc ? '__skill_get' : '__agent_get'),
        );
        final got = await read.run({'id': id}, const ToolContext());
        version = (jsonDecode(got.text) as Map)['version'] as String;
      }
      final tool = req.extraTools.singleWhere(
        (t) => t.name.endsWith('__document_propose'),
      );
      final result = await tool.run({
        'document': doc,
        'summary': 'Change',
        'baseVersion': ?version,
      }, const ToolContext());
      expect(result.ok, isTrue, reason: result.text);
      yield ToolRan(
        tool.name,
        query: '',
        ok: result.ok,
        engineId: '',
        detail: result.text,
      );
    }
    yield TextDelta(a.text);
    yield const StreamDone(FinishReason.stop);
  }
}

/// Coach's instructions as [instructions], keeping its skill Drills.
Map<String, Object?> _coach(String instructions) => {
  'format': AgentSchema.agentFormat,
  'agent': {
    'id': 'a1',
    'identity': {'name': 'Coach'},
    'instructions': instructions,
    'skills': [
      {'ref': 's1'},
    ],
  },
};

/// A new agent Tutor with a new skill [skill] of its own.
Map<String, Object?> _tutor(String skill) => {
  'format': AgentSchema.agentFormat,
  'agent': {
    'identity': {'name': 'Tutor'},
    'instructions': 'Teach.',
    'skills': [
      {
        'new': {'name': skill, 'instructions': 'Use cards.'},
      },
    ],
  },
};

/// An Apply record as each older build wrote it: [content] keeps what the
/// Apply saved (from 18 Nov 09:18), and the fields of Buddy's own revert
/// that build wrote beside it.
enum _Build {
  /// 16 Nov 20:10 to 17 Nov 18:54: the version replaced, nothing else
  /// (no skill links either).
  bare(content: false, extra: {}),

  /// 17 Nov 18:54 to 18 Nov 09:18: the Apply's timestamps and skill links.
  stamped(
    content: false,
    extra: {
      'targetBefore': '{"type":"agent","id":"a1"}',
      'saved': 1,
      'savedSkills': {'s1': 1},
      'skillUsers': {
        's1': ['a1'],
      },
    },
  ),

  /// 18 Nov 09:18 to 13:02: what it saved too.
  saved(
    content: true,
    extra: {'targetBefore': '{"type":"agent","id":"a1"}', 'saved': 1},
  ),

  /// 18 Nov 13:02 to 20 Nov: which proposal made the replaced version too.
  provenance(
    content: true,
    extra: {
      'targetBefore': '{"type":"agent","id":"a1"}',
      'saved': 1,
      'beforeProposalId': 'p0',
      'beforeRoundUndone': true,
    },
  );

  const _Build({required this.content, required this.extra});
  final bool content;
  final Map<String, Object?> extra;
}

void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  late AppDatabase db;
  late _Llm llm;
  late _Background background;
  final containers = <ProviderContainer>[];

  ProviderContainer buddy() {
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
        streamBackgroundCoordinatorProvider.overrideWithValue(background),
      ],
    );
    containers.add(c);
    return c;
  }

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    llm = _Llm();
    background = _Background();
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
        systemPrompt: 'Be kind.',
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
    await background.dispose();
    ActivityRegistry.instance.reset();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(pumpEventQueue);
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
  }

  /// Session w1 on a fresh screen, as a reopen (or a restart) reads it.
  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    await tester.pumpWidget(
      l10nProviderHost(
        buddy(),
        const WorkshopScreen(sessionId: 'w1'),
        theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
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
  }

  /// Session w1's Apply records as [build] stored them; then the session
  /// opened again.
  Future<void> storeAs(WidgetTester tester, _Build build) async {
    Object? older(Object? j) {
      if (j is List) return [for (final e in j) older(e)];
      if (j is! Map) return j;
      final applied = j['applied'];
      return {
        for (final e in j.entries)
          e.key: e.key == 'applied' && j['t'] == 'proposal' && applied is Map
              ? {
                  for (final f in applied.entries)
                    if ((build.content || f.key != 'savedContent') &&
                        (build != _Build.bare || f.key != 'skillUsers'))
                      f.key: f.value,
                  ...build.extra,
                }
              : older(e.value),
      };
    }

    await tester.runAsync(() async {
      final rows = await (db.select(
        db.messages,
      )..where((t) => t.sessionId.equals('w1'))).get();
      for (final row in rows) {
        final versions = row.versions;
        await (db.update(db.messages)..where((t) => t.id.equals(row.id))).write(
          MessagesCompanion(
            parts: Value(jsonEncode(older(jsonDecode(row.parts)))),
            versions: Value(
              versions == null ? null : jsonEncode(older(jsonDecode(versions))),
            ),
          ),
        );
      }
    });
    await open(tester);
  }

  Future<int> versions(WidgetTester tester, String type, String id) async =>
      (await tester.runAsync(
        () => AgentRepo(db).revisionsFor(type, id),
      ))!.length;

  Future<Agent?> agent(WidgetTester tester, String id) =>
      tester.runAsync<Agent?>(() => AgentRepo(db).byId(id));

  Future<void> tapUndo(WidgetTester tester) async {
    await tester.tap(findTooltip(en.actionUndo).last);
    await settle(tester);
  }

  for (final build in _Build.values) {
    group('UNDO-AI A2, a round applied by the ${build.name} builds', () {
      testWidgets('an edited agent: Undo asks the helper with the version '
          'its Apply replaced, and reverts nothing', (tester) async {
        llm.script.add(_Answer('Ready.', document: _coach('Be patient.')));
        await open(tester);
        await send(tester, 'Make the coach patient');
        await applyOpen(tester);
        await storeAs(tester, build);
        final kept = await versions(tester, 'agent', 'a1');
        await tapUndo(tester);
        expect(find.text(en.workshopUndoTitle), findsNothing);
        final item = llm.undone.single.single;
        expect(item['id'], 'a1');
        expect(item['action'], 'edited');
        expect(
          ((item['earlier']! as Map)['agent']! as Map)['instructions'],
          'Be kind.',
        );
        expect(item['changedSince'], build.content ? isEmpty : 'unknown');
        expect((await agent(tester, 'a1'))!.instruction, 'Be patient.');
        expect(await versions(tester, 'agent', 'a1'), kept);
      });

      testWidgets('a created agent and its skill: the helper is told it was '
          'created, and nothing is deleted', (tester) async {
        llm.script.add(_Answer('Ready.', document: _tutor('Cards')));
        await open(tester);
        await send(tester, 'Make a tutor');
        await applyOpen(tester);
        await storeAs(tester, build);
        final lib = screen(tester).read(agentLibraryProvider);
        final tutor = lib.agents.singleWhere((a) => a.name == 'Tutor');
        await tapUndo(tester);
        final items = llm.undone.single;
        final tutorItem = items.singleWhere((i) => i['id'] == tutor.id);
        expect(tutorItem['action'], 'created');
        expect(tutorItem.containsKey('earlier'), isFalse);
        // With no saved content the skill can't be shown unchanged, so it
        // is listed on its own rather than going with its agent.
        expect(items.length, build.content ? 1 : 2);
        expect(await agent(tester, tutor.id), isNotNull);
      });
    });
  }
}
