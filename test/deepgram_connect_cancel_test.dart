import 'dart:async';
import 'dart:typed_data';
import 'package:buddy/services/speech/cloud/adapters/deepgram_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

void main() {
  test(
    'cancelling a held Deepgram connection settles transcription promptly',
    () async {
      final connecting = Completer<WebSocketChannel>();
      final started = Completer<void>();
      final adapter = DeepgramSpeechAdapter(
        connect: (uri, headers) {
          started.complete();
          return connecting.future;
        },
      );
      final cancel = CancelSignal();
      final result = adapter
          .transcribe(
            const Stream<Uint8List>.empty(),
            const CloudSpeechConfig(
              baseUrl: 'https://api.deepgram.com',
              apiKey: 'key',
              apiName: 'nova-2',
            ),
            cancel: cancel,
          )
          .toList();
      await started.future;
      cancel.cancel();
      expect(await result.timeout(const Duration(seconds: 1)), isEmpty);
    },
  );
}
