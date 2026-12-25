// Probe (eighteenth review, chat): Send when the prompt can't be saved (a
// full disk: SQLite writes fail, reads work, REG-283's scenario). Does Chat
// say so, and does it leave "sending"?
import 'dart:async';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _FullDisk extends SessionRepo {
  _FullDisk(super.db);
  @override
  Future<void> upsertSession(SessionRow s) async => throw SqliteException(
    extendedResultCode: 13,
    message: 'database or disk is full',
  );
}

class _Llm implements LlmService {
  int turns = 0;
  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    turns++;
    return Stream.fromIterable(const [
      TextDelta('Hello.'),
      StreamDone(FinishReason.stop),
    ]);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FailingPin extends AttachmentStore {
  _FailingPin(super.db);
  final pinned = <String>[];
  final released = <String>[];
  @override
  Future<void> incRef(String id) async {
    if (id == 'second') {
      throw SqliteException(
        extendedResultCode: 13,
        message: 'database or disk is full',
      );
    }
    pinned.add(id);
  }

  final unpinned = <String>[];
  @override
  Future<void> unpin(String id) async => unpinned.add(id);

  @override
  Future<void> decRef(String id) async => released.add(id);
}

void main() {
  for (final pinFailure in [false, true]) {
    test(
      'CHAT-46: failed prompt storage settles Send and reports the error (pin=$pinFailure)',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        final llm = _Llm();
        final store = _FailingPin(db);
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            if (!pinFailure)
              sessionRepoProvider.overrideWithValue(_FullDisk(db)),
            if (pinFailure) attachmentStoreProvider.overrideWithValue(store),
            llmServiceProvider.overrideWithValue(llm),
          ],
        );
        addTearDown(() async {
          container.dispose();
          await db.close();
        });
        final providers = ProviderRepo(db);
        await providers.upsertProvider(
          const ent.Provider(
            id: 'p',
            name: 'Test',
            kind: ProviderKind.openAiCompatible,
            baseUrl: 'https://example.test',
            keyRef: 'key',
          ),
        );
        await providers.upsertModel(
          const ent.Model(
            id: 'm',
            providerId: 'p',
            apiName: 'test',
            displayName: 'Test model',
            caps: ent.ModelCapabilities(),
          ),
        );
        await container.read(providersControllerProvider.future);
        final chat = container.read(chatControllerProvider.notifier);
        await pumpEventQueue(times: 50);
        chat.setModel('p/m');
        Object? thrown;
        await runZonedGuarded(() async {
          try {
            await chat.send(
              'Hello',
              imageFileIds: pinFailure ? ['first', 'second'] : const [],
            );
          } catch (e) {
            thrown = e;
          }
        }, (e, _) => thrown ??= e);
        await pumpEventQueue(times: 50);
        final state = container.read(chatControllerProvider);
        final notices = container.read(notificationServiceProvider);
        expect(thrown, isNull);
        expect(state.sending, isFalse);
        if (pinFailure) {
          // CHAT-48 line 3: the prompt and its pictures stay, unsaved, as
          // for a failed write; the pinned file is given back, not deleted.
          expect(state.messages.single.text, 'Hello');
          expect(state.messages.single.imageFileIds, ['first', 'second']);
          expect(store.pinned, ['first']);
          expect(store.unpinned, ['first']);
          expect(store.released, isEmpty);
        } else {
          expect(state.messages.single.text, 'Hello');
        }
        expect(llm.turns, 0);
        expect(notices, hasLength(1));
        // ignore: avoid_print
        print(
          'send threw=${thrown?.runtimeType}: $thrown\n'
          'sending=${state.sending} messages=${state.messages.map((m) => '${m.role.name}:${m.text}').toList()} '
          'llm turns=${llm.turns} notices=${notices.map((n) => n.message).toList()}',
        );
      },
    );
  }
}
