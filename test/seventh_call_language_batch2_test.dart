import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/features/call/call_voices.dart';
import 'package:buddy/features/translate/translate_speech.dart';
import 'package:buddy/features/voice/voice_status_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/l10n/app_localizations_zh.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/cloud/adapters/deepgram_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/adapters/elevenlabs_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/adapters/openai_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_stt.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart';
import 'support/idle_call_speech.dart';
import 'support/l10n_host.dart';

/// Seventh-review owner decisions, batch 2 (2026-11-06):
/// - XC-33: every read-aloud failure is worded by the shared remedy presenter,
///   and Call's start raises the shared Kokoro English-only warning.
/// - REG-196.8 with the owner's note: Call's Language tab offers English alone
///   with on-device read-aloud, and Auto-detect plus popular languages with a
///   cloud read-aloud model; the Voice tab of a language Kokoro cannot read
///   says so instead of listing voices.
void main() {
  group('XC-33 one remedy presenter', () {
    test('Chat names a missing cloud API key, not the device', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          speechServiceProvider.overrideWithValue(
            _Unavailable(SpeechRemedy.addCloudKey),
          ),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      final l10n = container.read(appLocalizationsProvider);

      await container.read(voiceStatusProvider.notifier).read('m', 'Hello');

      expect(
        container.read(notificationServiceProvider).last.message,
        l10n.speechRemedyAddCloudKey(l10n.speechCapabilityReadAloud),
      );
    });

    testWidgets('Translate and OCR name a missing cloud API key', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          speechServiceProvider.overrideWithValue(
            _Unavailable(SpeechRemedy.addCloudKey),
          ),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => speakTranslateText(
                ref,
                'Hello',
                localeId: 'en',
                isCurrent: () => true,
                onUnavailable: () {},
                onDone: () {},
                onError: (_) {},
              ),
              child: const Text('Read'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Read'));
      await tester.pump();
      await tester.pump();
      final l10n = container.read(appLocalizationsProvider);

      expect(
        find.text(l10n.speechRemedyAddCloudKey(l10n.speechCapabilityReadAloud)),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 9));
    });

    test(
      'Call start with Kokoro on a Chinese call raises the shared '
      'English-only warning, its sentence also under the conversation',
      () async {
        final h = CallHarness();
        addTearDown(h.dispose);
        h.speech.readAvailability = const SpeechAvailability.unavailable(
          SpeechRemedy.useCloudVoice,
        );
        final l10n = h.container.read(appLocalizationsProvider);

        await h.ctl.start(language: 'zh');

        // The line under the conversation since CALL-52 line 2 A (owner,
        // 2026-11-24), which supersedes XC-33 A's "no inline duplicate" for
        // Call's start; the warning once a run (call_start_warnings_once_test).
        expect(
          h.state.error,
          l10n.voiceReadAloudEnglishOnly(l10n.settingsVoiceLanguageZh),
        );
        expect(h.state.phase, CallPhase.idle);
        expect(h.state.language, 'zh');
        final notice = h.container.read(notificationServiceProvider).single;
        expect(
          notice.message,
          l10n.voiceReadAloudEnglishOnly(l10n.settingsVoiceLanguageZh),
        );
        expect(notice.action, NotificationAction.voiceSettings);
      },
    );
  });

  group('REG-196.8 Call languages follow the read-aloud model', () {
    Future<(ProviderContainer, AppLocalizations)> pumpOptions(
      WidgetTester tester,
      IdleCallSpeech speech, {
      String? language,
      bool router = false,
    }) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          speechServiceProvider.overrideWithValue(speech),
        ],
      );
      addTearDown(container.dispose);
      if (language != null) {
        await tester.runAsync(
          () => container
              .read(settingsRepoProvider)
              .setString('call.language', language),
        );
      }
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      await tester.binding.setSurfaceSize(const Size(600, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        router
            ? UncontrolledProviderScope(
                container: container,
                child: l10nRouterHost(
                  GoRouter(
                    routes: [
                      GoRoute(
                        path: '/',
                        builder: (_, _) => const Scaffold(body: CallScreen()),
                      ),
                      GoRoute(
                        path: '/settings/voice',
                        builder: (_, _) => const Text('voice settings page'),
                      ),
                    ],
                  ),
                ),
              )
            : l10nProviderHost(container, const CallScreen(), scaffold: true),
      );
      // The idle call has read its saved language before Options opens.
      await settleIdleCall(tester, container);
      await tester.tap(find.text(l10n.chatOptions));
      await tester.runAsync(() => pumpEventQueue(times: 30));
      await tester.pumpAndSettle();
      return (container, l10n);
    }

    Finder languageRow(String label) =>
        find.descendant(of: find.byType(ListTile), matching: find.text(label));

    testWidgets('on-device read-aloud offers English alone', (tester) async {
      final (_, l10n) = await pumpOptions(tester, IdleCallSpeech());
      await tester.tap(find.text(l10n.callLanguage));
      await tester.pumpAndSettle();

      expect(languageRow(l10n.callLanguageEnglish), findsOneWidget);
      for (final id in kCallLanguages.where((id) => id != 'en')) {
        expect(
          languageRow(callLanguageLabel(l10n, id)),
          findsNothing,
          reason: id,
        );
      }
    });

    testWidgets('a cloud read-aloud model offers Auto-detect first, then '
        'every Call language', (tester) async {
      final (_, l10n) = await pumpOptions(
        tester,
        IdleCallSpeech()..cloudReadAloud = true,
      );
      await tester.tap(find.text(l10n.callLanguage));
      await tester.pumpAndSettle();

      final labels = [
        for (final id in kCallLanguages) callLanguageLabel(l10n, id),
      ];
      expect(labels.first, l10n.callLanguageAuto);
      expect(labels, containsAll(['Español', '日本語', '한국어', 'Deutsch']));
      final autoY = tester.getTopLeft(languageRow(l10n.callLanguageAuto)).dy;
      final englishY = tester
          .getTopLeft(languageRow(l10n.callLanguageEnglish))
          .dy;
      expect(autoY, lessThan(englishY));
      final list = find
          .descendant(
            of: find.byType(TabBarView),
            matching: find.byType(Scrollable),
          )
          .last;
      for (final label in labels) {
        await tester.scrollUntilVisible(
          languageRow(label),
          40,
          scrollable: list,
        );
        expect(languageRow(label), findsOneWidget, reason: label);
      }
    });

    testWidgets('a Chinese call with Kokoro shows the English-only remedy '
        'instead of voices, and its button opens Voice & speech', (
      tester,
    ) async {
      final (_, l10n) = await pumpOptions(
        tester,
        _KokoroOnly(),
        language: 'zh',
        router: true,
      );
      await tester.tap(find.text(l10n.callVoice));
      await tester.runAsync(() => pumpEventQueue(times: 10));
      await tester.pumpAndSettle();

      expect(
        find.text(l10n.voiceReadAloudEnglishOnly(l10n.settingsVoiceLanguageZh)),
        findsOneWidget,
      );
      expect(find.text(l10n.callVoiceGenderFemale), findsNothing);
      final button = find.widgetWithText(FilledButton, l10n.settingsVoice);
      expect(button, findsOneWidget);

      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.text('voice settings page'), findsOneWidget);
      expect(find.text(l10n.callVoice), findsNothing);
    });
  });

  group('Auto-detect and the new Call languages', () {
    test('a fixed language is named in the prompts; Auto-detect follows '
        'the learner', () {
      final spanish = CallController.conversationPrompt(
        'es',
        CallLevel.intermediate,
        withHints: true,
      );
      expect(spanish, contains('Reply ONLY in Spanish'));
      expect(spanish, isNot(contains('English')));

      final auto = CallController.conversationPrompt(
        kCallLanguageAuto,
        CallLevel.intermediate,
        withHints: true,
      );
      expect(auto, contains('language of their latest turn'));
      expect(auto, isNot(contains('Reply ONLY in English')));
      expect(auto, isNot(contains('words of English')));

      final hints = CallController.hintsPrompt(
        lang: kCallLanguageAuto,
        level: CallLevel.intermediate,
        lastAssistantTurn: 'Hola, ¿qué tal?',
      );
      expect(hints, isNot(contains('spoken English')));
      expect(hints, contains('Written in the language of the sentence below'));
    });

    test('a Spanish call greets in Spanish', () async {
      final h = CallHarness();
      addTearDown(h.dispose);

      await h.ctl.start(language: 'es');
      await pumpEventQueue();

      final opener = h.state.turns.firstWhere((t) => t.opener).text;
      expect(opener, anyOf(startsWith('Hola'), startsWith('¡')));
    });

    test('Auto-detect greets in the app language', () async {
      final h = CallHarness(l10n: AppLocalizationsZh());
      addTearDown(h.dispose);

      await h.ctl.start(language: kCallLanguageAuto);
      await pumpEventQueue();

      final opener = h.state.turns.firstWhere((t) => t.opener).text;
      expect(opener, matches(RegExp(r'[\u4e00-\u9fff]')));
      expect(h.state.language, kCallLanguageAuto);
    });

    // Choosing a cloud recognizer with a `lang:` tag saves that language as
    // the model's own. Auto-detect replaces it with each vendor's own request
    // to detect the language: none for OpenAI and ElevenLabs, which detect it
    // then, and `language=multi` on Deepgram's listen URI, since Deepgram
    // otherwise hears English (REG-210, owner 2026-11-08). A fixed Call
    // language replaces the saved one, and no language at all keeps it.
    for (final (vendor, auto) in [
      ('openai', null),
      ('elevenlabs', null),
      ('deepgram', 'multi'),
    ]) {
      test('Auto-detect sends $vendor recognition '
          '${auto == null ? 'no language' : 'language=$auto'}, even with the '
          "model's saved language", () async {
        for (final saved in ['en', 'zh']) {
          final config = CloudSpeechConfig(
            baseUrl: 'https://api.example.com',
            apiKey: 'secret',
            apiName: 'model',
            providerKind: ProviderKind.openai,
            language: saved,
          );
          expect(
            await _sentLanguage(vendor, config, kCallLanguageAuto),
            auto,
            reason: saved,
          );
          expect(await _sentLanguage(vendor, config, 'es'), 'es');
          expect(await _sentLanguage(vendor, config, null), saved);
          expect(config.language, saved);
        }
      });
    }

    // Dictation on Recognition language "Auto (detect)" sends no localeId,
    // and a model with no `lang:` tag saves no language: Deepgram then gets
    // its `multi` too instead of hearing English (CALL-32 line 6, owner
    // 2026-11-09, A). A saved language still wins over no localeId.
    for (final (vendor, auto) in [
      ('openai', null),
      ('elevenlabs', null),
      ('deepgram', 'multi'),
    ]) {
      test('with no language pinned anywhere, $vendor recognition sends '
          '${auto == null ? 'no language' : 'language=$auto'}', () async {
        for (final saved in [null, '']) {
          final config = CloudSpeechConfig(
            baseUrl: 'https://api.example.com',
            apiKey: 'secret',
            apiName: 'model',
            providerKind: ProviderKind.openai,
            language: saved,
          );
          expect(await _sentLanguage(vendor, config, null), auto);
          expect(await _sentLanguage(vendor, config, ''), auto);
          expect(await _sentLanguage(vendor, config, 'fr'), 'fr');
        }
      });
    }

    test('Auto-detect keeps the picked on-device recognizer', () {
      // SenseVoice detects among its languages, so Auto-detect does not force
      // the broad Qwen3 model the way a language outside SenseVoice does.
      expect(supportsSenseVoiceLanguage(kCallLanguageAuto), isTrue);
      expect(supportsSenseVoiceLanguage('es'), isFalse);
    });
  });
}

