import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/providers/providers_controller.dart';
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

/// AGT-38.4: a model that keeps asking for tools in its last round ends the
/// turn with LlmService's tool-round limit. The Workshop says so as Chat
/// does ("The model kept calling tools without answering…"), not as a
/// request the provider refused. (Agent Test's case went with agent Test:
/// owner, 2026-11-16, request 31.)

/// Ends every turn as LlmService does when the model asks for tools in the
/// round where none are allowed (`llm_service.dart`, `round == maxRounds`).
class _ToolLimitLlm extends Fake implements LlmService {
  /// The Workshop offers its helper tools; a request without them is the
  /// session's automatic title, answered at once.
  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    if (req.extraTools.isEmpty) {
      return Stream.fromIterable(const [
        TextDelta('A title'),
        StreamDone(FinishReason.stop),
      ]);
    }
    return Stream.fromIterable(const [
      TextDelta('Checking'),
      StreamError(LlmError(LlmErrorKind.badRequest, 'chat.finish:toolLimit')),
      StreamDone(FinishReason.error),
    ]);
  }
}

void main() {
  late AppDatabase db;
  late ProviderContainer c;
  late _ToolLimitLlm llm;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    llm = _ToolLimitLlm();
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
      ],
    );
    final repo = c.read(providerRepoProvider);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'P',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.com',
        keyRef: 'k',
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'model',
        displayName: 'M',
        caps: ent.ModelCapabilities(tools: true),
      ),
    );
    await c.read(providersControllerProvider.future);
    await c.read(agentRegistryProvider.future);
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

  Future<void> sendIn(
    WidgetTester tester,
    AppLocalizations l10n,
    Widget screen,
    Locale locale,
  ) async {
    tester.view.physicalSize = const Size(1100, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(l10nProviderHost(c, screen, locale: locale));
    await settle(tester);
    await tester.enterText(
      find.descendant(
        of: find.byType(ChatInputBar),
        matching: find.byType(TextField),
      ),
      'Make an interview coach',
    );
    await tester.pump();
    await tester.tap(findTooltip(l10n.actionSend));
    await settle(tester);
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);

    group(locale.languageCode, () {
      testWidgets('AGT-38.4 the Workshop names the tool-round limit', (
        tester,
      ) async {
        // The Workshop starts a new session on the only tool model.
        await sendIn(tester, l10n, const WorkshopScreen(), locale);
        expect(
          find.textContaining('Checking', findRichText: true),
          findsWidgets,
        );
        expect(find.textContaining(l10n.chatToolRoundLimit), findsOneWidget);
        expect(find.textContaining(l10n.errorBadRequest), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    });
  }
}
