import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../core/log.dart';
import '../../core/operation_owner.dart';
import '../../core/ort_support.dart';
import '../../data/repos/settings_repo.dart';
import '../../domain/llm/llm_enums.dart';
import '../../domain/speech/speech.dart';
import '../../features/call/call_voices.dart';
import 'audio_input_devices.dart';
import 'audio_source.dart';
import 'cloud/cloud_tts.dart';
import 'kokoro_languages.dart';
import 'speech_backend_resolver.dart';
import 'speech_input_session.dart';
import 'stt_backend.dart';
import 'tts_backend.dart';
import 'tts_script.dart';
import 'tts_segmenter.dart';

export 'speech_input_session.dart';

/// Facade over the voice backends (mirrors `SearchService`'s role). The UI talks
/// only to this: check [sttAvailability] / [ttsAvailability], then [listen] to
/// dictate or [speak] to read aloud.
///
/// Each use case's backend is built by [SpeechBackendResolver] for the selected
/// model: an installed on-device (sherpa-onnx) model or a cloud speech route.
/// There is no native STT/TTS fallback: with nothing usable it reports
/// unavailable with a remedy (`downloadModel`, `addCloudKey`, …). The heavy
/// backend and its model files are constructed lazily inside
/// [listen]/[speak], not up front.
///
/// Language selection: the STT locale pref and TTS language pref are persisted
/// in [SettingsRepo]; [speak] always detects the language from the text.
/// Holds the speech engines loaded: a call takes a hold while it is on, so
/// the on-device recognizer and voice never unload during it (owner,
/// 2026-11-25, SPEECH-50 line 3 A). It holds nothing to free, so a hold
/// given back after the service went is harmless.
class SpeechEngineHolds {
  int _count = 0;
  final _listeners = <void Function()>[];

  /// Whether anything holds the engines now.
  bool get held => _count > 0;

  /// Takes a hold; the function returned gives it back, once.
  void Function() hold() {
    if (_count++ == 0) _notify();
    var released = false;
    return () {
      if (released) return;
      released = true;
      if (--_count == 0) _notify();
    };
  }

  void addListener(void Function() listener) => _listeners.add(listener);
  void removeListener(void Function() listener) => _listeners.remove(listener);

  void _notify() {
    for (final listener in [..._listeners]) {
      listener();
    }
  }
}

class SpeechService {
  /// Lets the speaker/DAC tail decay before Call reopens the microphone.
  Duration get callPostPlaybackGuard => const Duration(milliseconds: 250);

  SpeechService({
    required SpeechBackendResolver resolver,
    required SettingsRepo settings,
    required AudioSource audioSource,
    Future<bool> Function()? hasInputDevice,
    SpeechEngineHolds? engineHolds,
    this.idleTimeout = const Duration(minutes: 3),
    // ignore: prefer_initializing_formals
  }) : _resolver = resolver,
       // ignore: prefer_initializing_formals
       _settings = settings,
       // ignore: prefer_initializing_formals
       _audioSource = audioSource,
       _hasInputDevice = hasInputDevice ?? hasAudioInputDevice,
       _holds = engineHolds ?? SpeechEngineHolds() {
    _holds.addListener(_holdsChanged);
  }

  /// How long the on-device recognizer and read-aloud voice (Kokoro) stay
  /// loaded after their last use: then they unload, as OCR's worker does
  /// (TR-17 A), never while a call holds them ([SpeechEngineHolds]). The
  /// next use loads them again, its capture kept meanwhile under the
  /// existing Warming up (owner, 2026-11-25, SPEECH-50 line 3 A): one
  /// dictation kept Qwen3 ASR 1.7B's 2.5 GB, or a phone's SenseVoice and
  /// Kokoro, loaded until Buddy quit.
  final Duration idleTimeout;
  final SpeechEngineHolds _holds;
  Timer? _idleTimer;

  /// Recognition sessions and speech streams running now.
  int _inUse = 0;
  bool _disposed = false;

  void _holdsChanged() => _holds.held ? _cancelIdle() : _armIdle();

  void _beginUse() {
    _inUse++;
    _cancelIdle();
  }

  void _endUse() {
    _inUse--;
    _armIdle();
  }

  void _cancelIdle() {
    _idleTimer?.cancel();
    _idleTimer = null;
  }

  /// Whether an engine is loaded: a recognizer a dictation used, or a voice.
  /// With none there is nothing to unload, so no count runs (a screen that
  /// holds and releases the engines without loading one leaves no timer).
  bool get _engineLoaded =>
      _activeStt != null ||
      _rescoreBackend != null ||
      _activeTts != null ||
      _cachedTts != null;

  /// Starts the idle count, while an engine is loaded and nothing uses or
  /// holds the engines.
  void _armIdle() {
    _cancelIdle();
    if (_disposed || _inUse > 0 || _holds.held || !_engineLoaded) return;
    _idleTimer = Timer(idleTimeout, () {
      _idleTimer = null;
      if (_inUse > 0 || _holds.held) return;
      unawaited(_unloadIdle());
    });
  }

