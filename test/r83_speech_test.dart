import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/features/voice/mic_button.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/cloud/adapters/deepgram_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_stt.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/services/speech/tts_segmenter.dart';
import 'package:buddy/ui/widgets/app_markdown.dart' show markdownSearchText;
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'r2_d_call_support.dart';
import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// What the app sends Deepgram, as a server sees it.
class _Sink implements WebSocketSink {
  _Sink(this.onMessage);
  final void Function(Object? message) onMessage;
  final _done = Completer<void>();
  @override
  void add(Object? data) => onMessage(data);
  @override
  Future<void> close([int? closeCode, String? closeReason]) async {
    if (!_done.isCompleted) _done.complete();
  }

  @override
  Future<void> get done => _done.future;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Channel implements WebSocketChannel {
  _Channel(this.stream, this.sink);
  @override
  final Stream<dynamic> stream;
  @override
  final WebSocketSink sink;
  @override
  int? closeCode;
  @override
  String? closeReason;
  @override
  Future<void> get ready => Future.value();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A Deepgram listen socket the test drives: its results, and its close.
class _Deepgram {
  _Deepgram() {
    channel = _Channel(_toApp.stream, _Sink(_received));
  }
  final _toApp = StreamController<dynamic>();
  late final _Channel channel;
  bool closeStream = false;

  void _received(Object? message) {
    if (message is String &&
        (jsonDecode(message) as Map)['type'] == 'CloseStream') {
      closeStream = true;
    }
  }

  void result(String text, {required bool isFinal}) => _toApp.add(
    jsonEncode({
      'type': 'Results',
      'is_final': isFinal,
      'channel': {
        'alternatives': [
          {'transcript': text},
        ],
      },
    }),
  );

  /// Words heard so far: one window final, the next still interim.
  void hear() {
    result('I would like', isFinal: true);
    result('to book a table', isFinal: false);
  }

  void close(int code) {
    if (_toApp.isClosed) return;
    channel.closeCode = code;
    unawaited(_toApp.close());
  }
}

const _config = CloudSpeechConfig(
  baseUrl: '',
  apiKey: 'key',
  apiName: 'nova-3',
);

const _heard = 'I would like to book a table';

/// A microphone that stays open until the test closes it.
class _Mic extends AudioSource {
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

/// Voice input through the real [CloudStt] and Deepgram adapter, on [server].
class _DeepgramSpeech implements SpeechService {
  _DeepgramSpeech(this.server);
  final _Deepgram server;
  final mic = _Mic();

  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async => const SpeechAvailability.available('cloud');

  @override
  Future<bool> requestMicPermission() async => true;

  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) =>
      SpeechInputSession(
        events: CloudStt(
          adapter: DeepgramSpeechAdapter(
            connect: (_, _) async => server.channel,
          ),
          config: _config,
          backendId: 'cloud',
        ).listen(localeId: localeId, audioSource: mic),
        stop: () async {},
        cancel: () async {},
        pause: () async {},
        resume: () async {},
        onSetLanguage: (_) async {},
      );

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

/// [path]'s text with its line breaks folded, so a phrase is found however
/// the file wraps it.
String _prose(String path) =>
    File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');

/// [text] as words: one space between them, none before punctuation.
String _words(String text) => text
    .replaceAll(RegExp(r'\s+'), ' ')
    .replaceAll(RegExp(r' ([.,;:!?])'), r'$1')
    .trim();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SPEECH-41.1 A read-aloud skips formulas', () {
    test('what Chat draws as a formula is left out; money is read', () {
      for (final (text, spoken) in [
        (r'The area is $\pi r^2$ for a circle.', 'The area is for a circle.'),
        (r'Solve $x^2 + 2x + 1 = 0$ first.', 'Solve first.'),
        (r'Einstein wrote $$E = mc^2$$ in 1905.', 'Einstein wrote in 1905.'),
        (r'So **$a^2 + b^2$** holds.', 'So holds.'),
        (r'Price: $5 and $10 total.', r'Price: $5 and $10 total.'),
        (
          r'It went from $1.5B to $2 billion.',
          r'It went from $1.5B to $2 billion.',
        ),
      ]) {
        expect(sanitizeForSpeech(text), spoken, reason: text);
        // The words Chat draws as text are the words read.
        expect(
          _words(markdownSearchText(text).runs.join(' ')),
          _words(spoken),
          reason: text,
        );
      }
      expect(segmentForSpeech(r'$$E = mc^2$$'), isEmpty);
      expect(
        segmentForSpeech(
          'Einstein wrote:\n\n\$\$\nE = mc^2\n\$\$\n\nIt is famous.',
          language: 'en',
        ),
        ['Einstein wrote:', 'It is famous.'],
      );
      // A backslash before a "$" is read as Chat reads it: escaping it, or
      // closing the formula when nothing later does.
      for (final (text, spoken) in [
        (r'Then $a\$ b$ ends.', 'Then ends.'),
        (r'Pay $a\$ now.', 'Pay now.'),
        (r'Use $x\\$ here.', 'Use here.'),
        (r'See $x\\$ y$ too.', r'See y$ too.'),
      ]) {
        expect(sanitizeForSpeech(text), spoken, reason: text);
        expect(
          _words(markdownSearchText(text).runs.join(' ')),
          _words(spoken),
          reason: text,
        );
      }
      // Two dollar signs alone are drawn as text, as before.
      expect(
        sanitizeForSpeech(r'The restaurant is $$$.'),
        r'The restaurant is $$$.',
      );
    });

    test('a "\$" escaped with a backslash is text, as Chat shows it', () {
      // Chat shows each escape as its character alone, and it is read so,
      // with no backslash (SPEECH-45 line 1).
      for (final (text, spoken) in [
        (
          r'Use \$HOME and \$PATH in your shell.',
          r'Use $HOME and $PATH in your shell.',
        ),
        (r'The set \$S\$ is empty.', r'The set $S$ is empty.'),
        (r'Use \$x$ here.', r'Use $x$ here.'),
        // After an escaped backslash, a "$" opens a formula again.
        (r'Use \\$x$ here.', r'Use \ here.'),
      ]) {
        expect(sanitizeForSpeech(text), spoken, reason: text);
        expect(
          _words(markdownSearchText(text).runs.join(' ')),
          _words(spoken),
          reason: text,
        );
      }
    });
  });

