import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers_platform_interface/audioplayers_platform_interface.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_settings.dart' show CallLevel;
import 'package:buddy/features/call/pronunciation_critic.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'r2_d_call_support.dart' show TestAudio;
import 'support/l10n_host.dart';

/// Call's Replay of the learner's own recording, when the recording breaks
/// off while it plays (the player reports it on its event stream, and no
/// completion follows): the chip returns from Pause to Replay, the mic hold
/// is given back and "Recording not available." shows, as for a recording
/// that will not start. And Replay or a word clip of the Pronunciation panel
/// closed while it plays: no completion comes either, so the mic hold is
/// given back from dispose.
class _Audio extends AudioplayersPlatformInterface {
  final _events = <String, StreamController<AudioEvent>>{};
  String? player;
  int resumed = 0;
  int stops = 0;

  /// The next start is accepted, then fails: the error comes while the
  /// start is still returning.
  bool failOnStart = false;

  /// The next recording cannot be opened: an error event, and no `prepared`.
  bool failSource = false;

  /// The next stop fails too (the output device is gone).
  bool failStop = false;

  void breakPlayback() => _events[player]!.addError(
    PlatformException(code: 'LinuxAudioError', message: 'output went away'),
  );

  void completePlayback() => _events[player]!.add(
    const AudioEvent(eventType: AudioEventType.complete),
  );

  @override
  Future<void> create(String playerId) async {
    player = playerId;
    _events[playerId] = StreamController<AudioEvent>.broadcast();
  }

  @override
  Stream<AudioEvent> getEventStream(String playerId) =>
      _events[playerId]!.stream;

  @override
  Future<void> dispose(String playerId) async =>
      _events.remove(playerId)?.close();

  @override
  Future<void> setSourceUrl(
    String playerId,
    String url, {
    bool? isLocal,
    String? mimeType,
  }) async {
    if (failSource) {
      failSource = false;
      _events[playerId]!.addError(
        PlatformException(code: 'LinuxAudioError', message: 'no decoder'),
      );
      return;
    }
    _events[playerId]!.add(
      const AudioEvent(eventType: AudioEventType.prepared, isPrepared: true),
    );
  }

  @override
  Future<void> resume(String playerId) async {
    resumed++;
    if (failOnStart) {
      failOnStart = false;
      _events[playerId]!.addError(
        PlatformException(code: 'LinuxAudioError', message: 'cannot decode'),
      );
      // The reply to the start comes after the error.
      await Future<void>.delayed(Duration.zero);
    }
  }

  @override
  Future<void> stop(String playerId) async {
    stops++;
    if (failStop) {
      failStop = false;
      throw PlatformException(code: 'LinuxAudioError', message: 'no device');
    }
  }

  @override
  Future<void> pause(String playerId) async {}
  @override
  Future<void> release(String playerId) async {}
  @override
  Future<void> seek(String playerId, Duration position) async {}
  @override
  Future<void> setVolume(String playerId, double volume) async {}
  @override
  Future<void> setAudioContext(String playerId, AudioContext ctx) async {}
  @override
  Future<void> setBalance(String playerId, double balance) async {}
  @override
  Future<void> setPlaybackRate(String playerId, double rate) async {}
  @override
  Future<void> setPlayerMode(String playerId, PlayerMode mode) async {}
  @override
  Future<void> setReleaseMode(String playerId, ReleaseMode mode) async {}
  @override
  Future<void> setSourceBytes(
    String playerId,
    Uint8List bytes, {
    String? mimeType,
  }) async {}
  @override
  Future<int?> getDuration(String playerId) async => null;
  @override
  Future<int?> getCurrentPosition(String playerId) async => null;
  @override
  Future<void> emitLog(String playerId, String message) async {}
  @override
  Future<void> emitError(String playerId, String code, String message) async {}
}

