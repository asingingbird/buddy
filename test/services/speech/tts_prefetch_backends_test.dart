import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers_platform_interface/audioplayers_platform_interface.dart';
import 'package:buddy/core/buddy_temp_dir.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_tts.dart';
import 'package:buddy/services/speech/sherpa_onnx_tts.dart';
import 'package:buddy/services/speech/sherpa_tts_isolate.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// Which backend submits sentences 2-3 while sentence 1 still synthesizes:
/// the cloud voice (a stop aborts its in-flight requests) does; the on-device
/// Kokoro worker cannot drop queued syntheses, so it keeps one request ahead
/// until sentence 1's result is in — a stop then leaves nothing stale.

class _AudioPlatform extends AudioplayersPlatformInterface {
  @override
  Future<int?> getDuration(String playerId) async => null;
  @override
  Future<int?> getCurrentPosition(String playerId) async => null;
  final events = StreamController<AudioEvent>.broadcast();
  @override
  Stream<AudioEvent> getEventStream(String playerId) => events.stream;
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _GlobalAudio extends GlobalAudioplayersPlatformInterface {
  @override
  Stream<GlobalAudioEvent> getGlobalEventStream() => const Stream.empty();
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationCachePath() async => path;
}

/// Holds every synthesis until the test completes it.
class _HeldSynth extends SherpaTtsSynthesizer {
  final texts = <String>[];
  final pending = <Completer<SynthResult>>[];

  /// Completes at the first synthesis, which starts only once the model files
  /// have been read from the disk.
  final first = Completer<void>();
  @override
  Future<SynthResult> synthesize(
    String text, {
    required SynthModelConfig config,
    required int speakerId,
    required double speed,
  }) {
    if (!first.isCompleted) first.complete();
    texts.add(text);
    final request = Completer<SynthResult>();
    pending.add(request);
    return request.future;
  }
}

/// The Kokoro pack's files on a slow disk, as on a loaded machine: each
/// exists() takes 50 ms.
final class _SlowPackReads extends IOOverrides {
  @override
  File createFile(String path) {
    final file = super.createFile(path);
    final name = path.split(RegExp(r'[/\\]')).last;
    return const {'model.onnx', 'tokens.txt', 'voices.bin'}.contains(name)
        ? _SlowFile(file)
        : file;
  }
}

class _SlowFile implements File {
  _SlowFile(this._file);
  final File _file;
  @override
  String get path => _file.path;
  @override
  Future<bool> exists() async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    return _file.exists();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Holds every request until the test completes it; records its cancel.
class _HeldAdapter extends CloudTtsAdapter {
  final texts = <String>[];
  final cancels = <CancelSignal?>[];
  final pending = <Completer<CloudAudioClip>>[];
  @override
  String get id => 'held';
  @override
  Future<CloudAudioClip> synthesize(
    String text,
    CloudSpeechConfig cfg, {
    CancelSignal? cancel,
    String? instruct,
  }) {
    texts.add(text);
    cancels.add(cancel);
    final request = Completer<CloudAudioClip>();
    pending.add(request);
    return request.future;
  }
}

/// List items: each is its own segment (paragraph sentences would be packed).
const _reply =
    '- The first sentence is here for you.\n'
    '- The second sentence follows it closely.\n'
    '- The third sentence comes after that one.\n'
    '- The fourth sentence ends this short reply.';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late _AudioPlatform audio;

  setUp(() async {
    await deleteBuddyTempDir();
    audio = _AudioPlatform();
    AudioplayersPlatformInterface.instance = audio;
    GlobalAudioplayersPlatformInterface.instance = _GlobalAudio();
    directory = await Directory.systemTemp.createTemp('tts_prefetch_');
    PathProviderPlatform.instance = _Paths(directory.path);
  });
  tearDown(() async {
    await audio.events.close();
    await deleteBuddyTempDir();
    await directory.delete(recursive: true);
  });

  test('cloud: sentences 2-3 go out while sentence 1 synthesizes, and a '
      'stop cancels all of them', () async {
    final adapter = _HeldAdapter();
    final tts = CloudTts(
      adapter: adapter,
      config: const CloudSpeechConfig(
        baseUrl: 'https://example.test',
        apiKey: 'k',
        apiName: 'model',
      ),
      backendId: 'cloud',
    );
    addTearDown(tts.dispose);
    final sub = tts.speak(_reply).listen((_) {});
    addTearDown(sub.cancel);
    await pumpEventQueue();
    expect(adapter.texts, hasLength(3));
    expect(adapter.texts.first, startsWith('The first sentence'));

    await tts.stop();
    expect(adapter.cancels.every((cancel) => cancel!.isCancelled), isTrue);
  });

  for (final slowDisk in [false, true]) {
    test(
      'on-device: one synthesis until sentence 1 is back, so a stop leaves '
      'none queued${slowDisk ? ' (model files slow to read)' : ''}',
      () async {
        await File(
          '${directory.path}/model.onnx',
        ).writeAsBytes(Uint8List(110000));
        await File('${directory.path}/tokens.txt').writeAsString('tokens');
        await File('${directory.path}/voices.bin').writeAsString('voices');
        final synth = _HeldSynth();
        Future<void> speakAndStop() async {
          final tts = SherpaOnnxTts(
            modelDir: directory.path,
            synthesizer: synth,
          );
          addTearDown(tts.dispose);
          final sub = tts.speak(_reply).listen((_) {});
          addTearDown(sub.cancel);
          // The first synthesis, not a fixed number of event-queue turns: on a
          // loaded machine the model files take longer to read (IMP-29). Then
          // the queue, so a synthesis submitted too early is counted.
          await synth.first.future;
          await pumpEventQueue();
          expect(synth.texts, hasLength(1));
          expect(synth.texts.single, startsWith('The first sentence'));

          await tts.stop();
          synth.pending.single.complete(
            const SynthResult(id: 1, error: 'stopped'),
          );
          await pumpEventQueue();
          expect(
            synth.texts,
            hasLength(1),
            reason: 'nothing submitted after stop',
          );
        }

        if (slowDisk) {
          await IOOverrides.runWithIOOverrides(speakAndStop, _SlowPackReads());
        } else {
          await speakAndStop();
        }
      },
    );
  }
}