  /// Unloads the on-device recognizer and the cached voice; the next
  /// dictation or read loads them again.
  Future<void> _unloadIdle() async {
    AppLog.log(
      'speech',
      'idle ${idleTimeout.inSeconds}s: unloading the speech engines',
    );
    unawaited(_rescoreSub?.cancel());
    _rescoreSub = null;
    _rescoreBackend = null;
    _activeStt = null;
    await _resolver.releaseStt();
    if (_inUse > 0) return;
    _disposeCachedTts();
    _activeTts = null;
  }

  /// Stops the idle count for good, when the service goes.
  void dispose() {
    _disposed = true;
    _cancelIdle();
    _holds.removeListener(_holdsChanged);
  }

  final SpeechBackendResolver _resolver;
  final SettingsRepo _settings;
  final AudioSource _audioSource;
  final Future<bool> Function() _hasInputDevice;

  /// The backend serving the current owned recognition session.
  SttBackend? _activeStt;
  _ListeningSession? _listeningSession;
  Future<void> _captureCleanup = Future<void>.value();
  TtsBackend? _activeTts;
  Object? _activeTtsOwner;
  String _chatTtsLanguage = 'en';
  final _speakingOwner = OperationOwner<void Function()>(
    cancel: (cancel) => cancel(),
  );

  /// Cached read-aloud backend + the config key it was built for. Reused across
  /// [speak] calls so the heavy synth isolate + model load happens ONCE instead
  /// of per click; rebuilt only when [SpeechBackendResolver.readAloudTts]'s key
  /// changes (model / voice / dir). The old backend is disposed on swap. Typed
  /// as [TtsBackend] so both Kokoro ([SherpaOnnxTts]) and Qwen3 backends cache.
  TtsBackend? _cachedTts;
  String? _cachedTtsKey;

  static const _kSttLocale = 'voice.stt.locale';
  static const _kTtsSpeed = 'voice.tts.speed';
  static const _kCallTtsSpeed = 'call.tts.speed';

  // -------- Availability --------

  /// Whether a microphone is connected. Every voice-input route — on-device
  /// and cloud — captures from it, so without one the remedy is to connect a
  /// microphone, whatever model is chosen.
  Future<bool> hasVoiceInputDevice() => _hasInputDevice();

  /// STT is available when a microphone is connected and a cloud model is
  /// selected+keyed, or a batch (dictation) model is installed. A missing
  /// microphone surfaces [SpeechRemedy.connectMicrophone]; a cloud selection
  /// missing its key [SpeechRemedy.addCloudKey]; otherwise the remedy is to
  /// download a model.
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async {
    if (!await _hasInputDevice()) {
      return const SpeechAvailability.unavailable(
        SpeechRemedy.connectMicrophone,
      );
    }
    final locale = language ?? await sttLocalePref();
    final cloud = await _resolver.effectiveSttCloudSelection(
      language: locale,
      live: live,
    );
    if (!await _audioSource.hasPermission()) {
      return const SpeechAvailability.unavailable(SpeechRemedy.grantPermission);
    }
    switch (cloud) {
      case CloudSelection.ready:
        return const SpeechAvailability.available('cloud');
      case CloudSelection.needsKey:
        return const SpeechAvailability.unavailable(SpeechRemedy.addCloudKey);
      case CloudSelection.none:
      case CloudSelection.misconfigured:
        break; // fall through to on-device
    }
    if (await _resolver.hasSttFor(locale)) {
      return const SpeechAvailability.available('sherpa');
    }
    // On-device is the only remaining option, so an unusable ORT is the real
    // reason — prompting a download the user cannot benefit from would lie.
    if (!OrtSupport.isAvailable) {
      return const SpeechAvailability.unavailable(SpeechRemedy.unsupported);
    }
    return const SpeechAvailability.unavailable(SpeechRemedy.downloadModel);
  }

  Future<SpeechAvailability> ttsAvailability({String language = 'en'}) async {
    final cloud = await _resolver.cloudSelection(
      SpeechBackendResolver.kReadAloudModel,
      ModelKind.tts,
    );
    switch (cloud) {
      case CloudSelection.ready:
        return const SpeechAvailability.available('cloud');
      case CloudSelection.needsKey:
        return const SpeechAvailability.unavailable(SpeechRemedy.addCloudKey);
      case CloudSelection.none:
      case CloudSelection.misconfigured:
        break;
    }
    if (!hasOnDeviceReadAloud(language)) {
      return const SpeechAvailability.unavailable(SpeechRemedy.useCloudVoice);
    }
    final modelId = await _resolver.effectiveReadAloudModelId(
      language: language,
    );
    AppLog.log(
      'tts',
      'availability resolved language=$language model=${modelId ?? 'none'} '
          'ort=${OrtSupport.isAvailable}',
    );
    if (modelId != null) {
      return const SpeechAvailability.available('on-device');
    }
    if (!OrtSupport.isAvailable) {
      return const SpeechAvailability.unavailable(SpeechRemedy.unsupported);
    }
    return const SpeechAvailability.unavailable(SpeechRemedy.downloadModel);
  }

  String detectReadAloudLanguage(String text) =>
      detectReadAloudTextLanguage(text, fallback: _chatTtsLanguage);

  /// Requests the microphone permission via the shared audio source (used by
  /// the sherpa/cloud PCM path). Returns true if granted.
  Future<bool> requestMicPermission() => _audioSource.requestPermission();

  // -------- Language options + prefs --------