class _GlobalAudio extends GlobalAudioplayersPlatformInterface {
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

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

/// Youdao's word recordings, each the one test file, with nothing fetched.
class _WordAudio extends YoudaoDictionaryService {
  _WordAudio(this.file) : super(Dio());
  final File file;
  final asked = <String>[];
  @override
  Future<File> downloadAudio(String url) async {
    asked.add(url);
    return file;
  }
}

/// A Call whose mic hold is generation 7, recording each hand-back.
class _Call extends CallController {
  final released = <int>[];
  @override
  CallState build() => const CallState();
  @override
  Future<int?> beginLocalPlayback() async => 7;
  @override
  void endLocalPlayback(int generation) => released.add(generation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Audio audio;
  late Directory support;
  late AppDatabase db;
  final l10n = lookupAppLocalizations(const Locale('en'));

  setUpAll(() {
    support = Directory.systemTemp.createTempSync('call_replay_broke_off_');
    PathProviderPlatform.instance = _Paths(support.path);
    Directory('${support.path}/call_audio').createSync(recursive: true);
    File(
      '${support.path}/call_audio/fake-turn-u1.wav',
    ).writeAsBytesSync(Uint8List.fromList([0x52, 0x49, 0x46, 0x46]));
  });

  tearDownAll(() => support.deleteSync(recursive: true));

  setUp(() {
    audio = _Audio();
    AudioplayersPlatformInterface.instance = audio;
    GlobalAudioplayersPlatformInterface.instance = _GlobalAudio();
    db = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() => db.close());

  late _Call call;

  const recorded = CallTurn(
    id: 'u1',
    role: Role.user,
    text: 'I want a coffee',
    audioPath: '/tmp/fake-turn-u1.wav',
  );

  late _WordAudio words;

  Future<ProviderContainer> pump(
    WidgetTester tester, {
    CallTurn turn = recorded,
  }) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    words = _WordAudio(File('${support.path}/call_audio/fake-turn-u1.wav'));
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        audioSourceProvider.overrideWithValue(TestAudio()),
        callProvider.overrideWith(() => call = _Call()),
        youdaoDictionaryServiceProvider.overrideWithValue(words),
      ],
    );
    addTearDown(c.dispose);
    await tester.runAsync(() async {
      c.read(notificationServiceProvider);
      await pumpEventQueue();
    });
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        SingleChildScrollView(child: CallBubble(turn: turn)),
        scaffold: true,
      ),
    );
    await tester.pump();
    return c;
  }

  /// Lets the player's calls, its events and the clip's file check run.
  Future<void> flush(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 1));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    await tester.pump(const Duration(milliseconds: 1));
  }

  /// Leaves the screen, lets its toasts run out and its notices reach the
  /// database.
  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 500));
    }
  }

  List<String> notices(ProviderContainer c) => [
    for (final n in c.read(notificationServiceProvider)) n.message,
  ];

  // Made once semantics are on.
  Finder replay() => find.bySemanticsLabel('Replay');
  Finder pause() => find.bySemanticsLabel('Pause replay');

  testWidgets('a replay that breaks off while it plays returns from Pause, '
      'gives the mic back and says the recording is not available', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final c = await pump(tester);
    try {
      await tester.tap(replay());
      await flush(tester);
      expect(audio.resumed, 1, reason: 'the recording plays');
      expect(pause(), findsOneWidget);
      expect(call.released, isEmpty, reason: 'the mic stays shut meanwhile');
      final stopsWhilePlaying = audio.stops;

      audio.breakPlayback();
      await flush(tester);
      expect(pause(), findsNothing);
      expect(replay(), findsOneWidget);
      expect(call.released, [7], reason: 'the mic is handed back');
      expect(notices(c), [l10n.callRecordingUnavailable]);
      expect(audio.stops, greaterThan(stopsWhilePlaying));

      // Replay plays it again from the top.
      await tester.tap(replay());
      await flush(tester);
      expect(audio.resumed, 2);
      audio.completePlayback();
      await flush(tester);
      expect(call.released, [7, 7]);
      expect(notices(c), hasLength(1));
    } finally {
      semantics.dispose();
      await leave(tester);
    }
  });

  testWidgets('a replay that breaks off returns from Pause even when its '
      'player cannot be stopped', (tester) async {
    final semantics = tester.ensureSemantics();
    final c = await pump(tester);
    try {
      await tester.tap(replay());
      await flush(tester);
      expect(pause(), findsOneWidget);

      audio.failStop = true;
      audio.breakPlayback();
      await flush(tester);
      expect(pause(), findsNothing);
      expect(replay(), findsOneWidget);
      expect(call.released, [7]);
      expect(notices(c), [l10n.callRecordingUnavailable]);
    } finally {
      semantics.dispose();
      await leave(tester);
    }
  });

  testWidgets('a replay that fails as it starts says so once, though the '
      'start returned', (tester) async {
    final semantics = tester.ensureSemantics();
    final c = await pump(tester);
    try {
      audio.failOnStart = true;
      await tester.tap(replay());
      await flush(tester);
      expect(audio.resumed, 1);
      expect(replay(), findsOneWidget);
      expect(call.released, [7]);
      expect(notices(c), [l10n.callRecordingUnavailable]);
    } finally {
      semantics.dispose();
      await leave(tester);
    }
  });

  testWidgets('a recording that cannot be opened says so once', (tester) async {
    final semantics = tester.ensureSemantics();
    final c = await pump(tester);
    try {
      audio.failSource = true;
      await tester.tap(replay());
      await flush(tester);
      expect(audio.resumed, 0);
      expect(replay(), findsOneWidget);
      expect(call.released, [7]);
      expect(notices(c), [l10n.callRecordingUnavailable]);
    } finally {
      semantics.dispose();
      await leave(tester);
    }
  });

  group('closed while it plays, the mic is handed back', () {
    // A Replay chip or a turn's feedback taken away mid-clip (the turn
    // re-rendered or scrolled out of the list, the screen staying) gets no
    // completion from its player: the widget's own ScreenOperationScope
    // stops the clip as it goes, and dispose releases the hold again behind
    // it, so the mic comes back whichever runs.

    /// The same screen without the turn.
    Future<void> dropTurn(WidgetTester tester, ProviderContainer c) async {
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const SingleChildScrollView(child: SizedBox()),
          scaffold: true,
        ),
      );
      await flush(tester);
    }

    testWidgets('a replay', (tester) async {
      final semantics = tester.ensureSemantics();
      final c = await pump(tester);
      try {
        await tester.tap(replay());
        await flush(tester);
        expect(audio.resumed, 1, reason: 'the recording plays');
        expect(pause(), findsOneWidget);
        expect(call.released, isEmpty, reason: 'the mic stays shut meanwhile');

        await dropTurn(tester, c);
        expect(call.released, [7], reason: 'the mic is handed back');
      } finally {
        semantics.dispose();
        await leave(tester);
      }
    });

    testWidgets('a word clip of the Pronunciation panel', (tester) async {
      final c = await pump(
        tester,
        turn: const CallTurn(
          id: 'u1',
          role: Role.user,
          text: 'I want a coffee',
          pronCritique: PronCritique(
            score: 78,
            level: CallLevel.intermediate,
            overall: 'Clear and easy to follow.',
            words: [
              PronWordNote(
                word: 'coffee',
                issue: PronIssue.stress,
                detail: 'Stress the first syllable.',
                how: 'Say CO a little louder.',
              ),
            ],
          ),
        ),
      );
      try {
        await tester.tap(find.text(l10n.callPronunciation));
        await flush(tester);
        await tester.tap(find.text(l10n.callPronHearUs));
        await flush(tester);
        expect(words.asked, hasLength(1), reason: 'the word is fetched');
        expect(audio.resumed, 1, reason: 'the word plays');
        expect(call.released, isEmpty, reason: 'the mic stays shut meanwhile');

        await dropTurn(tester, c);
        expect(call.released, [7], reason: 'the mic is handed back');
      } finally {
        await leave(tester);
      }
    });
  });
}
