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
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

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

/// Saves of the reply fail: only its last, complete one ([lastOnly]), or
/// every one (a full disk).
class _ReplyWritesFail extends SessionRepo {
  _ReplyWritesFail(super.db, {required this.lastOnly});
  final bool lastOnly;
  final saved = <StoredMessage>[];
  @override
  Future<void> insertAssistantMessage(StoredMessage m) async {
    if (!lastOnly || !m.incomplete) {
      throw SqliteException(
        extendedResultCode: 13,
        message: 'database or disk is full',
      );
    }
    saved.add(m);
    await super.insertAssistantMessage(m);
  }
}

class _Background implements StreamBackgroundCoordinator {
  final counts = <int>[];
  @override
  Future<void> updateActiveStreams(StreamSource source, int activeStreams) {
    if (source == StreamSource.chat) counts.add(activeStreams);
    return Future<void>.value();
  }

  @override
  Stream<void> get expired => const Stream<void>.empty();
  @override
  Stream<void> get backgrounded => const Stream<void>.empty();
  @override
  Future<void> dispose() async {}
}

class _FailingPin extends AttachmentStore {
  _FailingPin(super.db);
  final pinned = <String>[];
  final unpinned = <String>[];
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

  @override
  Future<void> unpin(String id) async => unpinned.add(id);

  @override
  Future<void> decRef(String id) async => released.add(id);
}

Future<void> _models(AppDatabase db) async {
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
      caps: ent.ModelCapabilities(vision: true),
    ),
  );
}

/// [send] in a zone that catches what it throws, also unawaited.
Future<Object?> _sendCatching(Future<void> Function() send) async {
  Object? thrown;
  await runZonedGuarded(() async {
    try {
      await send();
    } catch (e) {
      thrown = e;
    }
  }, (e, _) => thrown ??= e);
  await pumpEventQueue(times: 50);
  return thrown;
}

void main() {
  for (final (lastOnly, locale) in const [
    (true, Locale('en')),
    (false, Locale('en')),
    (true, Locale('zh')),
    (false, Locale('zh')),
  ]) {
    // On a full disk the notice and the reply's red line say storage is
    // full, where both read "Something went wrong." (owner, 2026-11-30,
    // CALL-58 B).
    final l10n = lookupAppLocalizations(locale);
    test('CHAT-48 line 2: a failed reply save is marked and said once, Send '
        'does not throw and the keep-alive is released (lastOnly=$lastOnly, '
        '${locale.languageCode})', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final llm = _Llm();
      final sessions = _ReplyWritesFail(db, lastOnly: lastOnly);
      final background = _Background();
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          appLocalizationsProvider.overrideWithValue(l10n),
          sessionRepoProvider.overrideWithValue(sessions),
          llmServiceProvider.overrideWithValue(llm),
          streamBackgroundCoordinatorProvider.overrideWithValue(background),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      await _models(db);
      await container.read(providersControllerProvider.future);
      final chat = container.read(chatControllerProvider.notifier);
      await pumpEventQueue(times: 50);
      chat.setModel('p/m');
      final thrown = await _sendCatching(() => chat.send('Hello'));
      final state = container.read(chatControllerProvider);
      final notices = container.read(notificationServiceProvider);
      expect(thrown, isNull);
      expect(state.sending, isFalse);
      final reply = state.messages.last;
      expect(reply.role, Role.assistant);
      expect(reply.text, 'Hello.');
      expect(reply.incomplete, isTrue);
      expect(reply.error, isNotNull);
      expect(
        presentStoredError(l10n, reply.error!, context: ErrorContext.chat),
        l10n.errorStorageFull,
      );
      expect(notices.map((n) => n.level), [NotificationLevel.error]);
      expect(notices.map((n) => n.message), [l10n.errorStorageFull]);
      expect(background.counts.last, 0);
    });
  }

  test('CHAT-48 line 2: a reply saved as usual makes no notice', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final llm = _Llm();
    final background = _Background();
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
        streamBackgroundCoordinatorProvider.overrideWithValue(background),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    await _models(db);
    await container.read(providersControllerProvider.future);
    final chat = container.read(chatControllerProvider.notifier);
    await pumpEventQueue(times: 50);
    chat.setModel('p/m');
    final thrown = await _sendCatching(() => chat.send('Hello'));
    expect(thrown, isNull);
    final reply = container.read(chatControllerProvider).messages.last;
    expect(
      (reply.text, reply.incomplete, reply.error),
      ('Hello.', false, null),
    );
    expect(container.read(notificationServiceProvider), isEmpty);
    expect(background.counts, [1, 0]);
  });

  test('CHAT-48 line 3: a picture that cannot be stored keeps the words and '
      'pictures, pinned files given back without deleting them', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final llm = _Llm();
    final store = _FailingPin(db);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(store),
        llmServiceProvider.overrideWithValue(llm),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    await _models(db);
    await container.read(providersControllerProvider.future);
    final chat = container.read(chatControllerProvider.notifier);
    await pumpEventQueue(times: 50);
    chat.setModel('p/m');
    final thrown = await _sendCatching(
      () => chat.send(
        'Where were these taken?',
        imageFileIds: const ['first', 'second'],
      ),
    );
    final state = container.read(chatControllerProvider);
    expect(thrown, isNull);
    expect(state.sending, isFalse);
    final prompt = state.messages.single;
    expect(prompt.role, Role.user);
    expect(prompt.text, 'Where were these taken?');
    expect(prompt.imageFileIds, ['first', 'second']);
    expect(store.pinned, ['first']);
    expect(store.unpinned, ['first']);
    expect(store.released, isEmpty);
    expect(llm.turns, 0);
    expect(container.read(notificationServiceProvider), hasLength(1));
    // A picture not stored for want of room says so (CALL-58 B).
    expect(
      container.read(notificationServiceProvider).single.message,
      lookupAppLocalizations(const Locale('en')).errorStorageFull,
    );
  });
}