  /// Dictation languages the user can pin. The empty-id entry is "Auto" (no
  /// pin → the engine auto-detects). The rest map to sherpa language codes and
  /// apply to both SenseVoice and Qwen3 (via per-stream setOption).
  ///
  /// Ids only: the pickers render each one through `sttLocaleLabel`, so the list
  /// carries no display text that could reach a screen untranslated.
  Future<List<SttLocale>> sttLocales() async => const [
    SttLocale(''),
    SttLocale('en'),
    SttLocale('zh'),
    SttLocale('yue'),
    SttLocale('ja'),
    SttLocale('ko'),
  ];

  Future<String?> sttLocalePref() async =>
      _emptyToNull(await _settings.getString(_kSttLocale));
  Future<void> setSttLocalePref(String? id) =>
      _settings.setString(_kSttLocale, id ?? '');

  /// The ids of installed TTS models (for the voice picker to know which
  /// engines/voices are available).
  Future<Set<String>> installedTtsIds() => _resolver.installedTtsIds();

  /// Whether any speech-recognition (STT) model is installed on this device.
  Future<bool> hasAnyStt() => _resolver.hasAnyStt();

  /// Whether any read-aloud (TTS) voice is installed on this device.
  Future<bool> hasAnyTts() => _resolver.hasAnyTts();

  /// Read-aloud speaking rate (0.5–2.0, 1.0 = normal). Default 1.0.
  Future<double> ttsSpeedPref() async {
    final raw = await _settings.getString(_kTtsSpeed);
    return double.tryParse(raw ?? '')?.clamp(0.5, 2.0) ?? 1.0;
  }

  Future<void> setTtsSpeedPref(double speed) =>
      _settings.setString(_kTtsSpeed, speed.toStringAsFixed(2));

  /// The on-device read-aloud voice (a Kokoro speaker id). A saved voice that
  /// is no longer offered, such as a removed British voice, is cleared and the
  /// default (Heart) is used.
  Future<int> ttsSpeakerPref() => _speakerPref('voice.tts.speaker.en');

  Future<void> setTtsSpeakerPref(int sid) =>
      _settings.setString('voice.tts.speaker.en', '$sid');

  /// Call's on-device voice, kept separately from read-aloud's.
  Future<int> callTtsSpeakerPref() => _speakerPref('call.tts.speaker.en');

  Future<void> setCallTtsSpeakerPref(int sid) =>
      _settings.setString('call.tts.speaker.en', '$sid');

  Future<int> _speakerPref(String key) async {
    final sid = int.tryParse(await _settings.getString(key) ?? '');
    if (sid != null && callVoiceBySid(sid) != null) return sid;
    if (sid != null) await _settings.remove(key);
    return kDefaultKokoroSpeaker;
  }

  Future<double> callTtsSpeedPref() async {
    final raw = await _settings.getString(_kCallTtsSpeed);
    return double.tryParse(raw ?? '')?.clamp(0.5, 2.0) ?? 1.0;
  }

  Future<void> setCallTtsSpeedPref(double speed) =>
      _settings.setString(_kCallTtsSpeed, speed.toStringAsFixed(2));

  Future<bool> callUsesCloudTts() async =>
      await _resolver.cloudSelection(
        SpeechBackendResolver.kReadAloudModel,
        ModelKind.tts,
      ) ==
      CloudSelection.ready;

  /// Whether a cloud read-aloud model is chosen, even one still waiting for its
  /// API key, rather than Kokoro, the on-device voice. A choice whose model or
  /// provider is gone counts as none, as read-aloud itself falls back.
  Future<bool> readAloudCloudChosen() async =>
      await _resolver.cloudSelection(
        SpeechBackendResolver.kReadAloudModel,
        ModelKind.tts,
        requireKey: false,
      ) ==
      CloudSelection.ready;

  /// Pre-builds and warms Call's voice. Like [warmUp], it never swaps the one
  /// cached voice while another screen's read is playing (SPEECH-36).
  Future<void> warmUpCall({String language = 'en'}) async {
    if (_speakingOwner.isActive) return;
    final backend = await _resolvedTts(
      language: language,
      callConfig: true,
      onlyIfIdle: true,
    );
    await backend?.warmUp();
    if (backend != null && _idleTimer == null) _armIdle();
  }

  /// The effective on-device model, sharing the runtime's language fallback and
  /// explicit Live override rather than displaying a stale raw preference.
  Future<String?> effectiveOnDeviceSttModelId({bool live = false}) async =>
      _resolver.effectiveOnDeviceSttModelId(
        language: await sttLocalePref(),
        live: live,
      );

  // -------- Actions --------

