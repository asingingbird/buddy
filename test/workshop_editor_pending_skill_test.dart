import 'dart:convert';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// REG-247.2: the agent editor can hold a proposal's new skill, unsaved,
/// under a temporary id (AGT-33.4's Open in editor). Its Edit with AI sends
/// the nested Workshop's helper that skill whole (name, description and
/// instructions) as a new skill, not as a reference to a skill that doesn't
/// exist; a library skill stays a reference.

/// Records the helper's system prompt; answers at once.
class _Llm extends Fake implements LlmService {
  final systems = <String>[];

  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    if (req.extraTools.isNotEmpty) systems.add(req.messages.first.text);
    return Stream.fromIterable(const [
      TextDelta('OK'),
      StreamDone(FinishReason.stop),
    ]);
  }
}

void main() {
  late AppDatabase db;
  late ProviderContainer c;
  late _Llm llm;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    llm = _Llm();
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
      ],
    );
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
  });

  tearDown(() async {
    c.dispose();
    await db.close();
    ActivityRegistry.instance.reset();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(pumpEventQueue);
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
  }

  testWidgets('REG-247.2 Edit with AI sends an unsaved proposal skill whole, '
      'a library skill as its reference', (tester) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final l10n = lookupAppLocalizations(const Locale('en'));
    await tester.runAsync(() async {
      await c
          .read(agentLoaderProvider)
          .saveSkill(
            const Skill(id: 'sk-lib', name: 'Tone', instructions: 'Be kind.'),
          );
      await c.read(agentRegistryProvider.notifier).refresh();
    });
    final libraryId = c
        .read(agentLibraryProvider)
        .skills
        .singleWhere((s) => s.name == 'Tone')
        .id;
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        AgentEditorScreen(
          draft: Agent(
            id: 'ag1',
            name: 'Coach',
            surface: AgentSurface.chat,
            systemPrompt: 'Coach interviews.',
            skillIds: [libraryId, 'prop1:new:0'],
          ),
          newSkills: const [
            Skill(
              id: 'prop1:new:0',
              name: 'Research',
              description: 'Check the facts.',
              instructions: 'Read sources before answering.',
            ),
          ],
        ),
      ),
    );
    await settle(tester);
    await tester.tap(find.text(l10n.agentEditWithAi));
    await settle(tester);
    await tester.enterText(
      find.descendant(
        of: find.byType(ChatInputBar),
        matching: find.byType(TextField),
      ),
      'Make it shorter',
    );
    await tester.pump();
    await tester.tap(findTooltip(l10n.actionSend));
    await settle(tester);

    expect(llm.systems, hasLength(1));
    final system = llm.systems.single;
    const lead = 'Edit this version.';
    final at = system.indexOf(lead);
    expect(at, isNonNegative, reason: 'the editor draft is described');
    final draft =
        jsonDecode(system.substring(at + lead.length).trim())
            as Map<String, Object?>;
    final skills = (draft['agent']! as Map<String, Object?>)['skills'];
    expect(skills, [
      {'ref': libraryId},
      {
        'new': {
          'name': 'Research',
          'avatar': '',
          'description': 'Check the facts.',
          'instructions': 'Read sources before answering.',
        },
      },
    ]);
    expect(system, isNot(contains('prop1:new:0')));
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
