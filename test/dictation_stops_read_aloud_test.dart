// SPEECH-54 A (the owner, 2026-11-30): starting dictation stops any
// read-aloud in progress first, as a tap on its Stop does, and its control
// goes back to Read: Chat's microphone, Draw's (the same MicButton) and a
// Translate card's, all of which start a dictation session (not Call's live
// listening). Buddy then never listens while it speaks, as Call already
// doesn't: no echo of the read typed into the box, and no Android read
// stalled by the recorder's audio focus. Before, the read played on.
//
// BD-SPEECH-54 B (the owner, 2026-12-01): and no read starts while that
// microphone listens. A Chat read still checking its voice as the
// microphone opens, or a Read tapped while dictating, ends at once, its
// control back to Read, where it played into the microphone. Call's live
// listening keeps no read from starting.
import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/translate/translate_speech.dart';
import 'package:buddy/features/voice/mic_button.dart';
import 'package:buddy/features/voice/voice_status_controller.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/services/speech/stt_backend.dart';
import 'package:buddy/services/speech/tts_backend.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// What happened, in order: the voice's stops and the microphone's opening.
final _order = <String>[];

class _Settings implements SettingsRepo {
  @override
  Future<String?> getString(String key) async => null;
  @override
  Future<bool?> getBool(String key) async => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Audio implements AudioSource {
  @override
  Stream<Uint8List> start({int sampleRate = 16000}) {
    _order.add('microphone opens');
    return const Stream.empty();
  }

  @override
  Future<void> stop() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> resume() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A voice that reads until it is stopped.
class _Voice implements TtsBackend {
  StreamController<TtsEvent>? active;
  int stops = 0;
  @override
  String get id => 'test';
  @override
  Stream<TtsEvent> speak(String text, {String? localeId, String? instruct}) {
    final controller = StreamController<TtsEvent>();
    active = controller;
    controller.add(const TtsStarted());
    return controller.stream;
  }

  /// A player takes a moment to stop.
  @override
  Future<void> stop() async {
    stops++;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    _order.add('voice stopped');
    await active?.close();
  }

  @override
  void refreshFrom(TtsBackend other) {}
  @override
  void dispose() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A recognizer that listens until it is cancelled. Its Stop closes nothing:
/// the last words are still being recognized, the microphone already shut.
class _Ears extends SttBackend {
  final _sessions = <StreamController<SttEvent>>[];
  @override
  String get id => 'ears';
  @override
  Stream<SttEvent> listen({String? localeId, AudioSource? audioSource}) {
    final session = StreamController<SttEvent>();
    _sessions.add(session);
    session.add(const SttStateChanged(SttListenState.listening));
    return session.stream;
  }

  @override
  Future<void> stop() async {}
  @override
  Future<void> cancel() async {
    for (final session in _sessions) {
      if (!session.isClosed) unawaited(session.close());
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Resolver implements SpeechBackendResolver {
  _Resolver(this.voice, {this.ears, this.voiceCheck});
  final _Voice voice;

  /// The recognizer a microphone listens with; none ends its session at once.
  final _Ears? ears;

  /// Holds read-aloud's voice check (its availability) until completed.
  final Completer<void>? voiceCheck;
  @override
  Future<CloudSelection> cloudSelection(
    String key,
    ModelKind kind, {
    bool requireKey = true,
  }) async {
    await voiceCheck?.future;
    return CloudSelection.ready;
  }

  @override
  Future<({TtsBackend backend, String key, String modelId})?> readAloudTts({
    bool wantChinese = false,
    String language = 'en',
  }) async => (backend: voice, key: 'engine', modelId: 'test');
  @override
  Future<SttBackend?> dictationStt({String? language}) async => ears;
  @override
  Future<SttBackend?> liveStt({bool allowOnDevice = true}) async => ears;
  @override
  Future<SttBackend?> liveFallbackStt({String? language}) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Records how a screen's microphone asks for a session.
class _Mic implements SpeechService {
  final live = <bool>[];
  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async => const SpeechAvailability.available('test');
  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) {
    this.live.add(live);
    return SpeechInputSession(
      events: const Stream.empty(),
      stop: () async {},
      cancel: () async {},
      pause: () async {},
      resume: () async {},
      onSetLanguage: (_) async {},
    );
  }

  @override
  Future<void> cancelListening() async {}
  @override
  Future<List<SttLocale>> sttLocales() async => const [SttLocale('')];
  @override
  Future<String?> sttLocalePref() async => null;
  @override
  Future<void> warmUp() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

(SpeechService, _Voice) _service({_Ears? ears, Completer<void>? voiceCheck}) {
  final voice = _Voice();
  return (
    SpeechService(
      resolver: _Resolver(voice, ears: ears, voiceCheck: voiceCheck),
      settings: _Settings(),
      audioSource: _Audio(),
    ),
    voice,
  );
}

/// A microphone's session, begun and still listening.
Future<(SpeechInputSession, StreamSubscription<SttEvent>)> _listening(
  SpeechService service, {
  bool live = false,
}) async {
  final session = service.listenSession(live: live);
  final subscription = session.listen((_) {}, onError: (Object _) {});
  await Future<void>.delayed(const Duration(milliseconds: 50));
  await pumpEventQueue();
  return (session, subscription);
}

/// Starts a dictation session as a screen's microphone does, and lets it
/// begin.
Future<StreamSubscription<SttEvent>> _dictate(
  SpeechService service, {
  bool live = false,
}) async {
  final session = service.listenSession(live: live);
  final subscription = session.listen((_) {}, onError: (Object _) {});
  await Future<void>.delayed(const Duration(milliseconds: 50));
  await pumpEventQueue();
  return subscription;
}

void main() {
  setUp(_order.clear);

  test('dictation ends a read in progress as its Stop does, and the voice '
      'stops before the microphone opens', () async {
    final (service, voice) = _service();
    final events = <TtsEvent>[];
    final readDone = Completer<void>();
    final read = service
        .speak('Take the bus to the square.')
        .listen(events.add, onDone: readDone.complete);
    await pumpEventQueue();
    expect(voice.active, isNotNull, reason: 'the read is playing');

    final dictation = await _dictate(service);

    await readDone.future.timeout(const Duration(seconds: 2));
    expect(events.last, isA<TtsCancelled>());
    expect(_order, ['voice stopped', 'microphone opens']);
    await read.cancel();
    await dictation.cancel();
  });

  test('dictation with nothing reading leaves the voice alone', () async {
    final (service, voice) = _service();
    final done = Completer<void>();
    service.speak('Done.').listen(null, onDone: done.complete);
    await pumpEventQueue();
    await voice.active!.close();
    await done.future.timeout(const Duration(seconds: 2));

    final dictation = await _dictate(service);

    expect(voice.stops, 0);
    expect(_order, ['microphone opens']);
    await dictation.cancel();
  });

  test('Call\'s live listening leaves a read alone (Call never listens '
      'while it speaks, by its own rule)', () async {
    final (service, voice) = _service();
    final events = <TtsEvent>[];
    final read = service.speak('A reply.').listen(events.add);
    await pumpEventQueue();

    final listening = await _dictate(service, live: true);

    expect(voice.stops, 0);
    expect(events.whereType<TtsCancelled>(), isEmpty);
    await read.cancel();
    await listening.cancel();
  });

  testWidgets('Chat\'s read of a reply goes back to idle when dictation '
      'starts', (tester) async {
    final (service, _) = _service();
    final container = ProviderContainer(
      overrides: [
        speechServiceProvider.overrideWithValue(service),
        settingsRepoProvider.overrideWithValue(_Settings()),
      ],
    );
    addTearDown(container.dispose);
    final voice = container.read(voiceStatusProvider.notifier);
    late StreamSubscription<SttEvent> dictation;
    await tester.runAsync(() async {
      await voice.read('m1', 'Take the bus to the square.');
      await pumpEventQueue();
      expect(voice.isReading('m1'), isTrue);

      dictation = await _dictate(service);
    });

    expect(container.read(voiceStatusProvider).isActive, isFalse);
    await tester.runAsync(dictation.cancel);
  });

  testWidgets('a Translate card\'s read ends when dictation starts, which '
      'brings its Read control back', (tester) async {
    final (service, voice) = _service();
    late WidgetRef speechRef;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [speechServiceProvider.overrideWithValue(service)],
        child: MaterialApp(
          home: Consumer(
            builder: (context, ref, _) {
              speechRef = ref;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      final done = Completer<void>();
      // The seam TranslateReadAloud reads through: its onDone is what turns
      // its Stop back into Read.
      final read = await speakTranslateText(
        speechRef,
        'Bonjour',
        localeId: 'en',
        isCurrent: () => true,
        onUnavailable: () => fail('voice unexpectedly unavailable'),
        onDone: done.complete,
        onError: (error) => fail('$error'),
      );
      await pumpEventQueue();
      expect(voice.active, isNotNull, reason: 'the read is playing');

      final dictation = await _dictate(service);

      await done.future.timeout(const Duration(seconds: 2));
      expect(voice.stops, 1);
      await read?.cancel();
      await dictation.cancel();
    });
  });

  testWidgets('Chat\'s and Draw\'s microphone asks for a dictation session, '
      'not Call\'s live one', (tester) async {
    final mic = _Mic();
    final container = ProviderContainer(
      overrides: [speechServiceProvider.overrideWithValue(mic)],
    );
    addTearDown(container.dispose);
    final text = TextEditingController();
    addTearDown(text.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        MicButton(controller: text, enabled: true),
        scaffold: true,
      ),
    );

    await tester.tap(find.byIcon(AppIcons.mic));
    await tester.pump();

    expect(mic.live, [false]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  group('no read starts while the microphone listens '
      '(BD-SPEECH-54 B)', () {
    test('a read asked for while dictating ends at once, as its Stop ends '
        'it, and the voice never speaks', () async {
      final (service, voice) = _service(ears: _Ears());
      final (_, dictation) = await _listening(service);

      final events = <TtsEvent>[];
      final done = Completer<void>();
      service
          .speak('Take the bus to the square.')
          .listen(events.add, onDone: done.complete);
      await done.future.timeout(const Duration(seconds: 2));

      expect(events.single, isA<TtsCancelled>());
      expect(voice.active, isNull, reason: 'nothing played');
      await dictation.cancel();
    });

    for (final (how, close)
        in <(String, Future<void> Function(SpeechInputSession))>[
          // The last words are still being recognized; the microphone is shut.
          ('Stop', (session) => session.stop()),
          ('a cancel', (session) => session.cancel()),
        ]) {
      test('once $how closes the microphone, a read plays', () async {
        final (service, voice) = _service(ears: _Ears());
        final (session, dictation) = await _listening(service);
        await close(session);

        final events = <TtsEvent>[];
        final read = service.speak('A reply.').listen(events.add);
        await pumpEventQueue();

        expect(voice.active, isNotNull, reason: 'the read plays');
        expect(events.whereType<TtsCancelled>(), isEmpty);
        await read.cancel();
        await dictation.cancel();
      });
    }

    test('Call\'s live listening keeps no read from starting', () async {
      final (service, voice) = _service(ears: _Ears());
      final (_, listening) = await _listening(service, live: true);

      final events = <TtsEvent>[];
      final read = service.speak('A reply.').listen(events.add);
      await pumpEventQueue();

      expect(voice.active, isNotNull, reason: 'the read plays');
      expect(events.whereType<TtsCancelled>(), isEmpty);
      await read.cancel();
      await listening.cancel();
    });

    // Real time, not a widget test's: the held voice check must finish.
    ProviderContainer chat(SpeechService service) {
      final container = ProviderContainer(
        overrides: [
          speechServiceProvider.overrideWithValue(service),
          settingsRepoProvider.overrideWithValue(_Settings()),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    test('Chat: a read still checking its voice as the microphone opens '
        'ends instead of playing, back to Read', () async {
      final voiceCheck = Completer<void>();
      final (service, tts) = _service(ears: _Ears(), voiceCheck: voiceCheck);
      final container = chat(service);
      final voice = container.read(voiceStatusProvider.notifier);
      // Auto-read as a reply ends: its Stop shows while the voice is
      // checked.
      final reading = voice.read('m1', 'Take the bus to the square.');
      await pumpEventQueue();
      expect(voice.isReading('m1'), isTrue);

      final (_, dictation) = await _listening(service);
      voiceCheck.complete();
      await reading;
      await pumpEventQueue();

      expect(container.read(voiceStatusProvider).isActive, isFalse);
      expect(tts.active, isNull, reason: 'nothing played');
      await dictation.cancel();
    });

    test('Chat: a Read tapped while dictating does nothing, its control '
        'back to Read', () async {
      final (service, tts) = _service(ears: _Ears());
      final container = chat(service);
      final voice = container.read(voiceStatusProvider.notifier);
      final (_, dictation) = await _listening(service);

      await voice.read('m1', 'Take the bus to the square.');
      await pumpEventQueue();

      expect(container.read(voiceStatusProvider).isActive, isFalse);
      expect(tts.active, isNull, reason: 'nothing played');
      await dictation.cancel();
    });

    testWidgets('Translate: a card\'s Read tapped while dictating ends, its '
        'Read control back', (tester) async {
      final (service, tts) = _service(ears: _Ears());
      late WidgetRef speechRef;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [speechServiceProvider.overrideWithValue(service)],
          child: MaterialApp(
            home: Consumer(
              builder: (context, ref, _) {
                speechRef = ref;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      await tester.runAsync(() async {
        final (_, dictation) = await _listening(service);
        final done = Completer<void>();
        // TranslateReadAloud's seam: its onDone turns its Stop back into
        // Read.
        final read = await speakTranslateText(
          speechRef,
          'Bonjour',
          localeId: 'en',
          isCurrent: () => true,
          onUnavailable: () => fail('voice unexpectedly unavailable'),
          onDone: done.complete,
          onError: (error) => fail('$error'),
        );

        await done.future.timeout(const Duration(seconds: 2));
        expect(tts.active, isNull, reason: 'nothing played');
        await read?.cancel();
        await dictation.cancel();
      });
    });
  });
}
