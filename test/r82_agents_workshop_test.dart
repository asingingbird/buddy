// Round 82: the agent and skill editors opened by the Workshop's Open in
// editor, after a save made elsewhere (REG-271's follow-up: the checker's PG
// and PG2, and their skill-side counterparts SG and SG2): the Workshop
// records what the editor closes with as the proposal's save.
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
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agent_history_screen.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/top_bar.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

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

const _coachPatient = <String, Object?>{
  'format': AgentSchema.agentFormat,
  'agent': {
    'id': 'a1',
    'identity': {'name': 'Coach'},
    'instructions': 'Be patient.',
    'skills': [
      {'ref': 's1'},
    ],
  },
};

const _drillsTwice = <String, Object?>{
  'format': AgentSchema.skillFormat,
  'id': 's1',
  'name': 'Drills',
  'instructions': 'Drill twice.',
};

/// Proposes [document], as the helper does (reading its target's version
/// first); titles answer "Title".
class _Llm extends Fake implements LlmService {
  _Llm(this.document);
  final Map<String, Object?> document;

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
    final skill = document['format'] == AgentSchema.skillFormat;
    final read = req.extraTools.singleWhere(
      (t) => t.name.endsWith(skill ? '__skill_get' : '__agent_get'),
    );
    final got = await read.run({
      'id': skill ? document['id'] : (document['agent']! as Map)['id'],
    }, const ToolContext());
    final propose = req.extraTools.singleWhere(
      (t) => t.name.endsWith('__document_propose'),
    );
    final result = await propose.run({
      'document': document,
      'summary': 'Change',
      'baseVersion': (jsonDecode(got.text) as Map)['version'],
    }, const ToolContext());
    expect(result.ok, isTrue, reason: result.text);
    yield ToolRan(
      propose.name,
      query: '',
      ok: result.ok,
      engineId: '',
      detail: result.text,
    );
    yield const TextDelta('Ready.');
    yield const StreamDone(FinishReason.stop);
  }
}

