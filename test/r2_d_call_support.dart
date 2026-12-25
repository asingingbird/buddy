import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/kokoro_languages.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

class CallHarness {
  CallHarness({
    SettingsRepo Function(AppDatabase)? settingsFactory,
    CallRepo Function(AppDatabase)? callRepoFactory,
    AppLocalizations? l10n,
    List<Override> overrides = const [],
  }) {
    speech = TestSpeech(db);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        if (l10n != null) appLocalizationsProvider.overrideWithValue(l10n),
        settingsRepoProvider.overrideWithValue(
          settingsFactory?.call(db) ?? SettingsRepo(db),
        ),
        callRepoProvider.overrideWithValue(
          callRepoFactory?.call(db) ?? CallRepo(db),
        ),
        audioSourceProvider.overrideWithValue(TestAudio()),
        speechServiceProvider.overrideWithValue(speech),
        llmServiceProvider.overrideWithValue(llm),
        callReplyModelRefProvider.overrideWith(ReplyRef.new),
        callGrammarModelRefProvider.overrideWith(GrammarRef.new),
        ...overrides,
      ],
    );
  }
  final db = AppDatabase(NativeDatabase.memory());
  final llm = TestLlm();
  late final TestSpeech speech;
  late final ProviderContainer container;
  CallController get ctl => container.read(callProvider.notifier);
  CallState get state => container.read(callProvider);

  Future<void> save(String id) => container
      .read(callRepoProvider)
      .saveSession(
        sessionId: id,
        language: 'en',
        turns: [CallTurn(id: '$id-user', role: Role.user, text: '$id words')],
      );
  Future<void> dispose() async {
    if (llm.titleGate?.isCompleted == false) llm.titleGate!.complete();
    if (llm.grammarGate?.isCompleted == false) llm.grammarGate!.complete();
    if (llm.topicGate?.isCompleted == false) llm.topicGate!.complete();
    if (llm.hintGate?.isCompleted == false) llm.hintGate!.complete();
    if (speech.liveAvailabilityGate?.isCompleted == false) {
      speech.liveAvailabilityGate!.complete();
    }
    if (speech.readAvailabilityGate?.isCompleted == false) {
      speech.readAvailabilityGate!.complete();
    }
    await ctl.stop();
    await pumpEventQueue();
    container.dispose();
    await speech.events.close();
    await db.close();
  }
}