  test('SPEECH-41.1 a "\$" with no formula after it reads at once, however '
      'many backslashes follow', () {
    // Chat's pattern tries every way to split each "\\" here: 12 s.
    final text =
        r'Set $env:Path to ' + List.filled(8, r'C:\\Tools\\bin;').join();
    final clock = Stopwatch()..start();
    // Each escaped backslash read as one, as Chat shows it (SPEECH-45.1).
    final shown = text.replaceAll(r'\\', r'\');
    expect(sanitizeForSpeech(text), shown);
    expect(clock.elapsed, lessThan(const Duration(seconds: 2)));
    expect(_words(markdownSearchText(text).runs.join(' ')), _words(shown));
  });

  group('SPEECH-41.2 A "times" for all four products', () {
    test('a * before a signed number, an amount or a bracket, and a × '
        'between digits', () {
      for (final (text, english, other) in [
        (
          'Then 5 * -2 is -10.',
          'Then 5 times -2 is -10.',
          'Then 5 × -2 is -10.',
        ),
        (
          r'It is 3 * $4.50 each.',
          r'It is 3 times $4.50 each.',
          r'It is 3 × $4.50 each.',
        ),
        (
          'Work out 2 * (3 + 4) first.',
          'Work out 2 times (3 + 4) first.',
          'Work out 2 × (3 + 4) first.',
        ),
        ('A 2×4 board.', 'A 2 times 4 board.', 'A 2 × 4 board.'),
        ('5*-2', '5 times -2', '5 × -2'),
        (r'3*$4.50', r'3 times $4.50', r'3 × $4.50'),
        ('2*(3+4)', '2 times (3+4)', '2 × (3+4)'),
        // As before: digits, and a spaced ×.
        ('12 * 4', '12 times 4', '12 × 4'),
        ('A 2 × 4 board.', 'A 2 times 4 board.', 'A 2 × 4 board.'),
      ]) {
        expect(segmentForSpeech(text, language: 'en'), [english], reason: text);
        expect(segmentForSpeech(text, language: 'zh'), [other], reason: text);
      }
    });

    test('a footnote star stuck to its number is no product', () {
      expect(
        segmentForSpeech(r'Free over $50* (excludes tax).', language: 'en'),
        [r'Free over $50 (excludes tax).'],
      );
    });
  });

  group('SPEECH-41.3 A lone marks are dropped', () {
    test('a * or _ no pair took is not sent to the voice', () {
      for (final (text, spoken) in [
        ('Note* applies.', 'Note applies.'),
        (r'$5* per month.', r'$5 per month.'),
        ('a * b', 'a b'),
        (
          'A stray * mark and unfinished **bold',
          'A stray mark and unfinished bold',
        ),
        ('unmatched _ at end_', 'unmatched at end'),
        ('*Note applies', 'Note applies'),
        ('**Note:**text', 'Note: text'),
      ]) {
        expect(sanitizeForSpeech(text), spoken, reason: text);
      }
    });

    test('a * inside a word stays as it was', () {
      for (final text in ['a*b', 'a*b*c', '2*x + 3*y', 'имя*файла', 'a**b']) {
        expect(sanitizeForSpeech(text), text, reason: text);
      }
    });

    test('the docs say which marks are read', () {
      final design = _prose('DESIGN.md');
      expect(
        design,
        contains(
          'a * or _ that no pair took is dropped unless it is inside a '
          'word, where a * stays as before ("a*b", "2*x")',
        ),
      );
      expect(
        design,
        contains(
          'a * between numbers (any spacing), or before a signed number, '
          'an amount or a bracket when spaced on both sides or on neither, '
          'and a × between digits',
        ),
      );
      expect(
        _prose('docs/ARCHITECTURE.md'),
        contains(
          'then drops a * or _ that no pair took, except inside a word, '
          'where a * stays',
        ),
      );
      for (final page in ['on-device', 'settings/voice']) {
        expect(
          _prose('website/content/en/$page.md'),
          contains('a `*` inside a word, as in `a*b`, stays'),
          reason: page,
        );
        expect(
          _prose('website/content/zh/$page.md'),
          contains('但单词内部的 `*`（如 `a*b`）保留'),
          reason: page,
        );
      }
    });

    // Control: the marks the owner's earlier answers read stay read.
    test('a * between digits and a _ inside a word are still read', () {
      expect(segmentForSpeech('12 * 4', language: 'en'), ['12 times 4']);
      expect(
        sanitizeForSpeech('file_name and snake_case'),
        'file name and snake case',
      );
      expect(sanitizeForSpeech('**bold** and _italic_'), 'bold and italic');
    });
  });

  group('SPEECH-40 A a Deepgram dictation the service ends by itself', () {
    test('reports the voice-input error and keeps the words heard', () async {
      final server = _Deepgram();
      final adapter = DeepgramSpeechAdapter(
        connect: (_, _) async => server.channel,
      );
      final pcm = StreamController<Uint8List>();
      final events = <SttEvent>[];
      final done = adapter
          .transcribe(pcm.stream, _config)
          .listen(events.add)
          .asFuture<void>();
      await pumpEventQueue();
      pcm.add(Uint8List(3200));
      server.hear();
      await pumpEventQueue();
      // A quota running out, a server error: Deepgram closes the stream.
      server.close(1011);
      await done;
      final error = events.whereType<SttError>().single;
      expect(error.permanent, isFalse, reason: 'Call sends the turn as it is');
      expect(
        error.cause,
        isA<LlmError>().having((e) => e.kind, 'kind', LlmErrorKind.network),
      );
      for (final (locale, line) in [
        ('en', 'Voice input error: Network error. Check your connection.'),
        ('zh', '语音输入出错：网络错误，请检查网络连接。'),
      ]) {
        final l10n = lookupAppLocalizations(Locale(locale));
        expect(
          l10n.voiceInputError(
            describeError(l10n, error.cause, context: ErrorContext.tool),
          ),
          line,
        );
      }
      expect(events.whereType<SttFinal>().single.text, _heard);
      unawaited(pcm.close());
    });

    // Control: Stop ends it as before, with no error.
    test('a dictation Buddy stops reports nothing', () async {
      final server = _Deepgram();
      final adapter = DeepgramSpeechAdapter(
        connect: (_, _) async => server.channel,
      );
      final pcm = StreamController<Uint8List>();
      final events = <SttEvent>[];
      final done = adapter
          .transcribe(pcm.stream, _config)
          .listen(events.add)
          .asFuture<void>();
      await pumpEventQueue();
      pcm.add(Uint8List(3200));
      server.hear();
      await pumpEventQueue();
      await pcm.close();
      await pumpEventQueue();
      expect(server.closeStream, isTrue);
      server.result('to book a table.', isFinal: true);
      server.close(1000);
      await done;
      expect(events.whereType<SttError>(), isEmpty);
      expect(
        events.whereType<SttFinal>().single.text,
        'I would like to book a table.',
      );
    });

    for (final locale in [const Locale('en'), const Locale('zh')]) {
      testWidgets('dictation shows the error toast and keeps the words in '
          'the box, ${locale.languageCode}', (tester) async {
        final server = _Deepgram();
        final speech = _DeepgramSpeech(server);
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final l10n = lookupAppLocalizations(locale);
        final scope = ProviderContainer(
          overrides: [
            speechServiceProvider.overrideWithValue(speech),
            appDatabaseProvider.overrideWithValue(db),
            appLocalizationsProvider.overrideWithValue(l10n),
          ],
        );
        addTearDown(scope.dispose);
        final text = TextEditingController();
        addTearDown(text.dispose);
        await tester.pumpWidget(
          l10nProviderHost(
            scope,
            Column(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextField(controller: text),
                MicButton(controller: text, enabled: true),
              ],
            ),
            locale: locale,
            scaffold: true,
          ),
        );
        await tester.tap(findTooltip(l10n.settingsVoiceVoiceInput));
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        server.hear();
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        server.close(1011);
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        final line = l10n.voiceInputError(l10n.errorNetwork);
        expect(scope.read(notificationServiceProvider).map((n) => n.message), [
          line,
        ]);
        expect(find.text(line), findsOneWidget);
        expect(text.text, _heard);
        // The dictation has ended: the microphone is back. (The stream's own
        // cancels complete outside fake time.)
        await tester.runAsync(pumpEventQueue);
        await tester.pump();
        expect(findTooltip(l10n.settingsVoiceVoiceInput), findsOneWidget);
        expect(findTooltip(l10n.voicePause), findsNothing);
        expect(text.text, _heard);
        // Let the toast's timers run out before the test ends.
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 30));
        unawaited(speech.mic.pcm.close());
      });
    }

