import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/services/speech/cloud/adapters/deepgram_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web_socket_channel/io.dart';

void main() {
  test(
    'dictation accumulates final windows across speech_final pauses',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final socket = Completer<WebSocket>();
      server.listen((request) async {
        socket.complete(await WebSocketTransformer.upgrade(request));
      });
      final pcm = StreamController<Uint8List>();
      final adapter = DeepgramSpeechAdapter(
        connect: (_, _) async {
          final channel = IOWebSocketChannel.connect(
            'ws://127.0.0.1:${server.port}',
          );
          await channel.ready;
          return channel;
        },
      );
      final events = <SttEvent>[];
      final subscription = adapter
          .transcribe(
            pcm.stream,
            const CloudSpeechConfig(
              baseUrl: '',
              apiKey: 'test',
              apiName: 'nova-3',
            ),
          )
          .listen(events.add);
      await pumpEventQueue();
      final wire = await socket.future;
      wire.listen((message) {
        if (message is String) unawaited(wire.close());
      });
      void result(String text, bool finalResult, bool speechFinal) {
        wire.add(
          jsonEncode({
            'type': 'Results',
            'is_final': finalResult,
            'speech_final': speechFinal,
            'channel': {
              'alternatives': [
                {'transcript': text},
              ],
            },
          }),
        );
      }

      pcm.add(Uint8List.fromList([1, 2]));
      result('First sentence.', true, true);
      result('Second', false, false);
      result('Second sentence.', true, false);
      result('', true, true);
      await pumpEventQueue();
      expect(events.whereType<SttFinal>(), isEmpty);
      expect(
        events.whereType<SttPartial>().map((e) => e.text),
        contains('First sentence. Second'),
      );
      await pcm.close();
      await subscription.asFuture<void>();
      final finalEvent = events.whereType<SttFinal>().single;
      expect(finalEvent.text, 'First sentence. Second sentence.');
      expect(finalEvent.pcm16k, [1, 2]);
    },
  );
}