  /// Starts voice input, streaming partial + final transcripts. Emits
  /// [SttError] if no model is available (the UI should have gated on
  /// [sttAvailability] first).
  ///
  /// [live] selects WHICH configured model is used:
  ///  * false (default) — the Dictation model: batch/push-to-talk, best accuracy.
  ///  * true — the Live STT model, for continuous conversation where interim
  ///    results matter. An installed batch Live pick runs on-device; otherwise
  ///    the Dictation route remains the fallback.
  ///
  /// Dictation ([live] false: Chat's, Draw's and a Translate card's
  /// microphone) first ends a read-aloud in progress
  /// ([_stopReadForDictation]), and no read starts until its microphone
  /// closes ([_dictating]); Call's live listening never runs while Buddy
  /// speaks, by its own rule, and leaves any read alone.
  Stream<SttEvent> listen({String? localeId, bool live = false}) {
    final readStopped = live ? null : _stopReadForDictation();
    final previous = _listeningSession;
    if (previous != null) {
      previous.cancelled = true;
      unawaited(previous.audioSource.stop());
    }
    late final _ListeningSession session;
    session = _ListeningSession(
      _audioSource,
      () => identical(_listeningSession, session),
      live: live,
    );
    session.localeId = localeId;
    _listeningSession = session;
    final controller = StreamController<SttEvent>();
    session.controller = controller;
    session.audioSource.onLevel = (level) {
      if (!session.cancelled && !controller.isClosed) {
        controller.add(SttSoundLevel(level));
      }
    };
    controller.onCancel = () => _cancelSession(session);
    controller.onListen = () {
      // In use until it ends: the idle count starts after (SPEECH-50
      // line 3 A).
      _beginUse();
      unawaited(controller.done.whenComplete(_endUse));
      final cleanup = _captureCleanup = _captureCleanup.then((_) async {
        // The read's player stops before the microphone opens.
        if (readStopped != null) await _cleanupStep(() => readStopped);
        if (previous != null) {
          await _cleanupStep(previous.audioSource.stop);
          // Signal the backend before cancelling a relay suspended in connect.
          await _cleanupStep(() async => await previous.backend?.cancel());
          await _cleanupStep(() async => await previous.subscription?.cancel());
        }
        if (previous != null && !previous.controller.isClosed) {
          previous.controller.add(const SttStateChanged(SttListenState.done));
          unawaited(previous.controller.close());
        }
      });
      unawaited(_startListening(session, cleanup, localeId, live));
    };
    return SpeechInputSession(
      events: controller.stream,
      stop: () => _stopSession(session),
      cancel: () => _cancelSession(session),
      pause: () => _controlSession(session, _audioSource.pause),
      resume: () => _controlSession(session, _audioSource.resume),
      onSetLanguage: (locale) => _setSessionLanguage(session, locale),
    );
  }

  SpeechInputSession listenSession({String? localeId, bool live = false}) =>
      listen(localeId: localeId, live: live) as SpeechInputSession;

  Future<void> _controlSession(
    _ListeningSession session,
    Future<void> Function() action,
  ) async {
    if (session.cancelled || !identical(_listeningSession, session)) return;
    await action();
  }

  Future<void> _cleanupStep(Future<void> Function() action) async {
    try {
      await action().timeout(const Duration(milliseconds: 500));
    } catch (error, stack) {
      AppLog.error('stt', 'session cleanup failed or timed out', error, stack);
    }
  }

  Future<void> _startListening(
    _ListeningSession session,
    Future<void> cleanup,
    String? localeId,
    bool live,
  ) async {
    final controller = session.controller;
    try {
      await cleanup;
      if (session.cancelled || !identical(_listeningSession, session)) {
        if (!controller.isClosed) unawaited(controller.close());
        return;
      }
      // All shipped STT routes consume PCM. Capture before settings/model
      // resolution as well as model loading or cloud connection preparation.
      session.audioSource.capture();
      final locale = localeId ?? await sttLocalePref();
      final backend =
          (live
              ? await _resolver.liveStt(
                  allowOnDevice: supportsOnDeviceLiveStt(locale),
                )
              : null) ??
          (live
              ? await _resolver.liveFallbackStt(language: locale)
              : await _resolver.dictationStt(language: locale));
      if (session.cancelled || !identical(_listeningSession, session)) {
        if (!controller.isClosed) unawaited(controller.close());
        return;
      }
      if (backend == null) {
        unawaited(session.audioSource.stop());
        controller.add(
          const SttError('No voice-input model installed', permanent: true),
        );
        unawaited(controller.close());
        return;
      }
      session.backend = backend;
      _activeStt = backend;
      _bindRescore(backend);
      session.subscription = backend
          .listen(
            localeId: session.localeId ?? locale,
            audioSource: session.audioSource,
          )
          .listen(
            (event) {
              if (!session.cancelled && !controller.isClosed) {
                controller.add(event);
              }
            },
            onError: (Object error, StackTrace stack) {
              if (!session.cancelled && !controller.isClosed) {
                controller.addError(error, stack);
              }
            },
            onDone: () {
              unawaited(session.audioSource.stop());
              if (!controller.isClosed) unawaited(controller.close());
            },
          );
    } catch (error, stack) {
      unawaited(session.audioSource.stop());
      if (!session.cancelled && !controller.isClosed) {
        controller.addError(error, stack);
        unawaited(controller.close());
      }
    }
  }

  Future<void> _stopSession(_ListeningSession session) async {
    if (session.cancelled || !identical(_listeningSession, session)) return;
    final backend = session.backend;
    // Stop closes capture, but preparation still drains the buffered utterance
    // and finalizes it. Cancel is the separate discard operation.
    await session.audioSource.stop();
    if (backend != null &&
        !session.cancelled &&
        identical(_listeningSession, session)) {
      await backend.stop();
    }
  }

