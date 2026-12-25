// Round 82: the nineteenth review's Workshop Undo regressions of round 81
// (REG-292, REG-303 lines 5 and 6), through the real WorkshopController on an
// in-memory database. Buddy's own revert they were about went with the
// owner's UNDO-AI A2 (2026-11-20); what stays of them is here.
import 'dart:async';
import 'dart:convert';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';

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
Map<String, Object?> _coach(
  String instructions, {
  List<Map<String, Object?>> skills = const [
    {'ref': 's1'},
  ],
}) => {
  'format': AgentSchema.agentFormat,
  'agent': {
    'id': 'a1',
    'identity': {'name': 'Coach'},
    'instructions': instructions,
    'skills': skills,
  },
};

void main() {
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

  Future<void> session(String id, String target) =>
      SessionRepo(db).upsertSession(
        SessionRow(
          id: id,
          title: id,
          defaultModelRef: 'p1/m1',
          createdAt: 1,
          updatedAt: 1,
          kind: SessionKind.workshop,
          target: target,
        ),
      );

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
    await session('w1', '{"type":"agent","id":"a1"}');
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
  }

  /// Workshop session [sessionId] on a fresh screen, as a reopen (or a
  /// restart) reads it from the database.
  Future<void> open(WidgetTester tester, {String sessionId = 'w1'}) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    await tester.pumpWidget(
      l10nProviderHost(
        buddy(),
        WorkshopScreen(sessionId: sessionId),
        theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
      ),
    );
    await settle(tester);
    await tester.pumpAndSettle();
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
    await tester.pumpAndSettle();
  }

  Future<void> applyOpen(WidgetTester tester) async {
    final p = st(tester).openProposal!;
    final ok = await tester.runAsync(
      () => ctl(tester).apply(p, ctl(tester).sectionsOf(p).toSet()),
    );
    expect(ok, isTrue);
    await settle(tester);
  }

  // REG-292 and REG-303 lines 5 and 6 were about Buddy's own revert, its
  // provenance records and its warning, all retired by the owner's UNDO-AI
  // A2 (2026-11-20): Undo now asks the helper (test/r87_workshop_test.dart).
  // What stays of line 6 is a proposal an older build's Undo wiped, stored
  // Superseded with its Apply record: it stays Superseded.
  testWidgets('REG-303 line 6, older data: a proposal an older build\'s Undo '
      'wiped stays Superseded when a later round is undone', (tester) async {
    llm.script.add(_Answer('First.', document: _coach('Be strict.')));
    await open(tester);
    await send(tester, 'Make the coach strict');
    final p1 = st(tester).openProposal!.id;
    await applyOpen(tester);
    // As an older build's Undo of a later round left it: Superseded, its
    // record kept.
    final wiped = st(
      tester,
    ).messages.last.proposals.single.withState(ProposalState.superseded);
    expect(wiped.applied, isNotNull);
    await tester.runAsync(
      () => SessionRepo(db).insertMessage(
        StoredMessage(
          id: st(tester).messages.last.id,
          sessionId: 'w1',
          createdAt: st(tester).messages.last.createdAt,
          message: Message(
            role: Role.assistant,
            parts: [const TextPart('First.'), wiped],
          ),
        ),
      ),
    );
    await open(tester);
    llm.script.add(_Answer('Third.', document: _coach('Be calm.')));
    await send(tester, 'Make the coach calm');
    expect(ctl(tester).undo(), isNotNull);
    await settle(tester);
    ProposalPart proposal() => st(tester).messages
        .expand((m) => m.allVersions)
        .expand((v) => v.proposals)
        .singleWhere((p) => p.id == p1);
    expect(proposal().state, ProposalState.superseded);
    expect(st(tester).openProposal, isNull);
  });

  testWidgets('REG-267 line 21 still holds: a proposal only replaced by a '
      'newer one is open again once that one\'s round is undone', (
    tester,
  ) async {
    llm.script.add(_Answer('First.', document: _coach('Be strict.')));
    await open(tester);
    await send(tester, 'Make the coach strict');
    final p1 = st(tester).openProposal!.id;
    llm.script.add(_Answer('Second.', document: _coach('Be firm.')));
    await send(tester, 'Make the coach firm');
    expect(st(tester).openProposal?.id, isNot(p1));
    expect(ctl(tester).undo(), isNotNull);
    await settle(tester);
    expect(st(tester).openProposal?.id, p1);
  });
}
