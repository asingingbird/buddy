import 'dart:io';

import 'package:buddy/services/speech/stt_isolate.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('disposing an STT client settles readiness as false', () async {
    final client = SttIsolateClient(
      config: const SttIsolateConfig(isQwen3: false),
      emitPartials: false,
    );
    await client.dispose();
    expect(await client.start(), isFalse);
    expect(client.isReady, isFalse);
  });
  test(
    'token timeline preserves pauses and restarts from each utterance origin',
    () {
      expect(sttSegmentOffset(8000), 0.5);
      expect(sttSegmentOffset(56000), 3.5);
      expect(sttSegmentOffset(56000) - sttSegmentOffset(8000), 3);
      expect(sttSegmentOffset(1600), 0.1);
    },
  );

  test('native worker resets VAD and tags all utterance result types', () {
    final worker = File(
      'lib/services/speech/stt_isolate.dart',
    ).readAsStringSync();
    expect(worker, contains('vad?.reset()'));
    expect(worker, contains('message.sessionId != sessionId'));
    expect(worker, contains('if (message is _Begin)'));
    expect(worker, contains('if (message is _Reset)'));
    for (final event in ['SttIsoPartial', 'SttIsoFinal', 'SttIsoActivity']) {
      expect(
        worker,
        contains(RegExp('$event\\([\\s\\S]*?sessionId: sessionId')),
      );
    }
    final backend = File(
      'lib/services/speech/sherpa_onnx_stt.dart',
    ).readAsStringSync();
    expect(backend, contains('e.sessionId != sessionId'));
    expect(backend, contains('_sttClient?.reset(_sessionId)'));
  });

  test('failed native model load clears the cache and disposes the client', () {
    final backend = File(
      'lib/services/speech/sherpa_onnx_stt.dart',
    ).readAsStringSync();
    final failure = backend.substring(
      backend.indexOf('if (!ready) {'),
      backend.indexOf('// Pin the recognition language NOW'),
    );
    expect(failure, contains('_sttClient = null'));
    expect(failure, contains('_rescoreEventsSub?.cancel()'));
    expect(failure, contains('await client.dispose()'));
  });

  test(
    'rescore worker relay has backend lifetime rather than capture lifetime',
    () {
      final backend = File(
        'lib/services/speech/sherpa_onnx_stt.dart',
      ).readAsStringSync();
      final teardown = backend.substring(
        backend.indexOf('Future<void> _teardownCapture()'),
        backend.indexOf('/// Re-decoded transcripts'),
      );
      expect(teardown, isNot(contains('_rescoreEventsSub')));
      expect(backend, contains('_rescoreEventsSub = client.events.listen'));
    },
  );
}