  /// Re-decoded transcripts, on their OWN stream.
  ///
  /// Deliberately not on [listen]'s stream: that one ends with the turn, and a
  /// rescore is requested exactly AT turn end — the caller has already dropped
  /// its subscription by the time the answer arrives, so the result was being
  /// thrown away. This channel outlives any single turn.
  Stream<SttRescored> get rescored => _rescored.stream;
  final _rescored = StreamController<SttRescored>.broadcast();

  /// Asks the active recognizer to re-decode a finished utterance in one pass.
  /// The result arrives on [rescored]. No-op when nothing is listening or the
  /// backend cannot batch-decode; returns false then, so the caller does not
  /// wait for an answer that will never come.
  bool rescore(Uint8List pcm16, int requestId) {
    final backend = _activeStt;
    if (backend == null) return false;
    _bindRescore(backend);
    return backend.rescore(pcm16, requestId);
  }

  StreamSubscription<SttRescored>? _rescoreSub;
  SttBackend? _rescoreBackend;
  void _bindRescore(SttBackend backend) {
    if (identical(_rescoreBackend, backend)) return;
    unawaited(_rescoreSub?.cancel());
    _rescoreBackend = backend;
    _rescoreSub = backend.rescoredStream.listen((event) {
      if (identical(_rescoreBackend, backend)) _rescored.add(event);
    });
  }

  Future<void> cancelListening() async {
    final session = _listeningSession;
    if (session == null) return;
    await _cancelSession(session);
  }

  Future<void> _cancelSession(_ListeningSession session) {
    session.cancelled = true;
    return session.cleanup ??= _closeSession(session);
  }

  Future<void> _closeSession(_ListeningSession session) async {
    await _cleanupStep(session.audioSource.stop);
    if (identical(_listeningSession, session)) {
      await _cleanupStep(() async => await session.backend?.cancel());
    }
    await _cleanupStep(() async => await session.subscription?.cancel());
    if (!session.controller.isClosed) unawaited(session.controller.close());
  }

  /// Persists the choice, then applies it only to the session that requested it.
  Future<void> _setSessionLanguage(
    _ListeningSession session,
    String? localeId,
  ) async {
    if (session.cancelled || !identical(_listeningSession, session)) return;
    session.localeId = localeId;
    await setSttLocalePref((localeId ?? '').isEmpty ? null : localeId);
    if (session.cancelled || !identical(_listeningSession, session)) return;
    session.backend?.setLanguage(_toSherpaLang(localeId));
  }

  /// Maps a locale id to a sherpa language code (mirror of the backend's map).
  static String _toSherpaLang(String? id) {
    final s = (id ?? '').trim().toLowerCase();
    if (s.isEmpty || s == 'auto') return '';
    if (s.startsWith('yue') || s.contains('hk')) return 'yue';
    if (s.startsWith('zh')) return 'zh';
    if (s.startsWith('en')) return 'en';
    if (s.startsWith('es')) return 'es';
    if (s.startsWith('fr')) return 'fr';
    if (s.startsWith('de')) return 'de';
    if (s.startsWith('hi')) return 'hi';
    if (s.startsWith('it')) return 'it';
    if (s.startsWith('ja')) return 'ja';
    if (s.startsWith('ko')) return 'ko';
    if (s.startsWith('pt')) return 'pt';
    return '';
  }

  /// Reads [text] aloud with the installed TTS voice. Emits [TtsError] if none
  /// An explicit locale wins; otherwise the content and Chat's fallback decide.
  /// Only Chat reads set [updateChatFallback]; other features pin their locale.
  ///
  /// Cancelling the subscription stops this utterance's engine, not a newer
  /// read's pending resolution or playback. Global Stop is [stopSpeaking].
  ///
  /// The resolved backend is CACHED: the first call spawns the synth isolate +
  /// loads the model (the multi-second gap); later calls reuse it, so read-aloud
  /// starts almost immediately. A config change (model/voice) rebuilds it.
  ///
  /// While a microphone's dictation is open ([_dictating]) the read ends at
  /// once instead, as its Stop ends it ([TtsCancelled]), its control back to
  /// Read: a Read tapped while dictating, or a Chat read whose voice check
  /// ends then, never plays into the microphone. Buddy never listens while
  /// it speaks, both ways (owner, 2026-12-01, BD-SPEECH-54 B).
  Stream<TtsEvent> speak(
    String text, {
    String? localeId,
    String? instruct,
    bool updateChatFallback = false,
  }) {
    if (_dictating) {
      AppLog.log('tts', 'read-aloud not started: dictation listens');
      return Stream.value(const TtsCancelled());
    }
    return _speak(
      text,
      localeId: localeId,
      instruct: instruct ?? _kReadAloudHint,
      updateChatFallback: updateChatFallback,
    );
  }

  /// Speaks one Call utterance. (Kokoro has no tone/instruction input; cloud
  /// voices that accept a style prompt get the conversational hint below.)
  Stream<TtsEvent> speakCall(
    String text, {
    String? localeId,
    String? instruct,
  }) => _speak(
    text,
    localeId: localeId,
    // A Call reply carries its own `[tone: ...]` directive from the model; use
    // it when present, else the generic conversational hint.
    instruct: _callHint(instruct),
    callConfig: true,
  );

