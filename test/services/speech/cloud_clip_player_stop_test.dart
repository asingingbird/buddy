import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:audioplayers_platform_interface/audioplayers_platform_interface.dart';
import 'package:buddy/core/buddy_temp_dir.dart';
import 'package:buddy/services/speech/cloud/cloud_clip_player_io.dart' as io;
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/pcm_wav.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// Records stop() calls and never completes playback on its own — the test
/// drives completion/cancellation explicitly. Based on the double in
/// cloud_tts_playback_failure_test.dart.
class _FakeAudioPlatform extends AudioplayersPlatformInterface {
  final Map<String, StreamController<AudioEvent>> _events = {};
  final Map<String, int> stopCalls = {};
  final Set<String> resumedPlayers = {};
  String? lastPlayerId;
  String? lastSource;

  void completePlayback(String playerId) {
    _events[playerId]?.add(
      const AudioEvent(eventType: AudioEventType.complete),
    );
  }

  int stopsFor(String playerId) => stopCalls[playerId] ?? 0;

  @override
  Future<void> create(String playerId) async {
    lastPlayerId = playerId;
    _events[playerId] = StreamController<AudioEvent>.broadcast();
  }

  @override
  Future<void> dispose(String playerId) async {
    await _events.remove(playerId)?.close();
  }

  @override
  Future<void> setSourceUrl(
    String playerId,
    String url, {
    bool? isLocal,
    String? mimeType,
  }) async {
    lastSource = url;
    _events[playerId]?.add(
      const AudioEvent(eventType: AudioEventType.prepared, isPrepared: true),
    );
  }

  @override
  Future<void> setSourceBytes(
    String playerId,
    Uint8List bytes, {
    String? mimeType,
  }) async {
    _events[playerId]?.add(
      const AudioEvent(eventType: AudioEventType.prepared, isPrepared: true),
    );
  }

  @override
  Stream<AudioEvent> getEventStream(String playerId) =>
      _events[playerId]!.stream;

  @override
  Future<void> stop(String playerId) async {
    stopCalls[playerId] = (stopCalls[playerId] ?? 0) + 1;
  }

  @override
  Future<void> pause(String playerId) async {}
  @override
  Future<void> resume(String playerId) async {
    resumedPlayers.add(playerId);
  }

  @override
  Future<void> release(String playerId) async {}
  @override
  Future<void> seek(String playerId, Duration position) async {}
  @override
  Future<void> setVolume(String playerId, double volume) async {}
  @override
  Future<void> setAudioContext(
    String playerId,
    AudioContext audioContext,
  ) async {}
  @override
  Future<void> setBalance(String playerId, double balance) async {}
  @override
  Future<void> setPlaybackRate(String playerId, double playbackRate) async {}
  @override
  Future<void> setPlayerMode(String playerId, PlayerMode playerMode) async {}
  @override
  Future<void> setReleaseMode(String playerId, ReleaseMode releaseMode) async {}
  @override
  Future<int?> getDuration(String playerId) async => null;
  @override
  Future<int?> getCurrentPosition(String playerId) async => null;
  @override
  Future<void> emitLog(String playerId, String message) async {}
  @override
  Future<void> emitError(String playerId, String code, String message) async {}
}

class _FakeGlobalAudioPlatform extends GlobalAudioplayersPlatformInterface {
  @override
  Future<void> init() async {}
  @override
  Future<void> setGlobalAudioContext(AudioContext ctx) async {}
  @override
  Future<void> emitGlobalLog(String message) async {}
  @override
  Future<void> emitGlobalError(String code, String message) async {}
  @override
  Stream<GlobalAudioEvent> getGlobalEventStream() => const Stream.empty();
}

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationCachePath() async => dir;
}

