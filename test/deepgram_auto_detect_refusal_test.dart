import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_voices.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/features/voice/mic_button.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/cloud/adapters/deepgram_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_stt.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'r2_d_call_support.dart';
import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// An older Deepgram model (`base`, `enhanced-general`) has no multilingual
/// mode, so it refuses the listen socket with HTTP 400 when Auto-detect asks
/// for `language=multi`. Call, Translate's voice input and dictation then say
/// that the model can't detect the language, in place of "Something went
/// wrong." (REG-234 line 4, owner 2026-11-09); any other refusal, such as a
/// fixed language the model lacks, keeps the generic line, and so does any
/// other failure whose text happens to contain "400" (REG-237 line 11).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (language, autoDetect) in [
    (kCallLanguageAuto, true),
    ('es', false),
  ]) {
    test('a Call in ${autoDetect ? 'Auto-detect' : 'Spanish'} refused by an '
        'older Deepgram model shows '
        '${autoDetect ? 'that it cannot detect the language' : 'the generic '
                  'line'}', () async {
      final h = CallHarness();
      addTearDown(h.dispose);
      await h.ctl.start(language: language);
      await pumpEventQueue();
      for (final event in await _refusedListen(localeId: language).toList()) {
        h.speech.events.add(event);
      }
      await pumpEventQueue();
      final l10n = h.container.read(appLocalizationsProvider);
      final line = autoDetect
          ? l10n.voiceAutoDetectUnsupported
          : l10n.errorGeneral;
      expect(h.state.error, line);
      expect(h.state.phase, CallPhase.idle);
      expect(
        h.container
            .read(notificationServiceProvider)
            .map((notice) => notice.message),
        contains(line),
      );
    });
  }

  // Only the handshake's status tells the refusal: dart:io's text also holds
  // the listen address with its port, or a refused connection's local port,
  // so a failure whose text merely contains "400" keeps the generic line.
  for (final (what, baseUrl, failure) in [
    ('a wrong key (401)', 'http://127.0.0.1:8400', _upgradeRefused(401)),
    ('a wrong path (404)', 'https://relay400.example', _upgradeRefused(404)),
    (
      'a refused connection from local port 40012',
      'https://api.deepgram.com',
      (Uri _) => SocketException(
        'Connection refused',
        osError: const OSError('Connection refused', 111),
        address: InternetAddress.loopbackIPv4,
        port: 40012,
      ),
    ),
  ]) {
    test('an Auto-detect Call failing with $what on $baseUrl shows the '
        'generic line', () async {
      final h = CallHarness();
      addTearDown(h.dispose);
      await h.ctl.start(language: kCallLanguageAuto);
      await pumpEventQueue();
      final events = await _refusedListen(
        localeId: kCallLanguageAuto,
        baseUrl: baseUrl,
        failure: failure,
      ).toList();
      for (final event in events) {
        h.speech.events.add(event);
      }
      await pumpEventQueue();
      expect(
        h.state.error,
        h.container.read(appLocalizationsProvider).errorGeneral,
      );
      // The failure's text does hold "400", and the diagnostic keeps it.
      expect(
        events.whereType<SttError>().single.message,
        allOf(startsWith('Cloud STT failed: '), contains('400')),
      );
    });
  }

  for (final (source, autoDetect) in [
    (TranslateLang.auto, true),
    (TranslateLang.fr, false),
  ]) {
    test('Translate voice input from ${source.name} refused by an older '
        'Deepgram model shows '
        '${autoDetect ? 'that it cannot detect the language' : 'the generic '
                  'line'}', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final speech = _DeepgramSpeech();
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          translateModelRefProvider.overrideWith(_Model.new),
          llmServiceProvider.overrideWithValue(_NoLlm()),
          speechServiceProvider.overrideWithValue(speech),
          ocrReadinessProvider.overrideWithValue(
            const AsyncData(ModelReadinessState.checking()),
          ),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      final controller = container.read(translateControllerProvider.notifier);
      await pumpEventQueue();
      controller.setSource(source);
      await controller.startDictation('initial');
      await pumpEventQueue();
      final l10n = container.read(appLocalizationsProvider);
      expect(speech.localeIds, [autoDetect ? 'auto' : 'fr']);
      expect(
        container.read(notificationServiceProvider).last.message,
        autoDetect ? l10n.voiceAutoDetectUnsupported : l10n.errorGeneral,
      );
      expect(container.read(translateControllerProvider).listening, isFalse);
    });
  }

  // Dictation passes no language: Recognition language "Auto (detect)" with
  // no language saved on the model asks Deepgram for `multi`, while a model
  // saved with `lang:zh` asks for Chinese.
  for (final (saved, autoDetect) in [(null, true), ('zh', false)]) {
    testWidgets('dictation ${autoDetect ? 'on Auto (detect)' : 'in Chinese'} '
        'refused by an older Deepgram model shows '
        '${autoDetect ? 'that it cannot detect the language' : 'the generic '
                  'line'}', (tester) async {
      final speech = _DeepgramSpeech(savedLanguage: saved);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final scope = ProviderContainer(
        overrides: [
          speechServiceProvider.overrideWithValue(speech),
          appDatabaseProvider.overrideWithValue(db),
        ],
      );
      final text = TextEditingController();
      addTearDown(scope.dispose);
      addTearDown(text.dispose);
      await tester.pumpWidget(
        l10nProviderHost(
          scope,
          MicButton(controller: text, enabled: true),
          scaffold: true,
        ),
      );
      final l10n = scope.read(appLocalizationsProvider);
      await tester.tap(findTooltip(l10n.settingsVoiceVoiceInput));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final line = l10n.voiceInputError(
        autoDetect ? l10n.voiceAutoDetectUnsupported : l10n.errorGeneral,
      );
      expect(speech.localeIds, [null]);
      expect(scope.read(notificationServiceProvider).last.message, line);
      // The toast says the whole line: the notice has no short text (owner,
      // 2026-11-14, owner requests item 2); the centre keeps the line.
      expect(find.text(line), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}

/// One recognition through the real [CloudStt] and Deepgram adapter for the
/// model `base`, whose listen socket fails with [failure] of the listen
/// address (by default Deepgram's HTTP 400, as the upgrade fails for `multi`
/// on an older model or for a language a model lacks). [savedLanguage] is the
/// model's own `lang:` tag.
Stream<SttEvent> _refusedListen({
  String? localeId,
  String? savedLanguage,
  String baseUrl = 'https://api.deepgram.com',
  Object Function(Uri listen)? failure,
}) => CloudStt(
  adapter: DeepgramSpeechAdapter(
    connect: (uri, _) async => throw WebSocketChannelException.from(
      (failure ?? _upgradeRefused(400))(uri),
    ),
  ),
  config: CloudSpeechConfig(
    baseUrl: baseUrl,
    apiKey: 'key',
    apiName: 'base',
    language: savedLanguage,
  ),
  backendId: 'cloud',
).listen(localeId: localeId, audioSource: _Audio());

/// dart:io's failed upgrade: the listen address in the text, the handshake's
/// status in [WebSocketException.httpStatusCode] (also appended to the text).
Object Function(Uri listen) _upgradeRefused(int status) => (uri) {
  final address = uri.replace(scheme: uri.isScheme('wss') ? 'https' : 'http');
  return WebSocketException(
    "Connection to '$address#' was not upgraded to websocket",
    status,
  );
};

/// Voice input on a Deepgram model whose listen socket is refused.
class _DeepgramSpeech implements SpeechService {
  _DeepgramSpeech({this.savedLanguage});
  final String? savedLanguage;

  /// The language each session asked for, in order.
  final localeIds = <String?>[];

  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async => const SpeechAvailability.available('cloud');

  @override
  Future<bool> requestMicPermission() async => true;

  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) {
    localeIds.add(localeId);
    return SpeechInputSession(
      events: _refusedListen(localeId: localeId, savedLanguage: savedLanguage),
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
  Future<List<SttLocale>> sttLocales() async => const [];

  @override
  Future<String?> sttLocalePref() async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Model extends TranslateModelRefNotifier {
  @override
  String? build() => 'p/m';
}

class _NoLlm implements LlmService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A microphone that stays open; the refused socket ends the recognition.
class _Audio extends AudioSource {
  final _pcm = StreamController<Uint8List>();
  @override
  Stream<Uint8List> start({int sampleRate = 16000}) => _pcm.stream;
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