  /// Delivery hint for READ-ALOUD: describes the task (narrating written
  /// content, possibly long-form) and deliberately does NOT prescribe a pitch,
  /// gender or accent — the chosen voice decides that. It exists because
  /// LLM-based voices (gpt-4o-mini-tts) re-interpret `voice` on every request
  /// and drift between segments; naming a consistent task anchors them.
  static const _kReadAloudHint =
      'You are reading written content aloud to a listener, one passage at a '
      'time. Keep your voice, pitch and accent identical across passages so it '
      'sounds like one continuous narration. Read at a natural, even pace.';

  /// Delivery hint for CALL: a spoken back-and-forth rather than narration.
  /// Any per-reply `[tone: ...]` directive from the model is appended so the
  /// model still decides the emotional read.
  static String _callHint(String? tone) {
    const base =
        'You are one side of a live spoken conversation. Keep your voice, pitch '
        'and accent identical across turns so you sound like the same person '
        'throughout. Speak naturally, as in casual conversation.';
    final t = tone?.trim();
    if (t == null || t.isEmpty) return base;
    return '$base Deliver this turn in this tone: $t.';
  }

  Stream<TtsEvent> _speak(
    String text, {
    String? localeId,
    String? instruct,
    bool callConfig = false,
    bool updateChatFallback = false,
  }) => _ownedSpeech(
    (isCancelled, onBackend) => _speakResolved(
      text,
      localeId: localeId,
      instruct: instruct,
      callConfig: callConfig,
      updateChatFallback: updateChatFallback,
      isCancelled: isCancelled,
      onBackend: onBackend,
    ),
  );

  Stream<TtsEvent> _ownedSpeech(
    Stream<TtsEvent> Function(
      bool Function() isCancelled,
      void Function(TtsBackend backend) onBackend,
    )
    start,
  ) {
    final ticket = _speakingOwner.begin();
    final controller = StreamController<TtsEvent>();
    StreamSubscription<TtsEvent>? subscription;
    var cancelled = false;
    var finished = false;
    TtsBackend? backend;
    _speakingOwner.attach(ticket, () {
      cancelled = true;
      finished = true;
      if (!controller.isClosed) {
        controller.add(const TtsCancelled());
        unawaited(controller.close());
      }
      unawaited(subscription?.cancel());
    });
    controller.onCancel = () async {
      cancelled = true;
      // Signal engine Stop first, but cancel its relay before joining Stop:
      // closing a backend stream can itself wait for that relay to retire.
      // Pending replacement resolution is untouched; a playing replacement
      // has already taken this engine's ownership and must not be stopped.
      final stopping = !finished && identical(_activeTtsOwner, controller)
          ? backend?.stop()
          : null;
      try {
        await subscription?.cancel();
        await stopping;
      } finally {
        _speakingOwner.release(ticket);
      }
    };
    controller.onListen = () {
      _beginUse();
      unawaited(controller.done.whenComplete(_endUse));
      subscription =
          start(() => cancelled || ticket.isStale, (selected) {
            backend = selected;
            _activeTtsOwner = controller;
          }).listen(
            (event) {
              if (!cancelled && !controller.isClosed) controller.add(event);
            },
            onError: (Object error, StackTrace stack) {
              if (!cancelled && ticket.isCurrent && !controller.isClosed) {
                controller.addError(error, stack);
              }
            },
            onDone: () {
              finished = true;
              _speakingOwner.release(ticket);
              if (!controller.isClosed) unawaited(controller.close());
            },
          );
    };
    return controller.stream;
  }

  Stream<TtsEvent> _speakResolved(
    String text, {
    String? localeId,
    String? instruct,
    required bool callConfig,
    required bool updateChatFallback,
    required bool Function() isCancelled,
    required void Function(TtsBackend backend) onBackend,
  }) async* {
    // On device, Kokoro reads English; a cloud voice reads every language.
    // Only scripts no backend can read are rejected.
    final script = dominantScript(segmentForSpeech(text).join(' '));
    final language =
        localeId?.split('-').first.toLowerCase() ??
        detectReadAloudLanguage(text);
    AppLog.log(
      'tts',
      'speak route language=$language script=${script.name} '
          'callConfig=$callConfig textLen=${text.length}',
    );
    final backend = await _resolvedTts(
      language: language,
      callConfig: callConfig,
    );
    if (isCancelled()) return;
    if (backend is! CloudTts &&
        (script == SpeechScript.hangul ||
            (script == SpeechScript.other &&
                !hasOnDeviceReadAloud(language)))) {
      yield TtsUnsupportedScript(script);
      return;
    }
    if (backend == null) {
      AppLog.log('tts', 'speak: no on-device voice for language=$language');
      yield TtsError(
        hasOnDeviceReadAloud(language)
            ? 'No English voice installed. Install Kokoro in Settings.'
            : 'No on-device voice reads "$language". Choose a cloud voice in '
                  'Settings → Voice & speech.',
      );
      return;
    }
    AppLog.log(
      'tts',
      'speak: backend=${backend.runtimeType} id=${backend.id} language=$language textLen=${text.length}',
    );
    _activeTts = backend;
    onBackend(backend);
    if (updateChatFallback) _chatTtsLanguage = language;
    final resolved = localeId ?? language;
    yield* backend.speak(text, localeId: resolved, instruct: instruct);
  }