typedef _PlayClip =
    Future<bool> Function({
      required AudioPlayer player,
      required CloudAudioClip clip,
      required bool Function() isCancelled,
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeAudioPlatform audio;
  late String tempDir;

  setUp(() {
    audio = _FakeAudioPlatform();
    AudioplayersPlatformInterface.instance = audio;
    GlobalAudioplayersPlatformInterface.instance = _FakeGlobalAudioPlatform();
    tempDir = Directory.systemTemp.createTempSync('clip_stop_test').path;
    PathProviderPlatform.instance = _FakePathProvider(tempDir);
    io.resetScavengeForTesting();
  });

  tearDown(() async {
    await deleteBuddyTempDir();
    final dir = Directory(tempDir);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  final clip = CloudAudioClip(Uint8List.fromList([1, 2, 3, 4]), 'audio/wav');

  test(
    'AAC clip is handed to the encoded player with an aac extension',
    () async {
      final player = AudioPlayer();
      addTearDown(player.dispose);
      final bytes = Uint8List.fromList([0xff, 0xf1, 1, 2]);
      final playing = io.playCloudClip(
        player: player,
        clip: CloudAudioClip(bytes, 'audio/aac'),
        isCancelled: () => false,
      );
      while (audio.resumedPlayers.isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(audio.lastSource, endsWith('.aac'));
      expect(await File(audio.lastSource!).readAsBytes(), bytes);
      audio.completePlayback(audio.lastPlayerId!);
      expect(await playing, isTrue);
    },
  );

  test('a WAV clip is written sanitized: a proxy wrap is undone', () async {
    final player = AudioPlayer();
    addTearDown(player.dispose);
    // Gemini's WAV (audio + trailing C2PA chunk) wrapped whole as "PCM".
    final inner = BytesBuilder()
      ..add(encodeWavFromPcm16(Uint8List.fromList([1, 0, 2, 0]), 24000))
      ..add('C2PA'.codeUnits)
      ..add([2, 0, 0, 0, 9, 9]);
    final gemini = inner.toBytes();
    ByteData.sublistView(gemini).setUint32(4, gemini.length - 8, Endian.little);
    final playing = io.playCloudClip(
      player: player,
      clip: CloudAudioClip(encodeWavFromPcm16(gemini, 24000), 'audio/wav'),
      isCancelled: () => false,
    );
    while (audio.resumedPlayers.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(await File(audio.lastSource!).readAsBytes(), gemini);
    audio.completePlayback(audio.lastPlayerId!);
    expect(await playing, isTrue);
  });

  for (final entry in <String, _PlayClip>{'io': io.playCloudClip}.entries) {
    group('${entry.key} clip player', () {
      test('a stream cancellation mid-play STOPS the player', () async {
        final player = AudioPlayer();
        addTearDown(player.dispose);
        var cancelled = false;

        final result = entry.value(
          player: player,
          clip: clip,
          isCancelled: () => cancelled,
        );
        // Wait until playback has actually STARTED (setSource → prepared →
        // resume): cancelling before that would test a different path.
        while (audio.resumedPlayers.isEmpty) {
          await Future<void>.delayed(Duration.zero);
        }
        final playerId = audio.lastPlayerId!;

        cancelled = true;
        expect(await result, isFalse);
        expect(
          audio.stopsFor(playerId),
          1,
          reason:
              'returning before stop() leaves the clip AUDIBLE after the '
              'caller was cancelled — the exact barge-in leak',
        );
      });

      test('normal completion still stops and reports played', () async {
        final player = AudioPlayer();
        addTearDown(player.dispose);

        final result = entry.value(
          player: player,
          clip: clip,
          isCancelled: () => false,
        );
        while (audio.resumedPlayers.isEmpty) {
          await Future<void>.delayed(Duration.zero);
        }
        audio.completePlayback(audio.lastPlayerId!);

        expect(await result, isTrue);
        expect(audio.stopsFor(audio.lastPlayerId!), 1);
      });
    });
  }

  test('io: a cancelled clip still deletes its temp file', () async {
    final player = AudioPlayer();
    addTearDown(player.dispose);
    var cancelled = false;

    final result = io.playCloudClip(
      player: player,
      clip: clip,
      isCancelled: () => cancelled,
    );
    while (audio.resumedPlayers.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    cancelled = true;
    await result;

    final leftovers = (await buddyTempDir())
        .listSync()
        .whereType<Directory>()
        .where((d) => d.path.split('/').last.startsWith('buddy_cloud_tts_'));
    expect(leftovers, isEmpty, reason: 'cancel must not leave clip litter');
  });
}
