import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/cloud/adapters/deepgram_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// An older Deepgram model refuses Auto-detect's `language=multi` by failing
/// the listen socket's handshake with HTTP 400 (REG-234 line 4). The adapter
/// tells that refusal from the handshake's status as dart:io's own WebSocket
/// client reports it, not from the failure's text, which also holds the listen
/// address and its port (REG-237 line 11). No widgets binding here: it would
/// answer every HTTP request with 400.
void main() {
  for (final (status, refusal) in [(400, true), (401, false), (404, false)]) {
    test('a listen socket on a port holding "400" refused with HTTP $status '
        'on Auto-detect ${refusal ? 'is' : 'is not'} the auto-detect '
        'refusal', () async {
      final server = await _bindPortHolding400();
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        await request.drain<void>();
        request.response.statusCode = status;
        await request.response.close();
      });
      final adapter = DeepgramSpeechAdapter();
      final events = await adapter
          .transcribe(
            const Stream<Uint8List>.empty(),
            CloudSpeechConfig(
              baseUrl: 'http://127.0.0.1:${server.port}',
              apiKey: 'key',
              apiName: 'base',
              language: adapter.autoDetectLanguage,
            ),
          )
          .toList()
          .timeout(const Duration(seconds: 5));
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      expect(
        describeError(
          en,
          events.whereType<SttError>().single.cause,
          context: ErrorContext.tool,
        ),
        refusal ? en.voiceAutoDetectUnsupported : en.errorGeneral,
      );
    });
  }
}

/// A loopback server on a port whose number holds "400" (40000-40099), as a
/// relay on port 8400 or 4000 puts it in the listen address.
Future<HttpServer> _bindPortHolding400() async {
  for (var port = 40000; port < 40100; port++) {
    try {
      return await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    } on SocketException {
      continue;
    }
  }
  throw StateError('no free port in 40000-40099');
}