  /// Speaks streamed Call text. (No tone/instruction input with Kokoro.)
  Stream<TtsEvent> speakCallStream(
    Stream<String> chunks, {
    String? languageHint,
    String? instruct,
  }) => _speakStream(
    chunks,
    languageHint: languageHint,
    instruct: _callHint(instruct),
    callConfig: true,
  );

  Stream<TtsEvent> _speakStream(
    Stream<String> chunks, {
    String? languageHint,
    String? instruct,
    bool callConfig = false,
  }) => _ownedSpeech(
    (isCancelled, onBackend) => _speakStreamResolved(
      chunks,
      languageHint: languageHint,
      instruct: instruct,
      callConfig: callConfig,
      isCancelled: isCancelled,
      onBackend: onBackend,
    ),
  );

  Stream<TtsEvent> _speakStreamResolved(
    Stream<String> chunks, {
    String? languageHint,
    String? instruct,
    required bool callConfig,
    required bool Function() isCancelled,
    required void Function(TtsBackend backend) onBackend,
  }) async* {
    final language = languageHint?.split('-').first.toLowerCase() ?? 'en';
    final backend = await _resolvedTts(
      language: language,
      callConfig: callConfig,
    );
    if (isCancelled()) return;
    if (backend == null) {
      yield const TtsError('No read-aloud voice installed');
      return;
    }
    _activeTts = backend;
    onBackend(backend);
    yield* backend.speakStream(
      chunks,
      localeId: languageHint,
      instruct: instruct,
    );
  }

  /// Pre-builds + warms the read-aloud backend (spawns the synth isolate and
  /// loads the model) so the FIRST [speak] click doesn't pay the ~330MB load.
  /// Safe to call repeatedly while idle. An owned read on any screen takes
  /// priority over speculative hover warm-up, including during resolution.
  /// Silently does nothing if no voice is installed.
  Future<void> warmUp() async {
    if (_speakingOwner.isActive) return;
    final backend = await _resolvedTts(onlyIfIdle: true);
    await backend?.warmUp();
    if (backend != null && _idleTimer == null) _armIdle();
  }

  /// Returns the cached read-aloud backend, rebuilding it only when the
  /// resolver's config key changes. On a Kokoro cache hit, refreshes the live
  /// speed/voice (per-request synth params — no model reload).
  Future<TtsBackend?> _resolvedTts({
    String language = 'en',
    bool callConfig = false,
    bool onlyIfIdle = false,
  }) async {
    final resolved = callConfig
        ? await _resolver.callTts(language: language)
        : await _resolver.readAloudTts(language: language);
    if (onlyIfIdle && _speakingOwner.isActive) {
      // Speech may have started while the hover's resolver was pending. Free
      // only its unused candidate, never the engine now owned by playback.
      final candidate = resolved?.backend;
      if (candidate != null && !identical(candidate, _cachedTts)) {
        _disposeBackend(candidate);
      }
      return null;
    }
    if (resolved == null) {
      // No voice installed now — drop any stale cached engine.
      _disposeCachedTts();
      return null;
    }
    final backend = resolved.backend;

    if (_cachedTtsKey == resolved.key && _cachedTts != null) {
      // Same engine identity: reuse the warm isolate. For Kokoro, refresh the
      // per-request voice/speed from the freshly-resolved backend; then free the
      // freshly-built (unused) one.
      final cached = _cachedTts!;
      cached.refreshFrom(backend);
      _disposeBackend(backend); // the freshly built (unused) one — free it
      return cached;
    }

    // Config changed (or first use): swap in the new backend, dispose the old.
    _disposeCachedTts();
    _cachedTts = backend;
    _cachedTtsKey = resolved.key;
    return backend;
  }

  void _disposeCachedTts() {
    final cached = _cachedTts;
    if (cached != null) {
      // A disposed voice can't be stopped; Stop and release must not reach it.
      if (identical(_activeTts, cached)) _activeTts = null;
      _disposeBackend(cached);
    }
    _cachedTts = null;
    _cachedTtsKey = null;
  }

  void _disposeBackend(TtsBackend backend) => backend.dispose();

  Future<void> stopSpeaking() {
    _speakingOwner.supersede();
    return _activeTts?.stop() ?? Future.value();
  }

  /// Ends a read-aloud in progress, on any screen, as dictation starts, as
  /// the read's own Stop does: its control goes back to Read at once, and
  /// the voice's player stops before capture opens. Buddy never listens
  /// while it speaks, Call's rule, so the microphone can't hear the read and
  /// type it into the box, and on Android the recorder's audio focus can't
  /// stall it (owner, 2026-11-30, SPEECH-54 A). Nothing happens when nothing
  /// reads; a voice that fails to stop is logged and dictation still starts.
  Future<void> _stopReadForDictation() async {
    if (!_speakingOwner.isActive) return;
    AppLog.log('tts', 'read-aloud stopped: dictation starts');
    try {
      await stopSpeaking();
    } catch (error, stack) {
      AppLog.error('tts', 'stop before dictation failed', error, stack);
    }
  }