    test('Translate keeps the words in its box and shows its usual voice '
        'error', () async {
      final server = _Deepgram();
      final speech = _DeepgramSpeech(server);
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          speechServiceProvider.overrideWithValue(speech),
          translateModelRefProvider.overrideWith(_Model.new),
          ocrReadinessProvider.overrideWithValue(
            const AsyncData(ModelReadinessState.checking()),
          ),
        ],
      );
      addTearDown(() async {
        container.dispose();
        unawaited(speech.mic.pcm.close());
        await db.close();
      });
      final controller = container.read(translateControllerProvider.notifier);
      await pumpEventQueue();
      controller.setSource(TranslateLang.en);
      await controller.startDictation('initial');
      await pumpEventQueue();
      server.hear();
      await pumpEventQueue();
      server.close(1011);
      await pumpEventQueue();
      final l10n = container.read(appLocalizationsProvider);
      expect(container.read(translateControllerProvider).listening, isFalse);
      expect(
        container.read(translateControllerProvider).entries.first.source,
        _heard,
      );
      expect(
        container.read(notificationServiceProvider).map((n) => n.message),
        [l10n.errorNetwork],
      );
    });

    // Control: in Call the turn is sent as it is, with no error.
    test('Call sends the turn as it is', () async {
      final server = _Deepgram();
      final heard = <SttEvent>[];
      final done = CloudStt(
        adapter: DeepgramSpeechAdapter(connect: (_, _) async => server.channel),
        config: _config,
        backendId: 'cloud',
      ).listen(audioSource: _Mic()).listen(heard.add).asFuture<void>();
      await pumpEventQueue();
      server.hear();
      await pumpEventQueue();
      server.close(1011);
      await done;

      final h = CallHarness();
      addTearDown(h.dispose);
      await h.ctl.start();
      await pumpEventQueue();
      for (final event in heard) {
        h.speech.events.add(event);
      }
      await pumpEventQueue();
      expect(
        h.state.turns.where((t) => t.role == Role.user).single.text,
        _heard,
      );
      expect(h.state.error, isNull);
      expect(h.state.active, isTrue);
    });
  });
}
