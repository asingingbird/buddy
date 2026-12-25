import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/core/storage_full.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/features/call/call_turn.dart';
import 'package:buddy/features/call/pronunciation_critic.dart';
import 'package:buddy/features/call/turn_audio_seam.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:drift/native.dart' show SqliteException;
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';

import 'r2_d_call_support.dart';

/// SQLite's error for a write on a full disk.
SqliteException _full() => SqliteException(
  extendedResultCode: 13,
  message: 'database or disk is full',
);

/// A call store whose writes fail: every snapshot of a call ([sessions]),
/// or only a turn's pronunciation result ([pronunciation]), with [error].
class _Store extends CallRepo {
  _Store(
    super.db, {
    this.sessions = true,
    this.pronunciation = false,
    Object Function()? error,
  }) : error = error ?? _full,
       super(deleteAudio: (_) async {}, sweepAudio: (_) async {});

  final bool sessions;
  final bool pronunciation;
  final Object Function() error;
  int saves = 0;

  @override
  Future<void> saveSession({
    required String sessionId,
    required String language,
    required List<CallTurn> turns,
    String? topic,
  }) async {
    saves++;
    if (sessions) throw error();
    await super.saveSession(
      sessionId: sessionId,
      language: language,
      turns: turns,
      topic: topic,
    );
  }

  @override
  Future<bool> updateTurnPronunciation(
    String turnId, {
    PronCritique? critique,
    String? error,
    int attempts = 0,
    String? modelRef,
  }) async {
    if (pronunciation) throw this.error();
    return super.updateTurnPronunciation(
      turnId,
      critique: critique,
      error: error,
      attempts: attempts,
      modelRef: modelRef,
    );
  }
}

/// Recordings kept in memory; [saveError] makes every write fail.
class _Clips extends TurnAudioSeam {
  Object? saveError;
  @override
  Future<String?> save(String turnId, List<int> pcm) async {
    if (saveError case final error?) throw error;
    return '$turnId.wav';
  }

  @override
  Future<Uint8List?> read(String audioRef) async => Uint8List(64);

  @override
  Future<void> delete(String audioRef) async {}
}

class _Pron extends CallPronModelRefNotifier {
  @override
  String? build() => 'test/pron';
}

