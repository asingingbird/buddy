import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/record_audio_source.dart';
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
  int opens = 0;
  bool permission = true;
  int permissionChecks = 0;
  @override
  Future<bool> hasPermission() async {
    permissionChecks++;
    return permission;
  }

  @override
  Stream<Uint8List> start({int sampleRate = 16000}) {
    opens++;
    return const Stream.empty();
  }

  @override
  Future<void> stop() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Backend extends SttBackend {
  final chosen = Completer<void>();
  final open = Completer<void>();
  bool failCancel = false;
  int listens = 0;
  @override
  Stream<SttEvent> listen({String? localeId, AudioSource? audioSource}) async* {
    listens++;
    if (!chosen.isCompleted) chosen.complete();
    await open.future;
    await audioSource!.start().drain<void>();
    yield const SttFinal('');
  }

  @override
  Future<void> cancel() async {
    if (failCancel) {
      failCancel = false;
      throw StateError('cancel failed once');
    }
  }

  @override
  Future<void> stop() async {}
  @override
  String get id => 'fake';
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
}

class _Resolver implements SpeechBackendResolver {
  _Resolver(this.backend);
  final SttBackend backend;
  @override
  Future<SttBackend?> dictationStt({String? language}) async => backend;
  @override
  Future<CloudSelection> effectiveSttCloudSelection({
    String? language,
    bool live = false,
  }) async => CloudSelection.ready;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test(
    'availability queries permission and reports the remedy when denied',
    () async {
      final audio = _Audio()..permission = false;
      final service = SpeechService(
        resolver: _Resolver(_Backend()),
        settings: _Settings(),
        audioSource: audio,
        hasInputDevice: () async => true,
      );
      final availability = await service.sttAvailability();
      expect(availability.remedy, SpeechRemedy.grantPermission);
      expect(audio.permissionChecks, 1);
      expect(audio.opens, 0);
    },
  );
  test('stop releases a device that finishes opening after stop', () async {
    final opening = Completer<Stream<Uint8List>>();
    final entered = Completer<void>();
    var ready = false;
    final source = RecordAudioSource(
      startStream: (_) {
        entered.complete();
        return opening.future;
      },
      onDeviceReady: () => ready = true,
    );
    final finished = source.start().drain<void>();
    await entered.future;

    await source.stop();
    opening.complete(const Stream.empty());
    await finished;

    expect(ready, isFalse);
    source.dispose();
  });

  test('Stop during warmup does not reopen the early capture', () async {
    final backend = _Backend();
    final audio = _Audio();
    final service = SpeechService(
      resolver: _Resolver(backend),
      settings: _Settings(),
      audioSource: audio,
    );
    final session = service.listenSession();
    final finished = session.drain<void>();
    await backend.chosen.future;

    await session.stop();
    backend.open.complete();
    await finished;

    expect(audio.opens, 1);
  });

  test('subsequent listens recover when backend cancel throws once', () async {
    final backend = _Backend()..open.complete();
    final service = SpeechService(
      resolver: _Resolver(backend),
      settings: _Settings(),
      audioSource: _Audio(),
    );
    await service.listen().drain<void>();
    backend.failCancel = true;

    final errors = <Object>[];
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        await service.listen().drain<void>();
      } catch (error) {
        errors.add(error);
      }
    }

    expect(errors, isEmpty);
    expect(backend.listens, 4);
  });
}
