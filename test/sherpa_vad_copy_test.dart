import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/sherpa_onnx_stt.dart';
import 'package:buddy/services/speech/speech_worker.dart';
import 'package:buddy/services/speech/stt_isolate.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// SPEECH-51 line 2: on-device recognition copies the bundled Silero VAD
/// into the app-support folder (sherpa needs a file path). A copy cut short
/// (Buddy killed, or the disk full, during its write) was reused for good,
/// since only a missing or empty copy was written again, and the worker
/// then failed to load on every listen. A copy is now kept only when it
/// holds the bundled bytes, and a new one is written under another name
/// and renamed into place.

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

class _Audio implements AudioSource {
  final pcm = StreamController<Uint8List>.broadcast();
  @override
  Stream<Uint8List> start({int sampleRate = 16000}) => pcm.stream;
  @override
  Future<void> stop() async {
    if (!pcm.isClosed) await pcm.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A worker that loads and then waits (a real isolate, no native library).
void _idleWorker(SendPort toMain) {
  final commands = ReceivePort();
  toMain.send(commands.sendPort);
  toMain.send(SttIsolateClient.loadedForTesting);
  commands.listen((command) {
    if (command is SpeechWorkerShutdown) {
      command.reply.send(true);
      commands.close();
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final asset = File('assets/models/silero_vad.onnx').readAsBytesSync();
  late Directory dir;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('vad-copy');
    addTearDown(() => dir.delete(recursive: true));
  });

  test('a copy cut short is written again before a listen loads it', () async {
    final support = Directory('${dir.path}/support')..createSync();
    final model = Directory('${dir.path}/model')..createSync();
    File('${model.path}/model.int8.onnx').writeAsBytesSync([0]);
    File('${model.path}/tokens.txt').writeAsStringSync('a 0\n');
    final copy = File('${support.path}/silero_vad.onnx')
      ..writeAsBytesSync(asset.sublist(0, 100000));
    final previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(support.path);
    addTearDown(() => PathProviderPlatform.instance = previousPaths);

    SttIsolateConfig? loaded;
    final backend = SherpaOnnxStt(
      modelDir: model.path,
      family: SherpaSttFamily.senseVoice,
      createClient: (config, emitPartials) {
        loaded = config;
        return SttIsolateClient(
          config: config,
          emitPartials: emitPartials,
          spawnWorker: (toMain, onExit, onError) => Isolate.spawn(
            _idleWorker,
            toMain,
            errorsAreFatal: false,
            onExit: onExit,
            onError: onError,
          ),
        );
      },
    );
    addTearDown(backend.dispose);
    final audio = _Audio();
    backend.listen(localeId: 'en', audioSource: audio).listen((_) {});
    for (var i = 0; i < 400 && loaded == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await backend.cancel();
    await audio.stop();

    expect(loaded?.vadModel, copy.path);
    expect(copy.readAsBytesSync(), asset, reason: 'the whole model');
    expect(File('${copy.path}.part').existsSync(), isFalse);
  });

  group('placeBundledCopy', () {
    test('writes a copy where there is none', () async {
      final out = File('${dir.path}/silero_vad.onnx');
      expect(await SherpaOnnxStt.placeBundledCopy(out, asset), out.path);
      expect(out.readAsBytesSync(), asset);
    });

    test('keeps a whole copy as it is', () async {
      final out = File('${dir.path}/silero_vad.onnx')..writeAsBytesSync(asset);
      final written = DateTime(2020);
      out.setLastModifiedSync(written);
      await SherpaOnnxStt.placeBundledCopy(out, asset);
      expect(out.lastModifiedSync(), written, reason: 'not written again');
      expect(out.readAsBytesSync(), asset);
    });

    test('writes a copy of the right size but other bytes again', () async {
      final damaged = Uint8List.fromList(asset)..[asset.length ~/ 2] ^= 0xff;
      final out = File('${dir.path}/silero_vad.onnx')
        ..writeAsBytesSync(damaged);
      await SherpaOnnxStt.placeBundledCopy(out, asset);
      expect(out.readAsBytesSync(), asset);
    });

    test('a write that fails leaves no half copy in its place', () async {
      final out = File('${dir.path}/silero_vad.onnx');
      // The name the copy is written under can't take a file.
      Directory('${out.path}.part').createSync();
      await expectLater(
        SherpaOnnxStt.placeBundledCopy(out, asset),
        throwsA(isA<FileSystemException>()),
      );
      expect(out.existsSync(), isFalse);
    });
  });
}