/// CALL-58 B (owner, 2026-11-30): a call whose saves fail says so once, in
/// Chat's place, and goes on; on a full disk (SQLite's "database or disk is
/// full", or a recording's write finding no room) it says "Not enough
/// storage space. Free some space and try again." / “存储空间不足。请释放空间后
/// 重试。”, where it said nothing at all.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final clips = <_Clips>[];

  /// The real controller over [store]: no notice is held back for being
  /// like a recent one, so the call's own once-per-call is what is seen.
  CallHarness harness(
    AppLocalizations l10n, {
    CallRepo Function(AppDatabase db)? store,
    bool pron = false,
  }) {
    final audio = _Clips();
    clips.add(audio);
    return CallHarness(
      l10n: l10n,
      callRepoFactory: store,
      overrides: [
        turnAudioSeamProvider.overrideWithValue(audio),
        notificationDedupeWindowProvider.overrideWithValue(Duration.zero),
        if (pron) callPronModelRefProvider.overrideWith(_Pron.new),
      ],
    );
  }

  List<String> notices(CallHarness h) => [
    for (final n in h.container.read(notificationServiceProvider)) n.message,
  ];

  Future<void> say(CallHarness h, String text, {bool recorded = false}) async {
    h.speech.events.add(
      SttFinal(text, pcm16k: recorded ? List.filled(3200, 1) : null),
    );
    await pumpEventQueue(times: 40);
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    final lang = locale.languageCode;

    test('a call on a full disk says once that storage is full, and goes '
        'on ($lang)', () async {
      late _Store store;
      final h = harness(l10n, store: (db) => store = _Store(db));
      addTearDown(h.dispose);
      await h.ctl.start();
      await pumpEventQueue();
      expect(notices(h), isEmpty);

      await say(h, 'We went hiking at the lake');
      expect(store.saves, greaterThan(0));
      expect(notices(h), [l10n.errorStorageFull]);
      expect(h.state.active, isTrue, reason: 'the call goes on');
      expect(h.state.error, isNull, reason: 'a notice, not an error line');

      await say(h, 'It rained all afternoon');
      final saves = store.saves;
      await h.ctl.endCall();
      await pumpEventQueue();
      expect(store.saves, greaterThan(saves), reason: 'saves keep trying');
      expect(notices(h), [l10n.errorStorageFull], reason: 'once per call');
    });

    test('a call whose save fails another way says Something went wrong '
        '($lang)', () async {
      final h = harness(
        l10n,
        store: (db) => _Store(
          db,
          error: () => SqliteException(
            extendedResultCode: 10,
            message: 'disk I/O error',
          ),
        ),
      );
      addTearDown(h.dispose);
      await h.ctl.start();
      await pumpEventQueue();
      await say(h, 'We went hiking at the lake');
      await say(h, 'It rained all afternoon');
      expect(notices(h), [l10n.errorGeneral]);
    });

    test('a recording that finds the disk full says so, the call itself '
        'saved ($lang)', () async {
      final h = harness(l10n);
      addTearDown(h.dispose);
      // As saveTurnAudioWav tags a write into Buddy's storage.
      clips.last.saveError = StorageWriteFailure(
        const FileSystemException(
          'Cannot write file',
          'call_audio/t.wav',
          OSError('No space left on device', 28),
        ),
        operatingSystem: 'linux',
      );
      await h.ctl.start();
      await pumpEventQueue();
      await say(h, 'We went hiking at the lake', recorded: true);
      await say(h, 'It rained all afternoon', recorded: true);
      expect(notices(h), [l10n.errorStorageFull]);
      final learner = h.state.turns.where((t) => t.role == Role.user);
      expect(learner, hasLength(2));
      expect(learner.every((t) => t.audioPath == null), isTrue);
      await h.ctl.endCall();
      await pumpEventQueue();
      expect(
        await h.container.read(callRepoProvider).listSessions(),
        hasLength(1),
      );
      expect(notices(h), hasLength(1));
    });
  }

  test('each call says it once: a new call on the full disk says it '
      'again', () async {
    final l10n = lookupAppLocalizations(const Locale('en'));
    final h = harness(l10n, store: (db) => _Store(db));
    addTearDown(h.dispose);
    await h.ctl.start();
    await pumpEventQueue();
    await say(h, 'We went hiking at the lake');
    await h.ctl.endCall();
    await pumpEventQueue();
    expect(notices(h), hasLength(1));
    await h.ctl.newSession();
    await pumpEventQueue();
    await say(h, 'Then we cooked dinner');
    expect(notices(h), [l10n.errorStorageFull, l10n.errorStorageFull]);
  });

  // The check's result can't be written (a full disk), so the check's own
  // catch marks it failed and writes that, unguarded: on a full disk the
  // second write escaped the unawaited check. An error escaping it fails
  // this test.
  test('a failed pronunciation check whose failure cannot be written on '
      'a full disk is said, not thrown', () async {
    final l10n = lookupAppLocalizations(const Locale('en'));
    final h = harness(
      l10n,
      store: (db) => _Store(db, sessions: false, pronunciation: true),
      pron: true,
    );
    addTearDown(h.dispose);
    await h.ctl.start();
    await pumpEventQueue();
    await say(h, 'We went hiking at the lake', recorded: true);
    await pumpEventQueue(times: 40);
    final turn = h.state.turns.lastWhere((t) => t.role == Role.user);
    expect(turn.audioPath, isNotNull);
    expect(
      presentStoredError(l10n, turn.pronError!, context: ErrorContext.session),
      l10n.errorStorageFull,
      reason: 'the check failed for want of room, and says so',
    );
    expect(notices(h), [l10n.errorStorageFull]);
  });
}
