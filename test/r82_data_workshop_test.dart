// Round 82: a Workshop Apply record whose `before` has the wrong type (only a
// hand-made or damaged backup holds one) is refused, so Undo of its round
// never takes it for an Apply that created the agent (the checker's PF).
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
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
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

class _Llm extends Fake implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    yield const StreamDone(FinishReason.stop);
  }
}

void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  late AppDatabase db;
  late _Background background;
  late ProviderContainer c;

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
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(_Llm()),
        streamBackgroundCoordinatorProvider.overrideWithValue(background),
      ],
    );
  });

  tearDown(() async {
    c.dispose();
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

  testWidgets('Undo of a round whose Apply record has before: "x" asks the '
      'plain question and keeps the agent it edited, with its versions', (
    tester,
  ) async {
    late Agent coach;
    await tester.runAsync(() async {
      final loader = AgentLoader(AgentRepo(db));
      const kind = Agent(
        id: 'a1',
        name: 'Coach',
        surface: AgentSurface.chat,
        systemPrompt: 'Be kind.',
      );
      await loader.saveAgent(kind);
      coach = await loader.saveAgent(kind.copyWith(systemPrompt: 'Be kinder.'));
      await SessionRepo(db).upsertSession(
        const SessionRow(
          id: 'w9',
          title: 'Coach',
          defaultModelRef: 'p1/m1',
          createdAt: 1,
          updatedAt: 1,
          kind: SessionKind.workshop,
          target: '{"type":"agent","id":"a1"}',
        ),
      );
      // As a restore of a hand-made backup stored it before this fix.
      final applied = {
        'type': 'agent',
        'id': 'a1',
        'at': DateTime.now().millisecondsSinceEpoch,
        'before': 'x',
        'saved': coach.updatedAt!.millisecondsSinceEpoch,
        'savedContent': {'agent:a1': AgentLoader.revisionSnapshot(coach)},
      };
      await db
          .into(db.messages)
          .insert(
            MessagesCompanion.insert(
              id: 'u9',
              sessionId: 'w9',
              role: 'user',
              createdAt: 1,
              parts: jsonEncode([
                {'t': 'text', 'text': 'Kinder'},
              ]),
            ),
          );
      await db
          .into(db.messages)
          .insert(
            MessagesCompanion.insert(
              id: 'r9',
              sessionId: 'w9',
              role: 'assistant',
              createdAt: 2,
              parts: jsonEncode([
                {'t': 'text', 'text': 'Done.'},
                {
                  't': 'proposal',
                  'id': 'p9',
                  'summary': 'Kinder',
                  'state': 'applied',
                  'document': {
                    'format': AgentSchema.agentFormat,
                    'agent': {
                      'id': 'a1',
                      'identity': {'name': 'Coach'},
                      'instructions': 'Be kinder.',
                    },
                  },
                  'applied': applied,
                },
              ]),
            ),
          );
    });
    final versions = (await tester.runAsync(
      () => AgentRepo(db).revisionsFor('agent', 'a1'),
    ))!.length;
    expect(versions, greaterThan(0));
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const WorkshopScreen(sessionId: 'w9'),
        theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
      ),
    );
    await settle(tester);
    await tester.tap(findTooltip(en.actionUndo).last);
    await tester.pumpAndSettle();
    final plain = find.text(en.workshopUndoBody).evaluate().length;
    await tester.tap(find.widgetWithText(FilledButton, en.actionUndo));
    await settle(tester);
    final after = await tester.runAsync(() => AgentRepo(db).byId('a1'));
    expect(after?.instruction, 'Be kinder.');
    expect(
      (await tester.runAsync(
        () => AgentRepo(db).revisionsFor('agent', 'a1'),
      ))!.length,
      versions,
    );
    expect(
      await tester.runAsync(() => SessionRepo(db).messagesFor('w9')),
      isEmpty,
    );
    // Nothing to take back: no "Changes you applied … are undone too."
    expect(plain, 1);
  });
}
