import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_stt.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/stt_backend.dart';
import 'package:flutter_test/flutter_test.dart';

class _Settings implements SettingsRepo {
  @override
  Future<String?> getString(String key) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Audio implements AudioSource {
  final pcm = StreamController<Uint8List>.broadcast();
  int starts = 0;
  int stops = 0;
  @override
  Stream<Uint8List> start({int sampleRate = 16000}) {
    expect(sampleRate, 16000);
    starts++;
    return pcm.stream;
  }

  @override
  Future<void> stop() async {
    stops++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Resolver implements SpeechBackendResolver {
  _Resolver(this.backend);
  final SttBackend backend;
  final selected = Completer<void>();
  @override
  Future<SttBackend?> dictationStt({String? language}) async {
    await selected.future;
    return backend;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// An engine that cannot consume PCM until warm. Its final depends on every
// received sample, not an echoed input transcript or a mocked facade result.
class _Engine extends SttBackend {
  final warming = Completer<void>();
  final ready = Completer<void>();
  @override
  Stream<SttEvent> listen({String? localeId, AudioSource? audioSource}) async* {
    yield const SttStateChanged(SttListenState.preparing);
    warming.complete();
    await ready.future;
    yield const SttStateChanged(SttListenState.listening);
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in audioSource!.start()) {
      bytes.add(chunk);
    }
    yield SttFinal(bytes.toBytes().join(','));
    yield const SttStateChanged(SttListenState.done);
  }

  @override
  String get id => 'fake-on-device';
  @override
  String get label => id;
  @override
  bool get capturesOwnAudio => false;
  @override
  Future<bool> isSupported() async => true;
  @override
  Future<bool> hasPermission() async => true;
  @override
  Future<bool> requestPermission() async => true;
  @override
  Future<List<SttLocale>> locales() async => [];
  @override
  Future<void> stop() async {}
  @override
  Future<void> cancel() async {
    if (!ready.isCompleted) ready.complete();
  }
}

class _CloudAdapter extends CloudSttAdapter {
  final warming = Completer<void>();
  final ready = Completer<void>();
  @override
  String get id => 'test';
  @override
  Stream<SttEvent> transcribe(
    Stream<Uint8List> pcm,
    CloudSpeechConfig cfg, {
    CancelSignal? cancel,
  }) async* {
    warming.complete();
    await ready.future;
    yield const SttStateChanged(SttListenState.listening);
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in pcm) {
      bytes.add(chunk);
    }
    yield SttFinal(bytes.toBytes().join(','));
    yield const SttStateChanged(SttListenState.done);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  for (final cloud in [false, true]) {
    for (final stopWhileResolving in [false, true]) {
      test('warming PCM reaches ${cloud ? 'cloud' : 'on-device'} recognizer '
          '(stop while resolving=$stopWhileResolving)', () async {
        final engine = _Engine();
        final adapter = _CloudAdapter();
        final SttBackend backend = cloud
            ? CloudStt(
                adapter: adapter,
                config: const CloudSpeechConfig(
                  baseUrl: '',
                  apiKey: '',
                  apiName: 'test',
                ),
                backendId: 'cloud',
              )
            : engine;
        final resolver = _Resolver(backend);
        final audio = _Audio();
        final service = SpeechService(
          resolver: resolver,
          settings: _Settings(),
          audioSource: audio,
        );
        final events = <SttEvent>[];
        final session = service.listenSession();
        final finished = Completer<void>();
        final sub = session.listen(events.add, onDone: finished.complete);
        await pumpEventQueue();
        expect(audio.starts, 1, reason: 'capture precedes model resolution');
        audio.pcm.add(Uint8List.fromList([1, 2]));
        await pumpEventQueue();
        if (stopWhileResolving) await session.stop();
        resolver.selected.complete();
        await (cloud ? adapter.warming.future : engine.warming.future);
        if (!stopWhileResolving) {
          audio.pcm.add(Uint8List.fromList([3, 4]));
          await pumpEventQueue();
          await session.stop();
        }
        expect(events.whereType<SttFinal>(), isEmpty);
        (cloud ? adapter.ready : engine.ready).complete();
        await finished.future.timeout(const Duration(seconds: 5));
        expect(
          events.whereType<SttFinal>().single.text,
          stopWhileResolving ? '1,2' : '1,2,3,4',
        );
        expect(
          audio.starts,
          1,
          reason: 'buffer handoff must not reopen capture',
        );
        expect(audio.stops, 1);
        await sub.cancel();
        await audio.pcm.close();
      });
    }
  }
}
