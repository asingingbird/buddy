import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agent_chat_extras.dart';
import 'package:buddy/features/agents/workshop/chat_evidence.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// DATA-62 line 4 (twenty-second review): Continue in a new chat with a
/// summary starts the new chat with the summary under a heading the chat
/// shows in the app's language (上一段对话的摘要). Models read it in English
/// (Summary of the previous chat), as Lookup's headings (DATA-59 line 6):
/// Chat's later turns, a later summary, the Workshop's attached chat and
/// Improve from this chat (owner, 2026-11-26: nothing implicit about the
/// user goes to a model).
const _zhHeading = '上一段对话的摘要';
const _enHeading = 'Summary of the previous chat';
const _summary = 'The user likes tea.';

/// Answers each request at once (a summary request with [_summary]),
/// keeping what the chat turns and summaries sent.
class _Llm extends Fake implements LlmService {
  final requests = <ChatTurnRequest>[];

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    // A title request (it asks for no reasoning) is not kept.
    if (req.reasoningEnabled) requests.add(req);
    final summarizing = req.messages.first.text.startsWith('Summarize');
    yield TextDelta(summarizing ? _summary : 'Tea.');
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

/// Every text [request] sends.
String _sent(ChatTurnRequest request) => [
  for (final m in request.messages)
    for (final p in m.parts.whereType<TextPart>()) p.text,
].join('\n');

final _han = RegExp(r'[\u4e00-\u9fff]', unicode: true);

void main() {
  for (final language in ['zh', 'en']) {
    group('a $language app', () {
      late AppDatabase db;
      late _Llm llm;
      late ProviderContainer c;
      ChatController chat() => c.read(chatControllerProvider.notifier);
      ChatState state() => c.read(chatControllerProvider);

      setUp(() async {
        db = AppDatabase(NativeDatabase.memory());
        llm = _Llm();
        c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            llmServiceProvider.overrideWithValue(llm),
            streamBackgroundCoordinatorProvider.overrideWithValue(
              _Background(),
            ),
            appLocalizationsProvider.overrideWithValue(
              lookupAppLocalizations(Locale(language)),
            ),
          ],
        );
        final providers = ProviderRepo(db);
        await providers.upsertProvider(
          const ent.Provider(
            id: 'p1',
            name: 'P',
            kind: ProviderKind.openAiCompatible,
            baseUrl: 'https://example.com/v1',
            keyRef: 'k',
          ),
        );
        await providers.upsertModel(
          const ent.Model(
            id: 'm1',
            providerId: 'p1',
            apiName: 'm1',
            displayName: 'M1',
            caps: ent.ModelCapabilities(),
          ),
        );
        await c.read(providersControllerProvider.future);
        chat().setModel('p1/m1');
      });

      tearDown(() async {
        await pumpEventQueue();
        c.dispose();
        await db.close();
      });

      final shown = language == 'zh' ? _zhHeading : _enHeading;

      test('the chat shows the heading in the app language; its later turns, '
          'a later summary and Improve from this chat send it in '
          'English', () async {
        await chat().send('I like tea.');
        await chat().continueInNewChatWithSummary();
        await pumpEventQueue();
        final seed = state().messages.single;
        expect(seed.text, '$shown\n\n$_summary', reason: 'as it is shown');
        final summary = chat().currentSessionId;

        await chat().send('What do I like?');
        final turn = llm.requests.last;
        final reply = turn.messages.where((m) => m.role == Role.assistant);
        expect(reply.first.text, '$_enHeading\n\n$_summary');
        expect(_sent(turn), isNot(contains(_han)));
        expect(state().messages.first.text, '$shown\n\n$_summary');

        // Reopened from History, as saved.
        chat().newSession();
        await chat().openSession(summary);
        final before = llm.requests.length;
        await chat().send('And what else?');
        expect(llm.requests, hasLength(before + 1));
        expect(
          llm.requests.last.messages
              .where((m) => m.role == Role.assistant)
              .first
              .text,
          '$_enHeading\n\n$_summary',
        );

        // A summary of the summary's chat.
        final turns = llm.requests.length;
        await chat().continueInNewChatWithSummary();
        await pumpEventQueue();
        expect(llm.requests, hasLength(turns + 1));
        final resummary = llm.requests.last;
        expect(
          _sent(resummary),
          contains('assistant: $_enHeading\n\n$_summary'),
        );
        expect(_sent(resummary), isNot(contains(_han)));
        expect(state().messages.single.text, '$shown\n\n$_summary');

        // Improve from this chat, on the summary's chat.
        chat().newSession();
        await chat().openSession(summary);
        final transcript = chatEvidenceTranscript(
          improveFromChatTurns(state().messages),
        );
        expect(transcript, startsWith('Agent: $_enHeading\n\n$_summary'));
        expect(transcript, isNot(contains(_han)));
      });
    });
  }

  group('the heading as models read it', () {
    final zh = lookupAppLocalizations(const Locale('zh'));
    final en = lookupAppLocalizations(const Locale('en'));

    test('only a chat\'s first message, from the assistant, starting with '
        'the heading in one of the app\'s languages and a blank line', () {
      for (final heading in [_zhHeading, _enHeading]) {
        expect(
          chatTextForModels(
            '$heading\n\n$_summary',
            role: Role.assistant,
            first: true,
          ),
          '$_enHeading\n\n$_summary',
        );
        for (final (role, first, text) in [
          (Role.assistant, false, '$heading\n\n$_summary'),
          (Role.user, true, '$heading\n\n$_summary'),
          (Role.assistant, true, '$heading: $_summary'),
          (Role.assistant, true, 'See $heading\n\n$_summary'),
        ]) {
          expect(
            chatTextForModels(text, role: role, first: first),
            text,
            reason: '$role first=$first "$text"',
          );
        }
      }
    });

    test('the title Buddy gives a summary\'s chat goes in English; a chat '
        'the user named, or one no summary began, keeps its title', () {
      expect(chatTitleForModels(_zhHeading, seeded: true), _enHeading);
      expect(chatTitleForModels(_enHeading, seeded: true), _enHeading);
      expect(chatTitleForModels(_zhHeading, seeded: false), _zhHeading);
      expect(chatTitleForModels('聊天', seeded: true), '聊天');

      StoredMessage stored(Role role, String text) => StoredMessage(
        id: 'm',
        sessionId: 's',
        createdAt: 1,
        message: Message(role: role, parts: [TextPart(text)]),
      );
      expect(
        startsWithSummarySeed([stored(Role.assistant, '$_zhHeading\n\nx')]),
        isTrue,
      );
      expect(
        startsWithSummarySeed([stored(Role.assistant, '$_enHeading\n\nx')]),
        isTrue,
      );
      expect(
        startsWithSummarySeed([stored(Role.user, '$_zhHeading\n\nx')]),
        isFalse,
      );
      expect(startsWithSummarySeed(const []), isFalse);
    });

    test("the attached chat's preview shows it in the app's language", () {
      expect(
        summarySeedForDisplay('$_enHeading\n\n$_summary', zh),
        '$_zhHeading\n\n$_summary',
      );
      expect(
        summarySeedForDisplay('$_enHeading\n\n$_summary', en),
        '$_enHeading\n\n$_summary',
      );
      // A transcript saved before keeps its heading.
      expect(
        summarySeedForDisplay('$_zhHeading\n\n$_summary', en),
        '$_zhHeading\n\n$_summary',
      );
    });
  });
}