class _Unavailable extends Fake implements SpeechService {
  _Unavailable(this.remedy);
  final SpeechRemedy remedy;
  @override
  String detectReadAloudLanguage(String text) => 'en';
  @override
  Future<SpeechAvailability> ttsAvailability({String language = 'en'}) async =>
      SpeechAvailability.unavailable(remedy);
}

/// Read-aloud with Kokoro only: English has a voice, other languages don't.
class _KokoroOnly extends IdleCallSpeech {
  @override
  Future<SpeechAvailability> ttsAvailability({String language = 'en'}) async =>
      language == 'en'
      ? const SpeechAvailability.available('on-device')
      : const SpeechAvailability.unavailable(SpeechRemedy.useCloudVoice);
}

/// The language [vendor]'s real request builder sends for one recognition
/// through [CloudStt], or null when the request names none.
Future<String?> _sentLanguage(
  String vendor,
  CloudSpeechConfig config,
  String? localeId,
) async {
  final fields = <String, String>{};
  Uri? socket;
  final dio = Dio()
    ..interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          fields.addEntries((request.data as FormData).fields);
          handler.resolve(
            Response(
              requestOptions: request,
              statusCode: 200,
              data: <String, dynamic>{'text': 'hello'},
            ),
          );
        },
      ),
    );
  final CloudSttAdapter adapter = switch (vendor) {
    'openai' => OpenAiSpeechAdapter(dio: dio),
    'elevenlabs' => ElevenLabsSpeechAdapter(dio: dio),
    _ => DeepgramSpeechAdapter(
      dio: dio,
      connect: (uri, _) async {
        socket = uri;
        throw StateError('no socket in tests');
      },
    ),
  };
  final audio = _Audio();
  final done = CloudStt(
    adapter: adapter,
    config: config,
    backendId: 'cloud',
  ).listen(localeId: localeId, audioSource: audio).toList();
  await pumpEventQueue();
  audio.pcm.add(_speech());
  await audio.pcm.close();
  await done.timeout(const Duration(seconds: 2));
  dio.close();
  if (vendor == 'deepgram') {
    expect(socket, isNotNull, reason: 'Deepgram opens its listen socket');
    return socket!.queryParameters['language'];
  }
  expect(fields, isNotEmpty, reason: '$vendor uploads the speech');
  return fields[vendor == 'openai' ? 'language' : 'language_code'];
}

/// A second of loud 16 kHz PCM16, which the upload chunker counts as speech.
Uint8List _speech() {
  final data = ByteData(16000 * 2);
  for (var i = 0; i < 16000; i++) {
    data.setInt16(i * 2, i.isEven ? 8000 : -8000, Endian.little);
  }
  return data.buffer.asUint8List();
}

class _Audio extends AudioSource {
  final pcm = StreamController<Uint8List>();
  @override
  Stream<Uint8List> start({int sampleRate = 16000}) => pcm.stream;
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
