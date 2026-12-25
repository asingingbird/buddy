import 'dart:async';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// While one Translate card is dictated into, another card's microphone
/// listens into the card tapped at once: the first dictation is cancelled,
/// its final decode or upload with it, so its last words are lost; its card
/// keeps what it shows, and nothing of it lands later in either card. One
/// dictation at a time (owner, 2026-11-28, TR-49.6 A; 2026-11-29,
/// TR496-WAIT B).

final _en = AppLocalizationsEn();

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState(modelRef: 'p/m');
}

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

class _Llm implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Recognition the test drives. A session's Stop sends its last words a
/// moment later, as a recognizer finishing its decode does, then ends it;
/// [stops] counts Stops, [cancels] cancels.
class _Speech implements SpeechService {
  final sessions = <StreamController<SttEvent>>[];
  final finals = <String>[];
  var stops = 0;
  var cancels = 0;

  /// Holds the next availability check open while set.
  Completer<SpeechAvailability>? availability;

  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async =>
      availability?.future ?? const SpeechAvailability.available('test');

  @override
  Future<bool> requestMicPermission() async => true;

  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) {
    final events = StreamController<SttEvent>();
    final index = sessions.length;
    sessions.add(events);
    return SpeechInputSession(
      events: events.stream,
      stop: () async {
        stops++;
        await Future<void>.delayed(const Duration(milliseconds: 30));
        if (events.isClosed) return;
        events.add(SttFinal(finals[index]));
        await events.close();
      },
      cancel: () async => cancels++,
      pause: () async {},
      resume: () async {},
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late ProviderContainer container;
  late _Speech speech;

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    speech = _Speech()..finals.addAll(['heard in A', 'heard in B']);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        chatControllerProvider.overrideWith(_Chat.new),
        translateModelRefProvider.overrideWith(_Model.new),
        speechServiceProvider.overrideWithValue(speech),
        llmServiceProvider.overrideWithValue(_Llm()),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
        translateControllerProvider.overrideWith(
          () => _Seeded(
            const TranslateState(
              entries: [
                TranslationEntry(id: 'a', source: 'Where?', order: 10),
                TranslationEntry(id: 'b', source: 'Good morning', order: 11),
                TranslationEntry(id: 'blank'),
              ],
              imageEntries: [],
              target: TranslateLang.zh,
            ),
          ),
        ),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      container.dispose();
      await tester.runAsync(db.close);
    });
    await tester.pumpWidget(
      l10nProviderHost(container, const TranslateScreen()),
    );
    await settle(tester);
  }

  Finder inCard(String id, Finder f) => find.descendant(
    of: find.byKey(ValueKey(('translate.card', id))),
    matching: f,
  );
  Finder mic(String id) => inCard(id, findTooltip(_en.settingsVoiceVoiceInput));
  Finder stop(String id) => inCard(id, findTooltip(_en.actionStop));
  TranslateState st() => container.read(translateControllerProvider);
  String source(String id) => st().entries.firstWhere((e) => e.id == id).source;

  testWidgets("another card's microphone listens into the card tapped at "
      'once; the first keeps what it shows, its last words lost', (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(mic('a'));
    await settle(tester);
    expect(st().listeningEntryId, 'a');
    speech.sessions.last.add(const SttPartial('heard'));
    await settle(tester);
    expect(source('a'), 'heard');

    await tester.tap(mic('b'));
    // At once: no wait for A's final decode or upload.
    await tester.pump();
    expect(st().listening, isTrue);
    expect(st().listeningEntryId, 'b');
    expect(stop('b'), findsOneWidget, reason: 'B shows the Stop at once');
    expect(mic('a'), findsOneWidget);
    expect(speech.cancels, 1, reason: "A's final decode or upload cancelled");
    expect(speech.stops, 0, reason: 'A is not stopped: nothing to wait for');
    await settle(tester);
    expect(speech.sessions, hasLength(2));
    expect(source('a'), 'heard', reason: 'A keeps what it showed');
    expect(source('b'), 'Good morning', reason: 'kept until a word is heard');

    // B's Stop ends B, and nothing else listens.
    await tester.tap(stop('b'));
    await settle(tester);
    expect(source('b'), 'heard in B');
    expect(source('a'), 'heard');
    expect(st().listening, isFalse);
    expect(speech.sessions, hasLength(2));
  });

  testWidgets('no late result of the first dictation lands in either card', (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(mic('a'));
    await settle(tester);
    speech.sessions.last.add(const SttPartial('heard'));
    await settle(tester);
    await tester.tap(mic('b'));
    await settle(tester);

    // A's recognizer answers late, as a cancelled upload might.
    speech.sessions.first
      ..add(const SttPartial('heard in A, late'))
      ..add(const SttFinal('heard in A, final'))
      ..add(const SttStateChanged(SttListenState.done));
    await settle(tester);
    expect(source('a'), 'heard');
    expect(source('b'), 'Good morning');
    expect(st().listeningEntryId, 'b', reason: "A's end doesn't end B");

    // B's own words land in B alone.
    speech.sessions.last.add(const SttPartial('thank you'));
    await settle(tester);
    expect(source('b'), 'thank you');
    expect(source('a'), 'heard');
    await tester.tap(stop('b'));
    await settle(tester);
  });

  testWidgets("a card's own Stop still ends its dictation alone, its last "
      'words kept', (tester) async {
    await pump(tester);
    await tester.tap(mic('a'));
    await settle(tester);
    await tester.tap(stop('a'));
    await settle(tester);
    expect(source('a'), 'heard in A');
    expect(speech.stops, 1);
    expect(st().listening, isFalse);
    expect(speech.sessions, hasLength(1));
  });

  testWidgets("tapping another card's microphone while the first is still "
      'being prepared listens into the card tapped', (tester) async {
    await pump(tester);
    speech.finals
      ..clear()
      ..add('heard in B');
    speech.availability = Completer<SpeechAvailability>();
    await tester.tap(mic('a'));
    await tester.pump();
    expect(st().listeningEntryId, 'a');
    final held = speech.availability!;
    speech.availability = null;
    await tester.tap(mic('b'));
    await settle(tester);
    held.complete(const SpeechAvailability.available('test'));
    await settle(tester);
    expect(st().listeningEntryId, 'b');
    expect(speech.sessions, hasLength(1), reason: 'A never opened');
    await tester.tap(stop('b'));
    await settle(tester);
    expect(source('b'), 'heard in B');
    expect(source('a'), 'Where?');
  });
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}
