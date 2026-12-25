import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/voice/voice_status_controller.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// Report → Hide reply while that reply is read aloud (REG-220): the read
/// stops, because hearing a reply the user just hid defeats hiding it. A read
/// of another reply goes on, and Show does not start one.
class _Speech extends SpeechService {
  _Speech({
    required super.resolver,
    required super.settings,
    required super.audioSource,
  });

  /// The text of every read that was cancelled.
  final cancelled = <String>[];

  @override
  String detectReadAloudLanguage(String text) => 'en';

  @override
  Future<SpeechAvailability> ttsAvailability({String? language}) async =>
      const SpeechAvailability.available('test');

  /// Plays until cancelled.
  @override
  Stream<TtsEvent> speak(
    String text, {
    String? localeId,
    String? instruct,
    bool updateChatFallback = false,
  }) {
    late final StreamController<TtsEvent> read;
    read = StreamController<TtsEvent>(
      onListen: () => read.add(const TtsStarted()),
      onCancel: () => cancelled.add(text),
    );
    return read.stream;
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

const _first = 'zithers klaxons quibbles';
const _second = 'a second reply about jigsaws';

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late _Speech speech;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        streamBackgroundCoordinatorProvider.overrideWithValue(_Background()),
        speechServiceProvider.overrideWith(
          (ref) => speech = _Speech(
            resolver: ref.watch(speechBackendResolverProvider),
            settings: ref.watch(settingsRepoProvider),
            audioSource: ref.watch(audioSourceProvider),
          ),
        ),
      ],
    );
    final providers = ProviderRepo(db);
    await providers.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'OpenAI',
        kind: ProviderKind.openai,
        baseUrl: 'https://api.openai.com',
        keyRef: 'k1',
      ),
    );
    await providers.upsertModel(
      const ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'gpt-4.1',
        displayName: 'GPT-4.1',
      ),
    );
    final sessions = container.read(sessionRepoProvider);
    await sessions.upsertSession(
      const SessionRow(
        id: 's1',
        title: 'a chat',
        defaultModelRef: 'p1/m1',
        createdAt: 1,
        updatedAt: 1,
      ),
    );
    var at = 1;
    for (final (id, role, text) in [
      ('s1_u1', Role.user, 'a prompt'),
      ('s1_a1', Role.assistant, _first),
      ('s1_u2', Role.user, 'another prompt'),
      ('s1_a2', Role.assistant, _second),
    ]) {
      await sessions.insertMessage(
        StoredMessage(
          id: id,
          sessionId: 's1',
          createdAt: at++,
          message: Message(
            role: role,
            parts: [TextPart(text)],
            modelRef: role == Role.assistant ? 'p1/m1' : null,
          ),
        ),
      );
    }
    await container.read(providersControllerProvider.future);
    await container.read(chatControllerProvider.notifier).openSession('s1');
  });

  tearDown(() {
    container.dispose();
    // Hide's save waits behind the chat's write queue, which the test's fake
    // clock no longer runs once the body ends; awaiting the close would hang.
    unawaited(db.close());
  });

  Future<void> pump(WidgetTester tester) async {
    const size = Size(900, 2400);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(size: size),
        child: l10nProviderHost(container, const ChatScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Pumps past the Report dialog's animations. A read in progress animates
  /// its Stop, so pumpAndSettle would not return while it plays.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> read(WidgetTester tester, String id, String text) async {
    unawaited(container.read(voiceStatusProvider.notifier).read(id, text));
    await settle(tester);
    expect(container.read(voiceStatusProvider).playingMessageId, id);
  }

  /// Leaves the chat.
  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  /// Report → Hide reply on the [index]-th reply.
  Future<void> hide(WidgetTester tester, int index) async {
    await tester.tap(findTooltip('Report').at(index));
    await settle(tester);
    await tester.tap(find.text('Hide reply'));
    await settle(tester);
  }

  testWidgets('hiding the reply being read aloud stops the read', (
    tester,
  ) async {
    await pump(tester);
    await read(tester, 's1_a1', _first);

    await hide(tester, 0);

    final voice = container.read(voiceStatusProvider);
    expect(voice.activity, VoiceActivity.none);
    expect(voice.playingMessageId, isNull);
    expect(speech.cancelled, [_first]);

    await tester.tap(find.text('Show'));
    await settle(tester);
    expect(
      container.read(voiceStatusProvider).activity,
      VoiceActivity.none,
      reason: 'Show does not start reading again',
    );
    await finish(tester);
  });

  testWidgets('hiding another reply leaves the current read playing', (
    tester,
  ) async {
    await pump(tester);
    await read(tester, 's1_a2', _second);

    await hide(tester, 0);

    final voice = container.read(voiceStatusProvider);
    expect(voice.activity, VoiceActivity.reading);
    expect(voice.playingMessageId, 's1_a2');
    expect(speech.cancelled, isEmpty);

    unawaited(container.read(voiceStatusProvider.notifier).stop());
    await finish(tester);
  });
}