void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  late AppDatabase db;
  late _Background background;
  final containers = <ProviderContainer>[];

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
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
        title: 'Coach',
        defaultModelRef: 'p1/m1',
        createdAt: 1,
        updatedAt: 1,
        kind: SessionKind.workshop,
        target: '{"type":"agent","id":"a1"}',
      ),
    );
    await SessionRepo(db).upsertSession(
      const SessionRow(
        id: 'w2',
        title: 'Drills',
        defaultModelRef: 'p1/m1',
        createdAt: 1,
        updatedAt: 1,
        kind: SessionKind.workshop,
        target: '{"type":"skill","id":"s1"}',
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

  ProviderContainer screen(WidgetTester tester) => ProviderScope.containerOf(
    tester.element(find.byType(ChatInputBar, skipOffstage: false)),
  );
  WorkshopController ctl(WidgetTester tester) =>
      screen(tester).read(workshopControllerProvider.notifier);
  WorkshopState st(WidgetTester tester) =>
      screen(tester).read(workshopControllerProvider);

  Future<String> coach(WidgetTester tester) async =>
      (await tester.runAsync(() => AgentRepo(db).byId('a1')))!.instruction;

  Future<String> drills(WidgetTester tester) async => (await tester.runAsync(
    () => AgentRepo(db).skillById('s1'),
  ))!.instructions;

  String prompt(WidgetTester tester) => tester
      .widget<TextField>(find.widgetWithText(TextField, en.agentSystemPrompt))
      .controller!
      .text;

  String instructions(WidgetTester tester) => tester
      .widget<TextField>(find.byKey(const ValueKey('skill-markdown-source')))
      .controller!
      .text;

  /// The Workshop of session [sessionId] proposes [document]; Open in editor
  /// shows it unsaved: "Be patient." for Coach, "Drill twice." for Drills.
  Future<void> openInEditor(
    WidgetTester tester, {
    String sessionId = 'w1',
    Map<String, Object?> document = _coachPatient,
  }) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(_Llm(document)),
        streamBackgroundCoordinatorProvider.overrideWithValue(background),
      ],
    );
    containers.add(c);
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        WorkshopScreen(sessionId: sessionId),
        theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
      ),
    );
    await settle(tester);
    await tester.runAsync(() => ctl(tester).send('Change it'));
    await settle(tester);
    await tester.tap(find.text('Open in editor'));
    await settle(tester);
    if (document == _drillsTwice) {
      expect(find.byType(SkillEditorScreen), findsOneWidget);
      expect(instructions(tester), 'Drill twice.');
    } else {
      expect(find.byType(AgentEditorScreen), findsOneWidget);
      expect(prompt(tester), 'Be patient.');
    }
  }

  /// Back from the editor; the proposal must still be open and unsaved, and
  /// Undo of its round must leave Coach as the hand save left it.
  Future<void> leaveAndUndo(WidgetTester tester) async {
    expect(prompt(tester), 'Hand prompt.');
    await tester.tap(find.byType(TopBarBackButton));
    await settle(tester);
    expect(find.byType(AgentEditorScreen), findsNothing);
    final p = st(tester).messages.last.proposals.single;
    expect(p.state, ProposalState.open);
    expect(p.applied, isNull);
    expect(ctl(tester).undoAsksHelper, isFalse);
    expect(ctl(tester).undo(), isNotNull);
    await settle(tester);
    expect(await coach(tester), 'Hand prompt.');
  }

  /// Back from the skill editor; the proposal must still be open and
  /// unsaved, and Undo of its round must leave Drills as the hand save left
  /// it.
  Future<void> leaveSkillAndUndo(WidgetTester tester) async {
    expect(instructions(tester), 'Hand drill.');
    await tester.tap(find.byType(TopBarBackButton));
    await settle(tester);
    expect(find.byType(SkillEditorScreen), findsNothing);
    final p = st(tester).messages.last.proposals.single;
    expect(p.state, ProposalState.open);
    expect(p.applied, isNull);
    expect(ctl(tester).undoAsksHelper, isFalse);
    expect(ctl(tester).undo(), isNotNull);
    await settle(tester);
    expect(await drills(tester), 'Hand drill.');
  }

  testWidgets('PG: Edit skill › Used by › the same agent, saved there, then '
      'Back twice, leaves the proposal open and the hand save in place', (
    tester,
  ) async {
    await openInEditor(tester);
    final edit = findTooltip(en.skillEdit);
    await tester.ensureVisible(edit);
    await tester.pumpAndSettle();
    await tester.tap(edit);
    await settle(tester);
    expect(find.byType(SkillEditorScreen), findsOneWidget);
    final pill = find.widgetWithText(ActionChip, 'Coach');
    await tester.ensureVisible(pill);
    await tester.pumpAndSettle();
    await tester.tap(pill);
    await settle(tester);
    await tester.enterText(
      find.widgetWithText(TextField, en.agentSystemPrompt),
      'Hand prompt.',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(en.actionSave));
    await settle(tester);
    expect(await coach(tester), 'Hand prompt.');
    await tester.tap(find.byType(TopBarBackButton));
    await settle(tester);
    expect(find.byType(SkillEditorScreen), findsNothing);
    await leaveAndUndo(tester);
  });

  testWidgets('PG2: a save made while History is open, then Back twice, '
      'leaves the proposal open and the hand save in place', (tester) async {
    await openInEditor(tester);
    final history = find.text(en.agentHistory);
    await tester.ensureVisible(history);
    await tester.pumpAndSettle();
    await tester.tap(history);
    await settle(tester);
    expect(find.byType(AgentHistoryScreen), findsOneWidget);
    await tester.runAsync(() async {
      final a = (await AgentRepo(db).byId('a1'))!;
      await AgentLoader(
        AgentRepo(db),
      ).saveAgent(a.copyWith(systemPrompt: 'Hand prompt.'));
    });
    await tester.tap(find.byType(TopBarBackButton));
    await settle(tester);
    expect(find.byType(AgentHistoryScreen), findsNothing);
    await leaveAndUndo(tester);
  });

  testWidgets('SG: a skill proposal opened in the editor, Used by › Coach › '
      'Edit skill, saved there, then Back twice, leaves the proposal open '
      'and the hand save in place', (tester) async {
    await openInEditor(tester, sessionId: 'w2', document: _drillsTwice);
    final pill = find.widgetWithText(ActionChip, 'Coach');
    await tester.ensureVisible(pill);
    await tester.pumpAndSettle();
    await tester.tap(pill);
    await settle(tester);
    expect(find.byType(AgentEditorScreen), findsOneWidget);
    final edit = findTooltip(en.skillEdit);
    await tester.ensureVisible(edit);
    await tester.pumpAndSettle();
    await tester.tap(edit);
    await settle(tester);
    expect(find.byType(SkillEditorScreen), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('skill-markdown-source')),
      'Hand drill.',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(en.actionSave));
    await settle(tester);
    expect(await drills(tester), 'Hand drill.');
    expect(find.byType(AgentEditorScreen), findsOneWidget);
    await tester.tap(find.byType(TopBarBackButton));
    await settle(tester);
    expect(find.byType(AgentEditorScreen), findsNothing);
    await leaveSkillAndUndo(tester);
  });

  testWidgets('SG2: a skill proposal opened in the editor, a save made while '
      'History is open, then Back twice, leaves the proposal open and the '
      'hand save in place', (tester) async {
    await openInEditor(tester, sessionId: 'w2', document: _drillsTwice);
    final history = find.text(en.agentHistory);
    await tester.ensureVisible(history);
    await tester.pumpAndSettle();
    await tester.tap(history);
    await settle(tester);
    expect(find.byType(AgentHistoryScreen), findsOneWidget);
    await tester.runAsync(() async {
      final s = (await AgentRepo(db).skillById('s1'))!;
      await AgentLoader(
        AgentRepo(db),
      ).saveSkill(s.copyWith(instructions: 'Hand drill.'));
    });
    await tester.tap(find.byType(TopBarBackButton));
    await settle(tester);
    expect(find.byType(AgentHistoryScreen), findsNothing);
    await leaveSkillAndUndo(tester);
  });
}
