import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/core/storage_full.dart';
import 'package:buddy/features/call/call_turn_audio_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  String dir;

  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

/// The native turn-audio ref contract: refs are PORTABLE file names resolved
/// against the CURRENT application-support directory, because an iOS/Android
/// container moves between launches and an absolute path persisted by an
/// older build would orphan every clip it named. Legacy absolute refs still
/// resolve — by their file name against the current directory.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late _FakePathProvider paths;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('call_audio_sweep_');
    paths = _FakePathProvider(tempDir.path);
    PathProviderPlatform.instance = paths;
  });

  tearDown(() {
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  File resolved(String ref) =>
      File('${tempDir.path}/call_audio/${ref.split('/').last}');

  test(
    'a saved ref is PORTABLE — a file name, never an absolute path',
    () async {
      final ref = await saveTurnAudioWav('keep', List.filled(640, 100));
      expect(ref, isNotNull);
      expect(
        ref,
        isNot(contains('/')),
        reason:
            'an absolute ref breaks the moment the app container moves; '
            'only the file name may be persisted',
      );
      expect(resolved(ref!).existsSync(), isTrue);
    },
  );

  // CALL-58 B (owner, 2026-11-30): a recording that can't be written (a
  // full disk) is a failed save Call says, not a Replay lost in silence, so
  // the write's failure reaches Call rather than ending as null.
  test('a recording that cannot be written throws its failure', () async {
    // `call_audio` taken by a file: the folder can't be made.
    File('${tempDir.path}/call_audio').writeAsStringSync('');
    await expectLater(
      saveTurnAudioWav('lost', List.filled(640, 100)),
      throwsA(
        isA<StorageWriteFailure>().having(
          (e) => e.cause,
          'cause',
          isA<FileSystemException>(),
        ),
      ),
    );
  });

  test(
    'a persisted ref survives the container MOVING between launches',
    () async {
      final pcm = List.filled(640, 100);
      final ref = (await saveTurnAudioWav('moved', pcm))!;

      // Simulate the OS handing the app a NEW container path: the support
      // directory (with call_audio inside it) now lives elsewhere.
      final moved = Directory.systemTemp.createTempSync('call_audio_moved_');
      addTearDown(() {
        try {
          moved.deleteSync(recursive: true);
        } catch (_) {}
      });
      await Directory(
        '${tempDir.path}/call_audio',
      ).rename('${moved.path}/call_audio');
      paths.dir = moved.path;

      final bytes = await readTurnAudioBytes(ref);
      expect(
        bytes,
        isNotNull,
        reason: 'the ref must resolve against the CURRENT support dir',
      );
      expect(String.fromCharCodes(bytes!.sublist(0, 4)), 'RIFF');
    },
  );

  test(
    'a LEGACY absolute ref resolves by file name against the current dir',
    () async {
      // Written by an older build at a container path that no longer exists.
      final dir = Directory('${tempDir.path}/call_audio')
        ..createSync(recursive: true);
      final clip = File('${dir.path}/legacy.wav')
        ..writeAsBytesSync(Uint8List.fromList(List.filled(64, 7)));
      final legacyRef =
          '/gone/container/Application Support/buddy/call_audio/legacy.wav';
      expect(
        File(legacyRef).existsSync(),
        isFalse,
        reason: 'the persisted absolute path is genuinely dead',
      );

      final bytes = await readTurnAudioBytes(legacyRef);
      expect(bytes, isNotNull, reason: 'the file name still names the clip');
      expect(bytes!.length, clip.lengthSync());
    },
  );

  test('clip names normalize Windows path separators for orphan sweeps', () {
    expect(
      turnAudioClipName(r'C:\old\container\call_audio\keep.wav'),
      'keep.wav',
    );
  });

  test('a ref never escapes the call_audio directory', () async {
    // A hostile or corrupted ref (backup restore, hand-edited store) must
    // resolve INSIDE call_audio by file name — never read an arbitrary path.
    final outside = File('${tempDir.path}/secret.wav')
      ..writeAsBytesSync(Uint8List.fromList(List.filled(8, 1)));
    expect(await readTurnAudioBytes('../secret.wav'), isNull);
    expect(
      await readTurnAudioBytes(outside.path),
      isNull,
      reason:
          'an absolute ref outside call_audio has no clip inside it, '
          'and the raw path is never honored',
    );
  });

  test('sweep sets aside unreferenced clips and keeps referenced ones, by '
      'file name for portable AND legacy refs', () async {
    final keep = (await saveTurnAudioWav('keep', List.filled(640, 100)))!;
    final legacy = File('${tempDir.path}/call_audio/legacy.wav')
      ..writeAsBytesSync(Uint8List.fromList(List.filled(64, 3)));
    final orphan = (await saveTurnAudioWav('orphan', List.filled(640, 100)))!;

    await sweepTurnAudioExcept({
      keep,
      '/moved/old-container/call_audio/legacy.wav', // legacy keep ref
    });

    expect(resolved(keep).existsSync(), isTrue);
    expect(
      legacy.existsSync(),
      isTrue,
      reason:
          'a legacy absolute keep ref still protects its clip — '
          'matched by file name',
    );
    expect(
      resolved(orphan).existsSync(),
      isFalse,
      reason: 'a clip no row references is collected',
    );
    expect(
      File('${tempDir.path}/call_audio/.unused/$orphan').existsSync(),
      isTrue,
      reason: 'set aside for 30 days, not deleted (DATA-56 A)',
    );
  });

  test('sweep on an absent audio dir is a no-op', () async {
    await sweepTurnAudioExcept(const {});
    expect(Directory('${tempDir.path}/call_audio').existsSync(), isFalse);
  });

  test(
    'deleteTurnAudio removes the clip file for portable and legacy refs',
    () async {
      final ref = (await saveTurnAudioWav('gone', List.filled(640, 100)))!;
      expect(resolved(ref).existsSync(), isTrue);
      await deleteTurnAudio(ref);
      expect(resolved(ref).existsSync(), isFalse);
      expect(await readTurnAudioBytes(ref), isNull);

      // Legacy absolute form of a still-present clip deletes by file name.
      final legacyFile = File('${tempDir.path}/call_audio/old.wav')
        ..writeAsBytesSync(Uint8List.fromList(List.filled(64, 5)));
      await deleteTurnAudio('/old/container/call_audio/old.wav');
      expect(legacyFile.existsSync(), isFalse);
    },
  );

  test('saved bytes are a WAV wrapping the PCM', () async {
    final pcm = List.filled(640, 100);
    final ref = await saveTurnAudioWav('wav', pcm);
    final bytes = await readTurnAudioBytes(ref!);
    expect(String.fromCharCodes(bytes!.sublist(0, 4)), 'RIFF');
    expect(bytes.length, greaterThan(44));
    expect(
      Uint8List.fromList(bytes.sublist(44)).lengthInBytes % 2,
      0,
      reason: 'PCM16 payload stays sample-aligned',
    );
  });
}