class TestLlm implements LlmService {
  int titleRequests = 0;
  bool noTitle = false;
  bool failTitle = false;
  final titleTurns = <ChatTurnRequest>[];
  int grammarRequests = 0;
  bool failGrammar = false;
  bool failReply = false;
  Object? replyException;
  String reply = 'A useful reply.';
  LlmError? grammarError;
  Completer<void>? titleGate;
  Completer<void>? grammarGate;
  Completer<void>? topicGate;
  Completer<void>? hintGate;
  final calls = <({ChatTurnRequest request, LlmCancelToken? cancel})>[];
  Stream<LlmStreamEvent>? heldReply;
  final titleEntered = Completer<void>();
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    calls.add((request: request, cancel: cancel));
    final prompt = request.messages
        .expand((message) => message.parts)
        .whereType<TextPart>()
        .map((part) => part.text)
        .join('\n');
    if (prompt.contains('has gone quiet')) await hintGate?.future;
    if (prompt.contains('TOPIC:')) await topicGate?.future;
    if (request.modelRef == 'test/grammar') {
      grammarRequests++;
      await grammarGate?.future;
      final error = grammarError;
      if (error != null) {
        yield StreamError(error);
        return;
      }
      yield TextDelta(failGrammar ? 'unparseable' : 'GRAMMAR: 100\nOK');
    } else if (request.maxOutputTokens == 128) {
      titleRequests++;
      titleTurns.add(request);
      if (failTitle) {
        yield const StreamError(LlmError(LlmErrorKind.unknown, 'Title failed'));
        return;
      }
      if (!titleEntered.isCompleted) titleEntered.complete();
      await titleGate?.future;
      yield TextDelta(noTitle ? 'NONE' : 'Weekend cooking');
    } else if (replyException != null) {
      throw replyException!;
    } else if (failReply) {
      yield const StreamError(
        LlmError(LlmErrorKind.unknown, 'reply unavailable'),
      );
      return;
    } else if (heldReply != null &&
        request.messages.any((message) => message.role == Role.system)) {
      yield* heldReply!;
      return;
    } else {
      yield TextDelta(reply);
    }
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class TestSpeech extends SpeechService {
  TestSpeech(AppDatabase db)
    : super(
        resolver: SpeechBackendResolver(
          settings: SettingsRepo(db),
          manager: SpeechModelManager(ProviderRepo(db)),
          providers: ProviderRepo(db),
          keys: TestKeys(),
        ),
        settings: SettingsRepo(db),
        audioSource: TestAudio(),
      );
  final events = StreamController<SttEvent>.broadcast();
  int listens = 0;
  int spoken = 0;
  Completer<void>? stopGate;
  Completer<void>? liveAvailabilityGate;
  Completer<void>? readAvailabilityGate;
  Stream<TtsEvent>? heldSpeech;
  int cancelledInputs = 0;
  int globalSpeechStops = 0;
  String? ttsError;

  /// When set, every Call utterance meets a sentence in this script: it
  /// reports [TtsUnsupportedScript] once and plays the rest, as Kokoro does.
  SpeechScript? skippedScript;

  /// When set, a streamed reply's read ends with this event, as a voice
  /// whose read left sentences out ends with `TtsCompleted(skipped: n)`.
  TtsEvent? replyEnding;

  /// What [ttsAvailability] answers once [readAvailabilityGate] opens.
  SpeechAvailability readAvailability = const SpeechAvailability.available(
    'test',
  );

  /// When set, [ttsAvailability] answers as Kokoro alone does: English reads
  /// on the device, and every other language needs a cloud voice.
  bool kokoroOnly = false;

  /// What [sttAvailability] answers once [liveAvailabilityGate] opens.
  SpeechAvailability inputAvailability = const SpeechAvailability.available(
    'test',
  );

  /// The locale each [speakCall] was given, in order.
  final spokenLocales = <String?>[];
  @override
  Duration get callPostPlaybackGuard => Duration.zero;
  @override
  Future<void> warmUpCall({String language = 'en'}) async {}
  @override
  Future<bool> hasVoiceInputDevice() async => true;
  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async {
    if (live) await liveAvailabilityGate?.future;
    return inputAvailability;
  }

  @override
  Future<SpeechAvailability> ttsAvailability({String language = 'en'}) async {
    await readAvailabilityGate?.future;
    if (!kokoroOnly) return readAvailability;
    return hasOnDeviceReadAloud(language)
        ? const SpeechAvailability.available('on-device')
        : const SpeechAvailability.unavailable(SpeechRemedy.useCloudVoice);
  }

  /// Whether the read-aloud model is a cloud one; null reads the real settings.
  bool? cloudTtsOverride;
  @override
  Future<bool> callUsesCloudTts() async =>
      cloudTtsOverride ?? await super.callUsesCloudTts();
  @override
  Future<bool> readAloudCloudChosen() async =>
      cloudTtsOverride ?? await super.readAloudCloudChosen();
  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) {
    listens++;
    return SpeechInputSession(
      events: events.stream,
      stop: () async {
        await stopGate?.future;
      },
      cancel: () async {
        cancelledInputs++;
      },
      pause: () async {},
      resume: () async {},
    );
  }

  @override
  Stream<TtsEvent> speakCall(
    String text, {
    String? localeId,
    String? instruct,
  }) {
    spoken++;
    spokenLocales.add(localeId);
    if (heldSpeech != null) return heldSpeech!;
    final skipped = skippedScript;
    if (skipped != null) return Stream.value(TtsUnsupportedScript(skipped));
    return ttsError == null
        ? const Stream.empty()
        : Stream.value(TtsError(ttsError!));
  }

  @override
  Stream<TtsEvent> speakCallStream(
    Stream<String> sentences, {
    String? languageHint,
    String? instruct,
  }) {
    final events = StreamController<TtsEvent>();
    final skipped = skippedScript;
    var reported = false;
    final input = sentences.listen(
      (_) {
        if (skipped == null || reported) return;
        reported = true;
        events.add(TtsUnsupportedScript(skipped));
      },
      onDone: () {
        if (replyEnding case final ending?) events.add(ending);
        events.close();
      },
    );
    // Cancellation must release the sentence subscription immediately, not
    // await an async generator's pending drain while teardown is still running.
    events.onCancel = input.cancel;
    return events.stream;
  }

  @override
  Future<void> stopSpeaking() async {
    globalSpeechStops++;
  }
}

class TestAudio implements AudioSource {
  @override
  Stream<Uint8List> start({int sampleRate = 16000}) => const Stream.empty();
  @override
  Future<void> stop() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> resume() async {}
  @override
  Future<bool> hasPermission() async => true;
  @override
  Future<bool> requestPermission() async => true;
}

class TestKeys implements SecureKeyStore {
  @override
  Future<void> write(String keyRef, String secret) async {}
  @override
  Future<String?> read(String keyRef) async => null;
  @override
  Future<void> delete(String keyRef) async {}
  @override
  Future<bool> has(String keyRef) async => false;
}

class ReplyRef extends CallReplyModelRefNotifier {
  @override
  String? build() => 'test/reply';
}

class GrammarRef extends CallGrammarModelRefNotifier {
  @override
  String? build() => 'test/grammar';
}
