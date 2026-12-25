import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Tristate;

import 'package:audioplayers_platform_interface/audioplayers_platform_interface.dart';
import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_settings.dart' show CallLevel;
import 'package:buddy/features/call/pronunciation_critic.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/widgets/notification_toast_scope.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'r2_d_call_support.dart' show TestAudio;
import 'support/call_stop_paint.dart';

/// The Replay chip's accessibility semantics must tell the truth about what
/// pressing it does RIGHT NOW: start when idle, pause while playing, resume
/// while paused, and nothing (busy) while the clip loads. A constant "Replay"
/// label announces an action that isn't the one that fires.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeAudioPlatform audio;
  SemanticsHandle? semanticsHandle;
  Directory? supportDir;

  setUpAll(() {
    supportDir = Directory.systemTemp.createTempSync('call_replay_semantics_');
    PathProviderPlatform.instance = _FakePathProvider(supportDir!.path);
  });

  tearDownAll(() {
    try {
      supportDir?.deleteSync(recursive: true);
    } catch (_) {}
  });

  tearDown(() {
    semanticsHandle?.dispose();
    semanticsHandle = null;
  });

  setUp(() {
    audio = _FakeAudioPlatform();
    AudioplayersPlatformInterface.instance = audio;
    GlobalAudioplayersPlatformInterface.instance = _FakeGlobalAudioPlatform();
    // Native turn audio resolves refs against the application-support
    // directory — the play path needs the platform seam faked.
    final audioDir = Directory('${supportDir!.path}/call_audio')
      ..createSync(recursive: true);
    File(
      '${audioDir.path}/fake-turn-u1.wav',
    ).writeAsBytesSync(Uint8List.fromList([0x52, 0x49, 0x46, 0x46]));
  });

  const turn = CallTurn(
    id: 'u1',
    role: Role.user,
    text: 'I want a coffee',
    audioPath: '/tmp/fake-turn-u1.wav',
  );

  Future<void> pump(WidgetTester tester, {CallTurn shown = turn}) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    // Disposed at the end of each test BODY (never in tearDown — the binding
    // verifies handles are gone before tearDown runs).
    semanticsHandle = tester.ensureSemantics();

    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          audioSourceProvider.overrideWithValue(TestAudio()),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (_, child) => NotificationToastScope(child: child!),
          home: Scaffold(
            body: SingleChildScrollView(
              child: RepaintBoundary(
                key: const ValueKey('call-stop-scene'),
                child: CallBubble(turn: shown),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  SemanticsFlags flagsOf(WidgetTester tester, String label) => tester
      .getSemantics(find.bySemanticsLabel(label))
      .getSemanticsData()
      .flagsCollection;

  /// Drains player events and native file existence checks, then rebuilds.
  Future<void> flush(WidgetTester tester) async {
    for (var i = 0; i < 30; i++) {
      await Future<void>.microtask(() {});
    }
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }

  void endSemantics() {
    semanticsHandle?.dispose();
    semanticsHandle = null;
  }

  testWidgets('idle exposes a Replay button action', (tester) async {
    await pump(tester);

    final flags = flagsOf(tester, 'Replay');
    expect(flags.isButton, isTrue, reason: 'it is a button for assistive tech');
    expect(flags.isEnabled, isNot(Tristate.isFalse));
    endSemantics();
  });

  testWidgets('while loading the action is busy, not a second play', (
    tester,
  ) async {
    await pump(tester);
    audio.sourceGate = Completer<void>();

    await tester.tap(find.bySemanticsLabel('Replay'));
    await flush(tester);

    final flags = flagsOf(tester, 'Loading replay…');
    expect(
      flags.isEnabled,
      Tristate.isFalse,
      reason:
          'mid-load there is no action to take — offering "Replay" again '
          'double-plays the clip',
    );
    expect(find.bySemanticsLabel('Replay'), findsNothing);

    audio.sourceGate!.complete();
    await flush(tester);
    expect(
      audio.resumedPlayers,
      isNotEmpty,
      reason: 'releasing the gate finishes the load and starts playback',
    );
    audio.completePlayback();
    await flush(tester);
    endSemantics();
  });

  testWidgets(
    'playing swaps Replay to equal-sized Stop and pause restores it',
    (tester) async {
      await pump(tester);
      final idleRect = tester.getRect(find.bySemanticsLabel('Replay'));

      await tester.tap(find.bySemanticsLabel('Replay'));
      await flush(tester);
      expect(audio.resumedPlayers, isNotEmpty);

      expect(
        find.bySemanticsLabel('Pause replay'),
        findsOneWidget,
        reason:
            'while the recording plays, the tap pauses it — the semantics '
            'must say so',
      );
      expect(find.bySemanticsLabel('Replay'), findsNothing);
      expect(find.text('Stop'), findsOneWidget);
      expect(tester.getRect(find.bySemanticsLabel('Pause replay')), idleRect);
      await expectCallStopPaint(tester, find.text('Stop'));

      await tester.tap(find.bySemanticsLabel('Pause replay'));
      await flush(tester);

      expect(
        find.bySemanticsLabel('Resume replay'),
        findsOneWidget,
        reason: 'paused mid-clip, the tap resumes — not another play-from-top',
      );
      expect(find.text('Stop'), findsNothing);
      expect(tester.getRect(find.bySemanticsLabel('Resume replay')), idleRect);

      // Resume and let it complete so teardown does not hold a live player.
      await tester.tap(find.bySemanticsLabel('Resume replay'));
      await flush(tester);
      expect(audio.resumedPlayers.length, 2);
      audio.completePlayback();
      await flush(tester);
      expect(find.bySemanticsLabel('Replay'), findsOneWidget);
      expect(tester.getRect(find.bySemanticsLabel('Replay')), idleRect);
      endSemantics();
    },
  );
  for (final missing in [true, false]) {
    testWidgets(
      missing
          ? 'missing replay clip shows unavailable notice'
          : 'throwing replay player shows unavailable notice',
      (tester) async {
        await pump(tester);
        if (missing) {
          await tester.runAsync(
            () => File(
              '${supportDir!.path}/call_audio/fake-turn-u1.wav',
            ).delete(),
          );
        } else {
          audio.failResume = true;
        }
        await tester.tap(find.bySemanticsLabel('Replay'));
        await flush(tester);
        expect(
          find.byType(CircularProgressIndicator),
          findsNothing,
          reason: 'a failed replay must not leave an idle progress ticker',
        );
        await tester.pumpAndSettle();
        final l10n = AppLocalizations.of(
          tester.element(find.byType(CallBubble)),
        );
        expect(find.text(l10n.callRecordingUnavailable), findsOneWidget);
        expect(find.bySemanticsLabel('Replay'), findsOneWidget);
        expect(audio.resumedPlayers, isEmpty);
        endSemantics();
      },
    );
  }

  // CALL-41 line 1: opening or closing a feedback panel above a playing
  // Replay leaves it playing, on the same player.
  testWidgets('a playing Replay keeps playing while Pronunciation opens and '
      'closes above it', (tester) async {
    const scored = CallTurn(
      id: 'u1',
      role: Role.user,
      text: 'I want a coffee',
      audioPath: '/tmp/fake-turn-u1.wav',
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
    );
    await pump(tester, shown: scored);
    await tester.tap(find.bySemanticsLabel('Replay'));
    await flush(tester);
    expect(find.bySemanticsLabel('Pause replay'), findsOneWidget);
    final player = audio.lastPlayerId;

    for (var i = 0; i < 2; i++) {
      await tester.tap(find.text('Pronunciation'));
      await flush(tester);
      expect(
        audio.disposedPlayers,
        isEmpty,
        reason: 'the panel must not dispose the playing Replay',
      );
      expect(audio.lastPlayerId, player, reason: 'no new player either');
      expect(find.bySemanticsLabel('Pause replay'), findsOneWidget);
    }

    audio.completePlayback();
    await flush(tester);
    expect(find.bySemanticsLabel('Replay'), findsOneWidget);
    endSemantics();
  });
}

/// Deterministic audioplayers double: replay funnels through [setSourceUrl],
/// which [sourceGate] can hold to keep the button mid-load.
class _FakeAudioPlatform extends AudioplayersPlatformInterface {
  final Map<String, StreamController<AudioEvent>> _events = {};
  final List<String> resumedPlayers = [];
  final List<String> disposedPlayers = [];
  String? lastPlayerId;
  Completer<void>? sourceGate;
  bool failResume = false;

  void completePlayback() {
    _events[lastPlayerId]?.add(
      const AudioEvent(eventType: AudioEventType.complete),
    );
  }

  @override
  Future<void> create(String playerId) async {
    lastPlayerId = playerId;
    _events[playerId] = StreamController<AudioEvent>.broadcast();
  }

  @override
  Future<void> dispose(String playerId) async {
    disposedPlayers.add(playerId);
    await _events.remove(playerId)?.close();
  }

  @override
  Future<void> setSourceUrl(
    String playerId,
    String url, {
    bool? isLocal,
    String? mimeType,
  }) async {
    await sourceGate?.future;
    _events[playerId]?.add(
      const AudioEvent(eventType: AudioEventType.prepared, isPrepared: true),
    );
  }

  @override
  Stream<AudioEvent> getEventStream(String playerId) =>
      _events[playerId]!.stream;

  @override
  Future<void> pause(String playerId) async {}

  @override
  Future<void> resume(String playerId) async {
    if (failResume) throw StateError('player failed');
    resumedPlayers.add(playerId);
  }

  @override
  Future<void> stop(String playerId) async {}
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
  Future<String?> getApplicationSupportPath() async => dir;
}
