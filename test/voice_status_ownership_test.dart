import 'dart:async';
import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/voice/read_aloud_button.dart';
import 'package:buddy/features/voice/voice_status_controller.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _Settings implements SettingsRepo {
  @override
  Future<bool?> getBool(String key) async => false;
  @override
  Future<String?> getString(String key) async => null;
  @override
  Future<double?> getDouble(String key) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Speech implements SpeechService {
  final gates = <Completer<SpeechAvailability>>[];
  final streams = <String, StreamController<TtsEvent>>{};
  final cancellations = <String>[];
  @override
  String detectReadAloudLanguage(String text) => 'en';
  @override
  Future<SpeechAvailability> ttsAvailability({String language = 'en'}) {
    final gate = Completer<SpeechAvailability>();
    gates.add(gate);
    return gate.future;
  }

  @override
  Stream<TtsEvent> speak(
    String text, {
    String? localeId,
    String? instruct,
    bool updateChatFallback = false,
  }) {
    final stream = StreamController<TtsEvent>(
      onCancel: () => cancellations.add(text),
    );
    streams[text] = stream;
    return stream.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Speech speech;
  late ProviderContainer container;
  late VoiceStatusController voice;
  late AppDatabase database;
  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    speech = _Speech();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(database),
        settingsRepoProvider.overrideWithValue(_Settings()),
        speechServiceProvider.overrideWithValue(speech),
      ],
    );
    voice = container.read(voiceStatusProvider.notifier);
  });
  tearDown(() async {
    container.dispose();
    for (final stream in speech.streams.values) {
      await stream.close();
    }
    await database.close();
  });

  test('overlapping availability gates start only the newest read', () async {
    final a = voice.read('a', 'A');
    final b = voice.read('b', 'B');
    for (final gate in speech.gates) {
      gate.complete(const SpeechAvailability.available('test'));
    }
    await Future.wait([a, b]);
    expect(speech.streams.keys, ['B']);
    expect(container.read(voiceStatusProvider).playingMessageId, 'b');
    speech.streams['B']!.add(
      const TtsWordBoundary(word: 'B', start: 0, end: 1),
    );
    await pumpEventQueue();
    expect(container.read(voiceStatusProvider).wordEnd, 1);
    await voice.stop();
    expect(speech.cancellations, ['B']);
  });

  test('old stream completion cannot clear a replacement read', () async {
    final a = voice.read('a', 'A');
    speech.gates[0].complete(const SpeechAvailability.available('test'));
    await a;
    final closing = speech.streams['A']!.close();
    final b = voice.read('b', 'B');
    speech.gates[1].complete(const SpeechAvailability.available('test'));
    await b;
    await closing;
    await pumpEventQueue();
    expect(container.read(voiceStatusProvider).playingMessageId, 'b');
    expect(container.read(voiceStatusProvider).activity, VoiceActivity.reading);
    await voice.stop();
    expect(speech.cancellations, contains('B'));
  });

  test('Stop during availability prevents delayed playback', () async {
    final read = voice.read('a', 'A');
    await voice.stop();
    speech.gates.single.complete(const SpeechAvailability.available('test'));
    await read;
    expect(speech.streams, isEmpty);
    expect(container.read(voiceStatusProvider).activity, VoiceActivity.none);
  });

  test('disposal during availability prevents delayed playback', () async {
    final read = voice.read('a', 'A');
    container.dispose();
    speech.gates.single.complete(const SpeechAvailability.available('test'));
    await read;
    expect(speech.streams, isEmpty);
  });

  test(
    'availability exception uses the typed presenter and resets playback',
    () async {
      final read = voice.read('a', 'A');
      speech.gates.single.completeError(
        const SocketException('private network detail'),
      );
      await read;
      expect(container.read(voiceStatusProvider).activity, VoiceActivity.none);
      expect(
        container.read(notificationServiceProvider).last.message,
        container.read(appLocalizationsProvider).errorNetwork,
      );
    },
  );

  test(
    'stream exception is presented instead of silently clearing read-aloud',
    () async {
      final read = voice.read('a', 'A');
      speech.gates.single.complete(const SpeechAvailability.available('test'));
      await read;
      speech.streams['A']!.addError(TimeoutException('private timeout detail'));
      await pumpEventQueue();
      expect(container.read(voiceStatusProvider).activity, VoiceActivity.none);
      expect(
        container.read(notificationServiceProvider).last.message,
        container.read(appLocalizationsProvider).errorTimeout,
      );
      expect(speech.cancellations, ['A']);
    },
  );

  test('typed TTS data-event cause selects the network remedy', () async {
    final read = voice.read('a', 'A');
    speech.gates.single.complete(const SpeechAvailability.available('test'));
    await read;
    speech.streams['A']!.add(
      const TtsError(
        'private provider text',
        cause: SocketException('network failed'),
      ),
    );
    await pumpEventQueue();
    expect(
      container.read(notificationServiceProvider).last.message,
      container.read(appLocalizationsProvider).errorNetwork,
    );
    expect(container.read(voiceStatusProvider).activity, VoiceActivity.none);
  });

  testWidgets(
    'message recycling preserves playback and shared Stop cancels its handle',
    (tester) async {
      final read = voice.read('a', 'A');
      speech.gates.single.complete(const SpeechAvailability.available('test'));
      await read;
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const ReadAloudButton(messageId: 'a', text: 'A'),
          scaffold: true,
        ),
      );
      expect(find.byType(MessageActionStop), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(speech.cancellations, isEmpty);
      expect(
        container.read(voiceStatusProvider).activity,
        VoiceActivity.reading,
      );
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const ReadAloudButton(messageId: 'a', text: 'A'),
          scaffold: true,
        ),
      );
      await tester.tap(findTooltip('Stop'));
      await tester.pump();
      expect(speech.cancellations, ['A']);
      expect(container.read(voiceStatusProvider).activity, VoiceActivity.none);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