  /// Whether Chat's, Draw's or a Translate card's microphone has a dictation
  /// open, from its tap until its microphone closes (Stop, a cancel, an
  /// error or its end), paused or not: resuming would hear a read started
  /// meanwhile. The words still being recognized after Stop hear nothing.
  /// Call's live listening doesn't count (owner, 2026-12-01, BD-SPEECH-54 B).
  bool get _dictating => switch (_listeningSession) {
    final session? => !session.live && !session.audioSource.stopped,
    null => false,
  };

  Future<void> releaseSpeechEngines() async {
    await cancelListening();
    await _rescoreSub?.cancel();
    _rescoreSub = null;
    _rescoreBackend = null;
    _activeStt = null;
    await _resolver.releaseStt();
    try {
      await stopSpeaking();
    } catch (error, stack) {
      // A voice that fails to stop must not keep its engine cached (REG-281).
      AppLog.error(
        'tts',
        'stop before releasing the voice failed',
        error,
        stack,
      );
    }
    _disposeCachedTts();
    _activeTts = null;
  }

  static String? _emptyToNull(String? s) => (s == null || s.isEmpty) ? null : s;
}

class _ListeningSession {
  _ListeningSession(
    AudioSource source,
    bool Function() isCurrent, {
    required this.live,
  }) {
    audioSource = _SessionAudioSource(source, () => cancelled, isCurrent);
  }

  /// Call's live listening, not a microphone's dictation.
  final bool live;
  late final _SessionAudioSource audioSource;
  bool cancelled = false;
  String? localeId;
  SttBackend? backend;
  StreamSubscription<SttEvent>? subscription;
  Future<void>? cleanup;
  late final StreamController<SttEvent> controller;
}

/// Stop can precede backend preparation; it must also precede delayed capture.
/// Meter levels arrive 15 times a second; the debug log keeps every 8th.
const _kLevelsPerLog = 8;

class _SessionAudioSource implements AudioSource {
  _SessionAudioSource(this.source, this.isCancelled, this.isCurrent);
  final AudioSource source;
  final bool Function() isCancelled;
  final bool Function() isCurrent;
  bool stopped = false;
  Future<void>? _stopFuture;
  void Function(double)? onLevel;

  @override
  Stream<Uint8List> start({int sampleRate = 16000}) async* {
    if (isCancelled()) return;
    capture(sampleRate: sampleRate);
    yield* _audio!.stream;
  }

  StreamController<Uint8List>? _audio;
  StreamSubscription<Uint8List>? _capture;

  /// A single-subscription controller queues every early PCM chunk in order
  /// until the recognizer subscribes. No sliding window drops the first words.
  void capture({int sampleRate = 16000}) {
    if (_audio != null) return;
    final audio = _audio = StreamController<Uint8List>();
    if (stopped || isCancelled()) {
      unawaited(audio.close());
      return;
    }
    var samplesSinceLevel = sampleRate ~/ 15;
    var levelsSinceLog = 0;
    var squared = 0.0;
    var sampleCount = 0;
    try {
      _capture = source
          .start(sampleRate: sampleRate)
          .listen(
            (chunk) {
              final data = ByteData.sublistView(chunk);
              for (var offset = 0; offset + 1 < chunk.length; offset += 2) {
                final sample = data.getInt16(offset, Endian.little) / 32768;
                squared += sample * sample;
                sampleCount++;
              }
              samplesSinceLevel += chunk.length ~/ 2;
              if (sampleCount > 0 && samplesSinceLevel >= sampleRate ~/ 15) {
                final level = math.sqrt(squared / sampleCount).clamp(0.0, 1.0);
                // Debug builds only (DC-011, DC-145): about every half
                // second, one number, never audio or text.
                if (levelsSinceLog++ % _kLevelsPerLog == 0) {
                  AppLog.logLazy(
                    'call',
                    () => 'meter-rms ${level.toStringAsFixed(4)}',
                  );
                }
                onLevel?.call(level);
                samplesSinceLevel = 0;
                squared = 0;
                sampleCount = 0;
              }
              audio.add(chunk);
            },
            onError: audio.addError,
            onDone: audio.close,
          );
    } catch (error, stack) {
      audio.addError(error, stack);
      unawaited(audio.close());
    }
  }

  @override
  Future<void> stop() {
    stopped = true;
    if (_stopFuture case final stopping?) return stopping;
    if (!isCurrent()) return Future<void>.value();
    return _stopFuture ??= _stopCapture();
  }

  Future<void> _stopCapture() async {
    try {
      await source.stop();
    } finally {
      await _capture?.cancel();
      if (_audio case final audio? when !audio.isClosed) {
        unawaited(audio.close());
      }
    }
  }

  @override
  Future<void> pause() => source.pause();
  @override
  Future<void> resume() => source.resume();
  @override
  Future<bool> hasPermission() => source.hasPermission();
  @override
  Future<bool> requestPermission() => source.requestPermission();
}

/// Whether Buddy's on-device streaming recognizer can serve [localeId].
///
/// The bundled Zipformer is English-only. Sending another Call language to it
/// produces English-shaped nonsense instead of allowing the multilingual batch
/// recognizer (or selected cloud dictation model) to handle the utterance.
bool supportsOnDeviceLiveStt(String? localeId) {
  final language = localeId?.split('-').first.toLowerCase();
  return language == null || language.isEmpty || language == 'en';
}
