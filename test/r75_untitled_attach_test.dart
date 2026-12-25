import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/workshop/chat_evidence.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// AGT-44 line 5 (owner, 2026-11-16: "use the chat's title or \"Chat\" in
/// both"): the Workshop names an attached chat one way wherever it shows it,
/// its title, or Chat / 聊天 when it has none: its row in the Attach a
/// session sheet, its chip in the box and on the sent request, and
/// the preview's header. The line the helper reads gives no made-up title
/// either: an untitled chat's is "A chat…", never "titled \"Untitled\"".

/// Answers every request at once, keeping what each one sent.
class _Llm extends Fake implements LlmService {
  final requests = <ChatTurnRequest>[];

  /// The last conversation turn sent (automatic titles send no reasoning).
  ChatTurnRequest get turn => requests.lastWhere((r) => r.reasoningEnabled);

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    requests.add(req);
    yield const TextDelta('an answer');
    yield const StreamDone(FinishReason.stop);
  }
}

class _Background implements StreamBackgroundCoordinator {
  @override
  Stream<void> get backgrounded => const Stream.empty();
  @override
  Stream<void> get expired => const Stream.empty();
  @override
  Future<void> updateActiveStreams(
    StreamSource source,
    int activeStreams,
  ) async {}
  @override
  Future<void> dispose() async {}
}

/// The text of every message [request] sends.
String _sent(ChatTurnRequest request) => request.messages
    .expand((m) => m.parts)
    .whereType<TextPart>()
    .map((p) => p.text)
    .join('\n');

void main() {
  test("the helper's line names an untitled chat by its kind alone", () {
    expect(
      attachedSessionHeading(
        draw: false,
        title: '',
        agent: 'Tutor',
        chosen: 1,
        total: 2,
      ),
      'A chat with the agent "Tutor": 1 of its 2 turns.',
    );
    expect(
      attachedSessionHeading(draw: false, title: '', chosen: 2, total: 2),
      'A chat: all 2 turns.',
    );
    // A titled one keeps its title.
    expect(
      attachedSessionHeading(draw: false, title: 'Trip', chosen: 1, total: 1),
      'A chat titled "Trip": its only turn.',
    );
  });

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
        streamBackgroundCoordinatorProvider.overrideWithValue(_Background()),
      ],
    );
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'OpenAI',
        kind: ProviderKind.openai,
        baseUrl: 'https://api.openai.com',
        keyRef: 'k1',
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'gpt-4.1',
        displayName: 'GPT-4.1',
        caps: ent.ModelCapabilities(tools: true),
      ),
    );
    await c.read(providersControllerProvider.future);
    await c
        .read(agentsProvider.notifier)
        .save(const Agent(id: 'a1', name: 'Tutor', surface: AgentSurface.chat));
    c.read(chatControllerProvider.notifier).setModel('p1/m1');
  });

  tearDown(() async {
    c.dispose();
    await db.close();
  });

  /// Saves chat [id] titled [title]: two prompts, each with a reply.
  Future<void> seedChat(String id, String title) async {
    final sessions = c.read(sessionRepoProvider);
    await sessions.upsertSession(
      SessionRow(
        id: id,
        title: title,
        defaultModelRef: 'p1/m1',
        createdAt: 10,
        updatedAt: 10,
      ),
    );
    var at = 10;
    for (final (role, text) in [
      (Role.user, '$id first prompt'),
      (Role.assistant, '$id first reply'),
      (Role.user, '$id second prompt'),
      (Role.assistant, '$id second reply'),
    ]) {
      await sessions.insertMessage(
        StoredMessage(
          id: '$id-${at++}',
          sessionId: id,
          createdAt: at,
          message: Message(role: role, parts: [TextPart(text)]),
        ),
      );
    }
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    for (final title in ['', locale.languageCode == 'zh' ? '京都之旅' : 'Trip']) {
      final name = title.isEmpty ? l10n.navChat : title;
      testWidgets(
        '${title.isEmpty ? 'an untitled' : 'a titled'} chat reads "$name" '
        'in the sheet, on the chip in the box and on the sent request, and '
        'over its preview (${locale.languageCode})',
        (tester) async {
          await tester.runAsync(() => seedChat('c1', title));
          tester.view.physicalSize = const Size(390, 844);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);
          await tester.pumpWidget(
            l10nProviderHost(c, const WorkshopScreen(), locale: locale),
          );
          await settle(tester);
          await tester.tap(findTooltip(l10n.chatAddAttachment));
          await settle(tester);
          await tester.tap(findTooltip(l10n.workshopAttachSession));
          await settle(tester);

          // The sheet's row.
          final row = tester.widget<ListTile>(find.byType(ListTile).first);
          expect((row.title! as Text).data, name);
          expect(find.text(l10n.commonUntitled), findsNothing);
          await tester.tap(find.widgetWithText(ListTile, name));
          await settle(tester);
          await tester.tap(
            find.widgetWithText(FilledButton, l10n.workshopAttachTurns),
          );
          await settle(tester);

          // The chip in the box.
          final chipName = find.descendant(
            of: find.byType(InputChip),
            matching: find.text(name),
          );
          expect(
            find.descendant(of: find.byType(ChatInputBar), matching: chipName),
            findsOneWidget,
          );
          // Its preview's header.
          await tester.tap(find.byType(InputChip));
          await settle(tester);
          expect(
            find.descendant(
              of: find.byType(AppPickerHeader),
              matching: find.text(name),
            ),
            findsOneWidget,
          );
          await tester.tapAt(const Offset(10, 10));
          await settle(tester);

          await tester.enterText(find.byType(TextField).last, 'fix it');
          await tester.pump();
          await tester.tap(findTooltip(l10n.actionSend));
          await settle(tester);

          // The sent request's chip, the box now empty.
          expect(
            find.descendant(
              of: find.byType(ChatInputBar),
              matching: find.byType(InputChip),
            ),
            findsNothing,
          );
          expect(chipName, findsOneWidget);

          // What the helper reads names it by its title, or by its kind.
          final sent = _sent(llm.turn);
          expect(
            sent,
            contains(
              title.isEmpty
                  ? 'A chat: all 2 turns.\n\nUser: c1 first prompt'
                  : 'A chat titled "$title": all 2 turns.\n\n'
                        'User: c1 first prompt',
            ),
          );
          expect(sent, isNot(contains('Untitled')));
          expect(sent, isNot(contains('未命名')));
        },
      );
    }
  }
}

/// Lets what the database loads land (it completes in real time) before the
/// frames settle.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(pumpEventQueue);
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pumpAndSettle();
}
