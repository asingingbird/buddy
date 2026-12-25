import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fault_injection.dart';
import 't2_chat_controller_test.dart' show TurnLlm;

void main() {
  test(
    'CHAT-14 missing provider error is explained at the UI boundary',
    () async {
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      const error = LlmError(LlmErrorKind.badRequest, 'provider not found');

      final explained = explainLlmError(l10n, error);

      expect(explained, isNot(error.message));
    },
  );
  late AppDatabase db;
  late ProviderContainer container;
  late TurnLlm llm;
  late ChatController chat;
  late SessionRepo sessions;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    llm = TurnLlm();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
      ],
    );
    chat = container.read(chatControllerProvider.notifier);
    sessions = container.read(sessionRepoProvider);
    await pumpMicrotasks();
    chat.setModel('deleted/model');
  });
  tearDown(() async {
    await pumpMicrotasks();
    container.dispose();
    await db.close();
  });

  test(
    'CHAT-12 reasoning is durable before any text or terminal event',
    () async {
      final sending = chat.send('question');
      await llm.scripts[0].listened;

      await llm.scripts[0].emit(const ReasoningDelta('work in progress'));
      await pumpMicrotasks();
      final stored = await sessions.messagesFor(chat.currentSessionId);
      await llm.scripts[0].close();
      await sending;

      expect(stored.last.reasoning, 'work in progress');
      expect(stored.last.incomplete, isTrue);
    },
  );

  test(
    'CHAT-14 reopening with no chat models clears the dead selection',
    () async {
      await sessions.upsertSession(
        const SessionRow(
          id: 'saved',
          title: 'saved',
          createdAt: 1,
          updatedAt: 1,
          defaultModelRef: 'deleted/model',
        ),
      );

      await chat.openSession('saved');

      expect(container.read(chatControllerProvider).modelRef, isNull);
    },
  );
}
