import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/services/speech/cloud/adapters/deepgram_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web_socket_channel/io.dart';

void main() {
  test(
    'mic error ends an empty turn with a final rather than hanging',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        final wire = await WebSocketTransformer.upgrade(request);
        wire.listen((_) {});
      });
      final pcm = StreamController<Uint8List>();
      addTearDown(pcm.close);
      final listening = Completer<void>();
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
          .listen((event) {
            events.add(event);
            if (event is SttStateChanged &&
                event.state == SttListenState.listening) {
              listening.complete();
            }
          });
      final finished = subscription.asFuture<void>();
      await listening.future;

      pcm.addError(StateError('microphone disconnected'));
      await finished.timeout(const Duration(seconds: 2));

      expect(events.whereType<SttError>(), hasLength(1));
      expect(events.whereType<SttFinal>().map((event) => event.text), ['']);
      expect(events.last, isA<SttStateChanged>());
    },
  );
}
