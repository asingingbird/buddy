import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// A call in a chosen language must always speak/listen in that language —
/// never detect it from the text content. (Auto-detect, the one choice that
/// detects, is covered in seventh_call_language_batch2_test.dart.)
///
/// This is verified at the seam that matters: every [SpeechService.speakCall]
/// / [SpeechService.speakCallStream] / [SpeechService.listen] call the
/// controller makes must carry the pinned `state.language` as its explicit
/// locale, so [SpeechService] never falls through to script-based detection
/// (which it only does when `localeId` is null/omitted).
void main() {
  late AppDatabase db;
  late _RecordingSpeech speech;
  late ProviderContainer c;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    speech = _RecordingSpeech(db);
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        audioSourceProvider.overrideWithValue(_SilentAudioSource()),
        speechServiceProvider.overrideWithValue(speech),
        callReplyModelRefProvider.overrideWith(_StubRef.new),
        callGrammarModelRefProvider.overrideWith(_StubGrammarRef.new),
      ],
    );
  });
  tearDown(() async {
    await speech.close();
    c.dispose();
    await db.close();
  });

  test('the greeting is spoken with the pinned language, in English', () async {
    await c.read(callProvider.notifier).start(language: 'en');
    await pumpEventQueue();

    expect(speech.speakCallLocales, isNotEmpty);
    expect(speech.speakCallLocales, everyElement('en'));
  });

  test('the greeting is spoken with the pinned language, in Chinese — never '
      'detected from the (English-language) canned greeting text', () async {
    await c.read(callProvider.notifier).start(language: 'zh');
    await pumpEventQueue();

    expect(speech.speakCallLocales, isNotEmpty);
    expect(
      speech.speakCallLocales,
      everyElement('zh'),
      reason:
          'every canned greeting string is English prose; if the locale '
          'were ever omitted, SpeechService would detect "en" from it '
          'instead of honoring the Chinese the learner selected',
    );
  });

  test('STT capture is pinned to the selected language, not auto', () async {
    await c.read(callProvider.notifier).start(language: 'zh');
    await pumpEventQueue();
    // The mic re-arms only after the greeting's TTS completes AND the
    // post-playback echo guard elapses (default 250ms).
    await Future<void>.delayed(const Duration(milliseconds: 300));

    expect(speech.listenLocales, isNotEmpty);
    expect(speech.listenLocales, everyElement('zh'));
  });

  test('picking a topic speaks its opener with the pinned language', () async {
    final ctl = c.read(callProvider.notifier);
    await ctl.start(language: 'zh');
    await pumpEventQueue();
    speech.speakCallLocales.clear();

    ctl.pickTopic(const CallTopic(label: 'x', opener: 'Hello there'));
    await pumpEventQueue();

    expect(speech.speakCallLocales, isNotEmpty);
    expect(
      speech.speakCallLocales,
      everyElement('zh'),
      reason:
          'the opener text is English prose picked from a topic label; '
          'without an explicit locale this would detect "en"',
    );
  });
}

/// A [SpeechService] that records every locale argument passed to
/// [speakCall]/[listen], so a test can assert none were ever omitted (which
/// would let [SpeechService] fall through to script-based detection).
class _RecordingSpeech extends SpeechService {
  _RecordingSpeech(AppDatabase db)
    : super(
        resolver: SpeechBackendResolver(
          settings: SettingsRepo(db),
          manager: SpeechModelManager(ProviderRepo(db)),
          providers: ProviderRepo(db),
          keys: _NoKeys(),
        ),
        settings: SettingsRepo(db),
        audioSource: _SilentAudioSource(),
      );

  final List<String?> speakCallLocales = [];
  final List<String?> listenLocales = [];

  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async => const SpeechAvailability.available('scripted');

  @override
  Future<SpeechAvailability> ttsAvailability({String language = 'en'}) async =>
      const SpeechAvailability.available('scripted');

  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) {
    listenLocales.add(localeId);
    return SpeechInputSession(
      events: const Stream.empty(),
      stop: () async {},
      cancel: () async {},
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
    speakCallLocales.add(localeId);
    return const Stream<TtsEvent>.empty();
  }

  @override
  Future<void> stopSpeaking() async {}

  Future<void> close() async {}
}

class _SilentAudioSource implements AudioSource {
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

class _StubRef extends CallReplyModelRefNotifier {
  @override
  String? build() => 'stub/model';
}

class _StubGrammarRef extends CallGrammarModelRefNotifier {
  @override
  String? build() => 'stub/model';
}

class _NoKeys implements SecureKeyStore {
  @override
  Future<void> write(String keyRef, String secret) async {}
  @override
  Future<String?> read(String keyRef) async => null;
  @override
  Future<void> delete(String keyRef) async {}
  @override
  Future<bool> has(String keyRef) async => false;
}
