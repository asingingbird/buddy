import 'dart:async';
import 'dart:convert';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Model extends TranslateModelRefNotifier {
  @override
  String? build() => 'p/m';
}

class _Seeded extends TranslateController {
  _Seeded(this.seed);
  final TranslateState seed;
  @override
  TranslateState build() {
    super.build();
    return seed;
  }
}

/// Recognition the test drives: [events] is the session's stream; Stop
/// sends the final transcript [onStop] gives, then ends the session.
class _Speech implements SpeechService {
  final events = StreamController<SttEvent>();
  String onStop = '';

  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async => const SpeechAvailability.available('test');

  @override
  Future<bool> requestMicPermission() async => true;

  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) =>
      SpeechInputSession(
        events: events.stream,
        stop: () async {
          events.add(SttFinal(onStop));
          await events.close();
        },
        cancel: () async {},
        pause: () async {},
        resume: () async {},
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Llm implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    yield const TextDelta('早上好');
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The owner's TR-46 A (2026-11-27): tapping a Translate card's
/// microphone emptied the card at once, before a word was heard, so a
/// dictation that heard nothing (Stop before a word, silence, a recognizer
/// error) lost the card's text: a typed card was removed, a history card
/// kept its translation under an empty source, saved so. The card now
/// keeps its text until the first word is heard, which replaces it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late ProviderContainer container;
  late _Speech speech;
  late TranslateController controller;

  const history = TranslationEntry(
    id: 'a',
    source: 'Where is the station?',
    translation: '车站在哪里？',
    translationLanguage: TranslateLang.zh,
    order: 10,
  );
  const typed = TranslationEntry(id: 'b', source: 'Good morning', order: 11);

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    speech = _Speech();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        speechServiceProvider.overrideWithValue(speech),
        llmServiceProvider.overrideWithValue(_Llm()),
        translateModelRefProvider.overrideWith(_Model.new),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.checking()),
        ),
        translateControllerProvider.overrideWith(
          () => _Seeded(
            const TranslateState(
              entries: [
                history,
                typed,
                TranslationEntry(id: 'blank'),
              ],
              imageEntries: [],
              target: TranslateLang.zh,
            ),
          ),
        ),
      ],
    );
    controller = container.read(translateControllerProvider.notifier);
    await pumpEventQueue();
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  List<TranslationEntry> entries() =>
      container.read(translateControllerProvider).entries;
  TranslationEntry? card(String id) =>
      entries().where((e) => e.id == id).firstOrNull;

  test('a translated card keeps its text while listening, and after a Stop '
      'with nothing heard, in the saved history too', () async {
    await controller.startDictation('a');
    await pumpEventQueue();
    expect(container.read(translateControllerProvider).listening, isTrue);
    expect(card('a')!.source, history.source);
    // Silence the recognizer reports as an empty partial.
    speech.events.add(const SttPartial('  '));
    await pumpEventQueue();
    expect(card('a')!.source, history.source);
    await controller.stopDictation();
    await pumpEventQueue();
    expect(container.read(translateControllerProvider).listening, isFalse);
    expect(card('a')!.source, history.source);
    expect(card('a')!.translation, history.translation);
    // Any later save writes it: here, another card translated.
    await controller.translate('b');
    await pumpEventQueue();
    final saved =
        (jsonDecode(
                  (await container
                      .read(settingsRepoProvider)
                      .getString('translate.history'))!,
                )
                as List)
            .cast<Map<String, dynamic>>();
    expect(saved.firstWhere((row) => row['id'] == 'a')['src'], history.source);
  });

  test(
    'a typed card keeps its text when recognition fails before a word',
    () async {
      await controller.startDictation('b');
      await pumpEventQueue();
      speech.events.add(const SttError('Network error'));
      await pumpEventQueue();
      expect(container.read(translateControllerProvider).listening, isFalse);
      expect(card('b')?.source, typed.source);
      expect(card('b')?.order, typed.order);
    },
  );

  test(
    'the first word heard replaces the text, and later words follow it',
    () async {
      await controller.startDictation('b');
      await pumpEventQueue();
      speech.events.add(const SttPartial('Good'));
      await pumpEventQueue();
      expect(card('b')!.source, 'Good');
      speech.onStop = 'Good evening';
      await controller.stopDictation();
      await pumpEventQueue();
      expect(card('b')!.source, 'Good evening');
    },
  );

  test(
    'the blank card dictated into stays blank when nothing is heard',
    () async {
      await controller.startDictation('blank');
      await pumpEventQueue();
      await controller.stopDictation();
      await pumpEventQueue();
      expect(card('blank'), isNotNull);
      expect(isBlankCard(card('blank')!), isTrue);
      expect(entries().where(isBlankCard), hasLength(1));
    },
  );
}
