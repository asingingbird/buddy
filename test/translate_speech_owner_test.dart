import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/translate/translate_read_aloud.dart';
import 'package:buddy/features/translate/translate_speech.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/services/speech/tts_backend.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _Speech implements SpeechService {
  late final events = StreamController<TtsEvent>(
    onCancel: () => cancellations++,
  );
  String? availabilityLanguage;
  String? spokenLanguage;
  int stops = 0;
  int cancellations = 0;
  Completer<SpeechAvailability>? availabilityGate;
  bool granted = false;
  bool grantOnRequest = true;
  int permissionRequests = 0;
  int availabilityChecks = 0;
  int listeningSessions = 0;
  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async {
    availabilityChecks++;
    return granted
        ? const SpeechAvailability.available('test')
        : const SpeechAvailability.unavailable(SpeechRemedy.grantPermission);
  }

  @override
  Future<bool> requestMicPermission() async {
    permissionRequests++;
    return granted = grantOnRequest;
  }

  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) {
    listeningSessions++;
    return SpeechInputSession(
      events: const Stream.empty(),
      stop: () async {},
      cancel: () async {},
      pause: () async {},
      resume: () async {},
    );
  }

  @override
  Future<SpeechAvailability> ttsAvailability({String language = 'en'}) async {
    availabilityLanguage = language;
    if (availabilityGate case final gate?) return gate.future;
    return const SpeechAvailability.available('test');
  }

  @override
  Stream<TtsEvent> speak(
    String text, {
    String? localeId,
    String? instruct,
    bool updateChatFallback = false,
  }) {
    spokenLanguage = localeId;
    return events.stream;
  }

  @override
  Future<void> stopSpeaking() async {
    stops++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Settings implements SettingsRepo {
  @override
  Future<String?> getString(String key) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Audio implements AudioSource {
  @override
  Stream<Uint8List> start({int sampleRate = 16000}) => const Stream.empty();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Voice implements TtsBackend {
  StreamController<TtsEvent>? active;
  final spoken = <String>[];
  int stops = 0;
  @override
  String get id => 'test';
  @override
  Stream<TtsEvent> speak(String text, {String? localeId, String? instruct}) {
    unawaited(active?.close());
    final controller = StreamController<TtsEvent>();
    active = controller;
    spoken.add(text);
    controller.add(const TtsStarted());
    controller.onCancel = () {
      if (identical(active, controller)) active = null;
    };
    return controller.stream;
  }

  @override
  Future<void> stop() async {
    stops++;
    await active?.close();
  }

  @override
  void refreshFrom(TtsBackend other) {}
  @override
  void dispose() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Resolver implements SpeechBackendResolver {
  _Resolver(this.voice);
  final _Voice voice;
  late final resolvingB = Completer<void>();
  late final releaseB = Completer<void>();
  int requests = 0;
  @override
  Future<CloudSelection> cloudSelection(
    String key,
    ModelKind kind, {
    bool requireKey = true,
  }) async => CloudSelection.ready;
  @override
  Future<({TtsBackend backend, String key, String modelId})?> readAloudTts({
    bool wantChinese = false,
    String language = 'en',
  }) async {
    if (++requests == 2) {
      resolvingB.complete();
      await releaseB.future;
    }
    return (backend: voice, key: 'same-engine', modelId: 'test');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  for (final compact in [true, false]) {
    for (final complete in [true, false]) {
      testWidgets(
        'read aloud restores its control compact=$compact complete=$complete',
        (tester) async {
          final speech = _Speech();
          final container = ProviderContainer(
            overrides: [speechServiceProvider.overrideWithValue(speech)],
          );
          addTearDown(container.dispose);
          await tester.pumpWidget(
            l10nProviderHost(
              container,
              Scaffold(
                body: Center(
                  child: TranslateReadAloud(
                    text: 'Hello',
                    localeId: 'en',
                    compact: compact,
                  ),
                ),
              ),
            ),
          );
          final read = findTooltip('Read');
          final center = tester.getCenter(read);
          await tester.tap(read);
          await tester.pump();
          // The Stop keeps the Read button's highlight: the icon button's
          // circle, or the message action chip.
          final stop = find.byType(
            compact ? CircleStopButton : MessageActionStop,
          );
          expect(stop, findsOneWidget);
          expect(read, findsNothing);
          expect(tester.getCenter(stop), center);
          if (complete) {
            speech.events.add(const TtsCompleted());
            await tester.runAsync(() => speech.events.close());
          } else {
            await tester.tap(stop);
          }
          await tester.pump();
          expect(stop, findsNothing);
          expect(tester.getCenter(read), center);
          expect(speech.cancellations, 1);
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.runAsync(() => speech.events.close());
        },
      );
    }
  }

  // The owner's XC-73.5 A (2026-11-30): Translate greys its card's Read
  // while the card translates; a reading under way then ends.
  testWidgets('a disabled compact Read is greyed, and disabling it ends a '
      'reading', (tester) async {
    final speech = _Speech();
    final container = ProviderContainer(
      overrides: [speechServiceProvider.overrideWithValue(speech)],
    );
    addTearDown(container.dispose);
    final enabled = ValueNotifier(true);
    addTearDown(enabled.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        Scaffold(
          body: Center(
            child: ValueListenableBuilder<bool>(
              valueListenable: enabled,
              builder: (context, on, _) => TranslateReadAloud(
                text: 'Hello',
                localeId: 'en',
                compact: true,
                enabled: on,
              ),
            ),
          ),
        ),
      ),
    );
    final read = findTooltip('Read');
    IconButton button() => tester.widget<IconButton>(
      find.ancestor(of: read, matching: find.byType(IconButton)).first,
    );
    await tester.tap(read);
    await tester.pump();
    expect(find.byType(CircleStopButton), findsOneWidget);

    enabled.value = false;
    await tester.pump();
    expect(find.byType(CircleStopButton), findsNothing);
    expect(speech.cancellations, 1);
    expect(button().onPressed, isNull);
    await tester.tap(read, warnIfMissed: false);
    await tester.pump();
    expect(find.byType(CircleStopButton), findsNothing);

    enabled.value = true;
    await tester.pump();
    expect(button().onPressed, isNotNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => speech.events.close());
  });

  testWidgets('Read stops when its tool is hidden, as it does on Back', (
    tester,
  ) async {
    final speech = _Speech();
    final container = ProviderContainer(
      overrides: [speechServiceProvider.overrideWithValue(speech)],
    );
    addTearDown(container.dispose);
    // A hidden shell branch (another tab) or a page over the tool turns its
    // tickers off.
    final shown = ValueNotifier(true);
    addTearDown(shown.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        Scaffold(
          body: Center(
            child: ValueListenableBuilder<bool>(
              valueListenable: shown,
              builder: (context, visible, child) =>
                  TickerMode(enabled: visible, child: child!),
              child: const TranslateReadAloud(text: 'Hello', localeId: 'en'),
            ),
          ),
        ),
      ),
    );
    final read = findTooltip('Read');
    await tester.tap(read);
    await tester.pump();
    expect(find.byType(MessageActionStop), findsOneWidget);

    shown.value = false;
    await tester.pump();
    await tester.pump();
    expect(speech.cancellations, 1);
    shown.value = true;
    await tester.pump();
    expect(find.byType(MessageActionStop), findsNothing);
    expect(read, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => speech.events.close());
  });

  testWidgets(
    'Translate first dictation requests permission and rechecks availability',
    (tester) async {
      final speech = _Speech();
      final container = ProviderContainer(
        overrides: [speechServiceProvider.overrideWithValue(speech)],
      );
      addTearDown(container.dispose);
      final seam = Provider<Future<SpeechInputSession?>>(
        (ref) => prepareTranslateDictation(
          ref,
          localeId: 'en',
          isCurrent: () => true,
        ),
      );
      expect(await container.read(seam), isNotNull);
      expect(speech.permissionRequests, 1);
      expect(speech.availabilityChecks, 2);
      expect(speech.listeningSessions, 1);
    },
  );
  testWidgets(
    'Translate refused microphone explains system settings without starting capture',
    (tester) async {
      final speech = _Speech()..grantOnRequest = false;
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [
          speechServiceProvider.overrideWithValue(speech),
          appDatabaseProvider.overrideWithValue(db),
        ],
      );
      addTearDown(container.dispose);
      final seam = Provider<Future<SpeechInputSession?>>(
        (ref) => prepareTranslateDictation(
          ref,
          localeId: 'en',
          isCurrent: () => true,
        ),
      );
      expect(await container.read(seam), isNull);
      expect(speech.permissionRequests, 1);
      expect(speech.listeningSessions, 0);
      expect(
        container.read(notificationServiceProvider).last.message,
        'Voice input needs microphone permission. Enable it in system settings.',
      );
    },
  );

  testWidgets('known target voice, event error and explicit player Stop', (
    tester,
  ) async {
    final speech = _Speech();
    StreamSubscription<TtsEvent>? subscription;
    Object? failure;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [speechServiceProvider.overrideWithValue(speech)],
        child: MaterialApp(
          home: Consumer(
            builder: (context, ref, child) => TextButton(
              onPressed: () async {
                subscription = await speakTranslateText(
                  ref,
                  '你好',
                  localeId: 'zh',
                  isCurrent: () => true,
                  onUnavailable: () {},
                  onDone: () {},
                  onError: (error) {
                    failure = error;
                  },
                );
              },
              child: const Text('Read'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Read'));
    await tester.pump();
    expect(speech.availabilityLanguage, 'zh');
    expect(speech.spokenLanguage, 'zh');
    speech.events.add(const TtsError('voice failed'));
    await tester.pump();
    expect(failure, isA<StateError>());
    await tester.runAsync(() => subscription!.cancel());
    expect(speech.cancellations, 1);
    expect(speech.stops, 0);
    await tester.runAsync(() => speech.events.close());
  });
  testWidgets('Stop during voice availability prevents delayed playback', (
    tester,
  ) async {
    final speech = _Speech()
      ..availabilityGate = Completer<SpeechAvailability>();
    late WidgetRef speechRef;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [speechServiceProvider.overrideWithValue(speech)],
        child: MaterialApp(
          home: Consumer(
            builder: (context, ref, _) {
              speechRef = ref;
              return const Text('Pending read');
            },
          ),
        ),
      ),
    );
    var current = true;
    var callbacks = 0;
    final read = speakTranslateText(
      speechRef,
      'late voice',
      localeId: 'en',
      isCurrent: () => current,
      onUnavailable: () => callbacks++,
      onDone: () => callbacks++,
      onError: (_) => callbacks++,
    );
    current = false;
    speech.availabilityGate!.complete(
      const SpeechAvailability.available('test'),
    );
    await tester.runAsync(() async => expect(await read, isNull));
    expect(speech.spokenLanguage, isNull);
    expect(callbacks, 0);
  });

  test(
    'global speech Stop closes its owner stream with cancellation',
    () async {
      final voice = _Voice();
      final service = SpeechService(
        resolver: _Resolver(voice),
        settings: _Settings(),
        audioSource: _Audio(),
      );
      final events = <TtsEvent>[];
      final done = Completer<void>();
      final subscription = service
          .speak('A')
          .listen(events.add, onDone: done.complete);
      await pumpEventQueue();
      expect(voice.spoken, ['A']);
      await service.stopSpeaking();
      await done.future.timeout(const Duration(seconds: 2));
      expect(events.whereType<TtsCancelled>(), hasLength(1));
      expect(voice.stops, 1);
      await subscription.cancel();
    },
  );
  for (final stopWhilePending in [true, false]) {
    testWidgets(
      'Stop card A preserves B ${stopWhilePending ? 'during resolution' : 'on the same playing engine'}',
      (tester) async {
        final voice = _Voice();
        final resolver = _Resolver(voice);
        final service = SpeechService(
          resolver: resolver,
          settings: _Settings(),
          audioSource: _Audio(),
        );
        late WidgetRef speechRef;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [speechServiceProvider.overrideWithValue(service)],
            child: MaterialApp(
              home: Consumer(
                builder: (context, ref, _) {
                  speechRef = ref;
                  return const Text('Two-card speech seam');
                },
              ),
            ),
          ),
        );
        await tester.runAsync(() async {
          Future<StreamSubscription<TtsEvent>> read(String text) async =>
              (await speakTranslateText(
                speechRef,
                text,
                localeId: 'en',
                isCurrent: () => true,
                onUnavailable: () => fail('voice unexpectedly unavailable'),
                onDone: () {},
                onError: (error) => fail('$error'),
              ))!;
          final a = await read('A');
          await pumpEventQueue();
          expect(voice.spoken, ['A']);
          final b = await read('B');
          await resolver.resolvingB.future;
          if (stopWhilePending) {
            await a.cancel().timeout(const Duration(seconds: 2));
          }
          resolver.releaseB.complete();
          await pumpEventQueue();
          expect(voice.spoken, ['A', 'B']);
          if (!stopWhilePending) {
            await a.cancel().timeout(const Duration(seconds: 2));
          }
          expect(voice.stops, stopWhilePending ? 1 : 0);
          expect(voice.active, isNotNull);
          await b.cancel().timeout(const Duration(seconds: 2));
        });
      },
    );
  }
}
