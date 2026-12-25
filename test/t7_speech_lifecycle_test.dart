import 'dart:async';
import 'dart:isolate';

import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_tts.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_worker.dart';
import 'package:buddy/services/speech/stt_backend.dart';
import 'package:buddy/services/speech/tts_backend.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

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
  Future<void> stop() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Backend extends SttBackend {
  int listens = 0;
  final results = StreamController<SttRescored>.broadcast();
  @override
  String get id => 'test';
  @override
  String get label => id;
  @override
  bool get capturesOwnAudio => false;
  @override
  Future<bool> isSupported() async => true;
  @override
  Future<bool> hasPermission() async => true;
  @override
  Future<bool> requestPermission() async => true;
  @override
  Future<List<SttLocale>> locales() async => [];
  @override
  Stream<SttEvent> listen({String? localeId, AudioSource? audioSource}) {
    listens++;
    return const Stream.empty();
  }

  @override
  Stream<SttRescored> get rescoredStream => results.stream;
  @override
  bool rescore(Uint8List pcm16, int requestId) {
    results.add(SttRescored('rescored $requestId', requestId));
    return true;
  }

  @override
  Future<void> stop() async {}
  @override
  Future<void> cancel() async {}
}

class _Resolver implements SpeechBackendResolver {
  Completer<SttBackend?> selected = Completer<SttBackend?>();
  TtsBackend? tts;
  Completer<void>? resolvingTts;
  final ttsSelected = Completer<void>();
  @override
  Future<({TtsBackend backend, String key, String modelId})?> readAloudTts({
    bool wantChinese = false,
    String language = 'en',
  }) async {
    if (!ttsSelected.isCompleted) ttsSelected.complete();
    await resolvingTts?.future;
    return tts == null ? null : (backend: tts!, key: 'test', modelId: 'test');
  }

  @override
  Future<({TtsBackend backend, String key, String modelId})?> callTts({
    bool wantChinese = false,
    String language = 'en',
  }) => readAloudTts(wantChinese: wantChinese, language: language);

  @override
  Future<SttBackend?> dictationStt({String? language}) => selected.future;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _WarmupVoice extends TtsBackend {
  final events = StreamController<TtsEvent>();
  final started = Completer<void>();
  int disposals = 0;
  int warmups = 0;

  @override
  String get id => 'warmup-test';
  @override
  String get label => 'Warmup test';
  @override
  bool get providesWordBoundaries => false;
  @override
  Future<bool> isSupported() async => true;
  @override
  Future<List<String>> languages() async => ['en', 'zh'];
  @override
  Stream<TtsEvent> speak(String text, {String? localeId, String? instruct}) {
    started.complete();
    return events.stream;
  }

  @override
  Future<void> stop() async {}
  @override
  void dispose() {
    disposals++;
    if (!events.isClosed) {
      events.add(const TtsCancelled());
      unawaited(events.close());
    }
  }

  @override
  Future<void> warmUp() async {
    warmups++;
  }
}

class _WarmupResolver implements SpeechBackendResolver {
  final voices = <String, _WarmupVoice>{};
  final requested = <String>[];
  Completer<void>? englishGate;
  final englishRequested = Completer<void>();

