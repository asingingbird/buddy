import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/services/speech/cloud/adapters/deepgram_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/tts_segmenter.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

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
  Future<void> get ready => Future.value();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A Deepgram listen socket that, like the real one (NET-0001), closes with
/// 1011 once 10 s pass with neither audio nor KeepAlive.
class _Deepgram {
  _Deepgram() {
    channel = _Channel(_toApp.stream, _Sink(_received));
    _idle();
  }
  final _toApp = StreamController<dynamic>();
  late final _Channel channel;
  int keepAlives = 0;
  final audio = <int>[];
  bool closeStream = false;
  Timer? _idleClose;

  void _idle() {
    _idleClose?.cancel();
    _idleClose = Timer(const Duration(seconds: 10), () => close(1011));
  }

  void _received(Object? message) {
    if (message is List<int>) {
      audio.addAll(message);
    } else if (message is String) {
      final type = (jsonDecode(message) as Map)['type'];
      if (type == 'KeepAlive') keepAlives++;
      if (type == 'CloseStream') closeStream = true;
    }
    _idle();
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

  void close(int code) {
    _idleClose?.cancel();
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

void main() {
  test('SPEECH-38.3 words joined by _ are read apart in every script', () {
    expect(sanitizeForSpeech('имя_файла'), 'имя файла');
    expect(sanitizeForSpeech('имя_файла_тест'), 'имя файла тест');
    expect(sanitizeForSpeech('όνομα_αρχείου_νέο'), 'όνομα αρχείου νέο');
    expect(sanitizeForSpeech('café_crème'), 'café crème');
    // As before: English identifiers, and bold in every script.
    expect(sanitizeForSpeech('snake_case_names'), 'snake case names');
    expect(sanitizeForSpeech('**жирный**текст'), 'жирныйтекст');
    expect(sanitizeForSpeech('这是**重点**内容'), '这是重点内容');
  });

  test('REG-291 line 10 bold that ends inside a word, or wraps code or a '
      'link, is read without its marks', () {
    expect(sanitizeForSpeech('**bold**text'), 'boldtext');
    expect(sanitizeForSpeech('The **API**s are ready.'), 'The APIs are ready.');
    expect(segmentForSpeech('The **apple**s are ripe.', language: 'en'), [
      'The apples are ripe.',
    ]);
    expect(sanitizeForSpeech('Run **`npm install`** first.'), 'Run first.');
    expect(sanitizeForSpeech('**Run `npm install`** first.'), 'Run first.');
    expect(sanitizeForSpeech('See **https://example.com** now.'), 'See now.');
    // As before: no pair opens inside a word, and a * inside a word stays.
    // Markdown leaves "**Note:**text" as text; its lone marks are dropped,
    // as a footnote's star is (owner, 2026-11-18, SPEECH-41.3 A). A URL or
    // code still takes its trailing marks the way it did.
    expect(sanitizeForSpeech('a*b*c'), 'a*b*c');
    expect(sanitizeForSpeech('2*x + 3*y'), '2*x + 3*y');
    expect(sanitizeForSpeech('**Note:**text'), 'Note: text');
    expect(sanitizeForSpeech('Note* applies.'), 'Note applies.');
    expect(sanitizeForSpeech('https://x.com* and more'), 'and more');
    expect(sanitizeForSpeech('Then run `x`.'), 'Then run.');
  });

  test('SPEECH-40 a paused Deepgram dictation stays open: KeepAlive while '
      'no audio flows, none after Stop', () {
    fakeAsync((async) {
      final server = _Deepgram();
      final adapter = DeepgramSpeechAdapter(
        connect: (_, _) async => server.channel,
      );
      final pcm = StreamController<Uint8List>();
      // (Under fake time the stream's last event, done, is not observed:
      // subscription cancels complete outside the fake zone.)
      final events = <SttEvent>[];
      adapter.transcribe(pcm.stream, _config).listen(events.add);
      async.flushMicrotasks();
      pcm.add(Uint8List(3200));
      async.flushMicrotasks();
      server.result('I would like', isFinal: false);
      // Paused: no audio for 30 s.
      async.elapse(const Duration(seconds: 30));
      expect(events.whereType<SttFinal>(), isEmpty);
      expect(server.channel.closeCode, isNull);
      expect(server.keepAlives, greaterThanOrEqualTo(5));
      // Audio again: no KeepAlive while it flows.
      final before = server.keepAlives;
      for (var i = 0; i < 20; i++) {
        pcm.add(Uint8List(3200));
        async.elapse(const Duration(milliseconds: 500));
      }
      expect(server.keepAlives, before);
      // Stop: CloseStream, Deepgram's final, its close; no KeepAlive since.
      unawaited(pcm.close());
      async.flushMicrotasks();
      expect(server.closeStream, isTrue);
      server.result('I would like to book a table.', isFinal: true);
      server.close(1000);
      async.elapse(const Duration(seconds: 10));
      expect(server.keepAlives, before);
      expect(
        events.whereType<SttFinal>().single.text,
        'I would like to book a table.',
      );
    });
  });

  test('SPEECH-40 a stream Deepgram closes itself keeps the words still on '
      'screen', () {
    fakeAsync((async) {
      final server = _Deepgram();
      final adapter = DeepgramSpeechAdapter(
        connect: (_, _) async => server.channel,
      );
      final pcm = StreamController<Uint8List>();
      final events = <SttEvent>[];
      adapter.transcribe(pcm.stream, _config).listen(events.add);
      async.flushMicrotasks();
      pcm.add(Uint8List(3200));
      async.flushMicrotasks();
      server.result('I would like', isFinal: true);
      server.result('to book a table', isFinal: false);
      async.flushMicrotasks();
      expect(
        events.whereType<SttPartial>().last.text,
        'I would like to book a table',
      );
      // A quota or server error closes the stream with no final for them.
      server.close(1011);
      async.flushMicrotasks();
      expect(
        events.whereType<SttFinal>().single.text,
        'I would like to book a table',
      );
      unawaited(pcm.close());
      async.flushMicrotasks();
    });
  });
}