  @override
  Future<({TtsBackend backend, String key, String modelId})?> readAloudTts({
    bool wantChinese = false,
    String language = 'en',
  }) async {
    requested.add(language);
    if (language == 'en') {
      if (!englishRequested.isCompleted) englishRequested.complete();
      await englishGate?.future;
    }
    final voice = voices[language]!;
    return (backend: voice, key: 'voice|lang=$language', modelId: 'test');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Adapter extends CloudTtsAdapter {
  @override
  String get id => 'test';
  @override
  Future<List<CloudModelInfo>> listModels(
    CloudSpeechConfig cfg, {
    CancelToken? cancelToken,
  }) async => [];
  @override
  Future<CloudAudioClip> synthesize(
    String text,
    CloudSpeechConfig cfg, {
    CancelSignal? cancel,
    String? instruct,
  }) async => throw UnimplementedError();
}

class _CloudVoice extends CloudTts {
  _CloudVoice()
    : super(
        adapter: _Adapter(),
        config: const CloudSpeechConfig(baseUrl: '', apiKey: '', apiName: ''),
        backendId: 'cloud',
      );
  String? spoken;
  String? language;
  @override
  Stream<TtsEvent> speak(String text, {String? localeId, String? instruct}) {
    spoken = text;
    language = localeId;
    return Stream.value(const TtsCompleted());
  }

  @override
  Stream<TtsEvent> speakStream(
    Stream<String> chunks, {
    String? localeId,
    String? instruct,
  }) {
    spoken = 'stream';
    language = localeId;
    return Stream.value(const TtsCompleted());
  }

  // The fake resolver reuses this recording voice rather than constructing
  // fresh native playback owners for the cache to dispose.
  @override
  Future<void> dispose() async {}
}

void _worker(SendPort main) {
  final commands = ReceivePort();
  main.send(commands.sendPort);
  commands.listen((message) {
    if (message is SpeechWorkerShutdown) {
      main.send('freed');
      message.reply.send(true);
      commands.close();
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    for (final channel in [
      'xyz.luan/audioplayers.global',
      'xyz.luan/audioplayers',
    ]) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(channel), (_) async => null);
    }
  });
  test('Korean is handed to the selected cloud voice', () async {
    final voice = _CloudVoice();
    final resolver = _Resolver()..tts = voice;
    final service = SpeechService(
      resolver: resolver,
      settings: _Settings(),
      audioSource: _Audio(),
    );
    final events = await service.speak('안녕하세요', localeId: 'ko').toList();
    expect(events.whereType<TtsUnsupportedScript>(), isEmpty);
    expect(voice.spoken, '안녕하세요');
  });
  test(
    'hover warmup preserves another screen Chinese read and resumes when idle',
    () async {
      final chinese = _WarmupVoice();
      final english = _WarmupVoice();
      final resolver = _WarmupResolver()
        ..voices.addAll({'zh': chinese, 'en': english});
      final service = SpeechService(
        resolver: resolver,
        settings: _Settings(),
        audioSource: _Audio(),
      );
      final events = <TtsEvent>[];
      final read = service.speak('你好', localeId: 'zh').listen(events.add);
      await chinese.started.future;
      await service.warmUp();
      expect(resolver.requested, ['zh']);
      expect(chinese.disposals, 0);
      expect(events.whereType<TtsCancelled>(), isEmpty);
      await read.cancel();
      await service.warmUp();
      expect(resolver.requested, ['zh', 'en']);
      expect(english.warmups, 1);
      english.dispose();
    },
  );

  test('speech started during hover resolution keeps its engine', () async {
    final chinese = _WarmupVoice();
    final english = _WarmupVoice();
    final resolver = _WarmupResolver()
      ..voices.addAll({'zh': chinese, 'en': english})
      ..englishGate = Completer<void>();
    final service = SpeechService(
      resolver: resolver,
      settings: _Settings(),
      audioSource: _Audio(),
    );
    final warmup = service.warmUp();
    await resolver.englishRequested.future;
    final events = <TtsEvent>[];
    final read = service.speak('你好', localeId: 'zh').listen(events.add);
    await chinese.started.future;
    resolver.englishGate!.complete();
    await warmup;
    expect(chinese.disposals, 0);
    expect(english.disposals, 1);
    expect(english.warmups, 0);
    expect(events.whereType<TtsCancelled>(), isEmpty);
    await read.cancel();
    chinese.dispose();
  });

  test('cancellation during voice resolution never starts speech', () async {
    final voice = _CloudVoice();
    final resolver = _Resolver()
      ..tts = voice
      ..resolvingTts = Completer<void>();
    final service = SpeechService(
      resolver: resolver,
      settings: _Settings(),
      audioSource: _Audio(),
    );
    final subscription = service.speak('A sentence.').listen((_) {});
    await resolver.ttsSelected.future;
    final cancelled = subscription.cancel();
    resolver.resolvingTts!.complete();
    await cancelled;
    await pumpEventQueue();
    expect(voice.spoken, isNull);
  });
  test(
    'cancellation during streamed voice resolution never starts speech',
    () async {
      final voice = _CloudVoice();
      final resolver = _Resolver()
        ..tts = voice
        ..resolvingTts = Completer<void>();
      final service = SpeechService(
        resolver: resolver,
        settings: _Settings(),
        audioSource: _Audio(),
      );
      final subscription = service
          .speakCallStream(Stream.value('A sentence.'))
          .listen((_) {});
      await resolver.ttsSelected.future;
      final cancelled = subscription.cancel();
      resolver.resolvingTts!.complete();
      await cancelled;
      await pumpEventQueue();
      expect(voice.spoken, isNull);
    },
  );

  test(
    'known reply language wins for short speech and anchors ambiguous later reads',
    () async {
      final voice = _CloudVoice();
      final resolver = _Resolver()..tts = voice;
      final service = SpeechService(
        resolver: resolver,
        settings: _Settings(),
        audioSource: _Audio(),
      );
      await service
          .speak('Perfect.', localeId: 'en', updateChatFallback: true)
          .drain<void>();
      expect(voice.language, 'en');
      await service
          .speak('Bonjour.', localeId: 'fr', updateChatFallback: true)
          .drain<void>();
      expect(service.detectReadAloudLanguage('OK!'), 'fr');
    },
  );

  test(
    'Call and Translate keep explicit languages without changing Chat',
    () async {
      final voice = _CloudVoice();
      final service = SpeechService(
        resolver: _Resolver()..tts = voice,
        settings: _Settings(),
        audioSource: _Audio(),
      );
      await service
          .speak('Bonjour.', localeId: 'fr', updateChatFallback: true)
          .drain<void>();
      await service.speakCall('Olá.', localeId: 'pt').drain<void>();
      expect(voice.language, 'pt');
      expect(service.detectReadAloudLanguage('OK!'), 'fr');
      await service
          .speakCallStream(Stream.value('Hola.'), languageHint: 'es')
          .drain<void>();
      expect(voice.language, 'es');
      expect(service.detectReadAloudLanguage('OK!'), 'fr');
      // Translate uses the read-aloud voice, but never opts into Chat history.
      await service.speak('Perfetto.', localeId: 'it').drain<void>();
      expect(voice.language, 'it');
      expect(service.detectReadAloudLanguage('OK!'), 'fr');
      await service
          .speak('你好', localeId: 'zh', updateChatFallback: true)
          .drain<void>();
      expect(service.detectReadAloudLanguage('Sure!'), 'en');
    },
  );
  for (final action in ['cancel', 'subscription cancel']) {
    test('$action during backend selection never starts recognition', () async {
      final resolver = _Resolver();
      final service = SpeechService(
        resolver: resolver,
        settings: _Settings(),
        audioSource: _Audio(),
      );
      final backend = _Backend();
      addTearDown(backend.results.close);
      final session = service.listenSession();
      final subscription = session.listen((_) {});
      await pumpEventQueue();
      if (action == 'cancel') await service.cancelListening();
      if (action == 'subscription cancel') await subscription.cancel();
      resolver.selected.complete(backend);
      await pumpEventQueue();
      expect(backend.listens, 0);
      await subscription.cancel();
    });
  }

  test('rescore relay rebinds after the active backend changes', () async {
    final resolver = _Resolver();
    final service = SpeechService(
      resolver: resolver,
      settings: _Settings(),
      audioSource: _Audio(),
    );
    final first = _Backend();
    final second = _Backend();
    addTearDown(first.results.close);
    addTearDown(second.results.close);
    final events = <SttRescored>[];
    final results = service.rescored.listen(events.add);
    resolver.selected.complete(first);
    await service.listen().drain<void>();
    service.rescore(Uint8List(2), 1);
    await pumpEventQueue();
    resolver.selected = Completer<SttBackend?>()..complete(second);
    await service.listen().drain<void>();
    service.rescore(Uint8List(2), 2);
    first.results.add(const SttRescored('stale', 3));
    await pumpEventQueue();
    expect(events.map((event) => event.requestId), [1, 2]);
    await results.cancel();
    await service.cancelListening();
  });

  test('shutdown waits for native cleanup acknowledgement', () async {
    final worker = SpeechWorker((_) {});
    final cleaned = ReceivePort();
    final commands = Completer<SendPort>();
    final observed = <String>[];
    cleaned.listen((message) {
      if (message is SendPort) commands.complete(message);
      if (message is String) observed.add(message);
    });
    // A second observer port records cleanup even after normal events are muted.
    await worker.start(
      (port) => Isolate.spawn(_observedWorker, [port, cleaned.sendPort]),
    );
    await commands.future;
    await worker.dispose();
    await pumpEventQueue();
    expect(observed, ['freed']);
    cleaned.close();
  });

  test(
    'dispose settles start and retires an isolate whose spawn is pending',
    () async {
      final gate = Completer<void>();
      final worker = SpeechWorker((_) {});
      final started = worker.start((port) async {
        final isolate = await Isolate.spawn(_worker, port);
        await gate.future;
        return isolate;
      });
      await pumpEventQueue();
      final disposed = worker.dispose();
      await started.timeout(const Duration(seconds: 1));
      // Release the pending spawn result, not a new worker.
      gate.complete();
      await disposed.timeout(const Duration(seconds: 2));
    },
  );
}

void _observedWorker(List<SendPort> ports) {
  final commands = ReceivePort();
  ports[0].send(commands.sendPort);
  ports[1].send(commands.sendPort);
  commands.listen((message) {
    if (message is SpeechWorkerShutdown) {
      ports[1].send('freed');
      message.reply.send(true);
      commands.close();
    }
  });
}
