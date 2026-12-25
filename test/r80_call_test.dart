import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/features/call/turn_audio_seam.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'r2_d_call_support.dart';

CallRepo _safeRepo(AppDatabase db) =>
    CallRepo(db, deleteAudio: (_) async {}, sweepAudio: (_) async {});

class _Audio extends TurnAudioSeam {
  @override
  Future<String?> save(String turnId, List<int> pcm) async => '$turnId.wav';
  @override
  Future<Uint8List?> read(String audioRef) async => Uint8List(64);
  @override
  Future<void> delete(String audioRef) async {}
}

class _PronRef extends CallPronModelRefNotifier {
  @override
  String? build() => 'test/pron';
}

class _Llm extends TestLlm {
  final models = <String>[];
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    if (request.modelRef.startsWith('test/pron')) {
      models.add(request.modelRef);
      yield const StreamError(
        LlmError(LlmErrorKind.authInvalid, 'revoked', httpStatus: 401),
      );
      return;
    }
    yield* super.chat(request, cancel: cancel);
  }
}

class _FailingPauseSpeech extends TestSpeech {
  _FailingPauseSpeech(super.db);
  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) {
    listens++;
    return SpeechInputSession(
      events: events.stream,
      stop: () async {},
      cancel: () async {},
      pause: () async => throw StateError('pause failed'),
      resume: () async {},
    );
  }
}

Future<void> _settle([int rounds = 12]) async {
  for (var i = 0; i < rounds; i++) {
    await pumpEventQueue();
  }
}

void main() {
  test('CALL-46 failed capture pause retains the partial endpoint', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final speech = _FailingPauseSpeech(db);
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        settingsRepoProvider.overrideWithValue(SettingsRepo(db)),
        callRepoProvider.overrideWithValue(_safeRepo(db)),
        speechServiceProvider.overrideWithValue(speech),
        llmServiceProvider.overrideWithValue(TestLlm()),
        callReplyModelRefProvider.overrideWith(ReplyRef.new),
        callGrammarModelRefProvider.overrideWith(GrammarRef.new),
      ],
    );
    final call = c.read(callProvider.notifier);
    addTearDown(() async {
      await call.stop();
      c.dispose();
      await speech.events.close();
      await db.close();
    });
    await call.start();
    await _settle();
    speech.events.add(const SttPartial('Sorry, can you'));
    speech.events.add(const SttVoiceActivity(false));
    await _settle();
    expect(await call.beginLocalPlayback(), isNull);
    await Future<void>.delayed(const Duration(milliseconds: 3200));
    await _settle();
    expect(
      c.read(callProvider).turns.where((t) => t.role == Role.user).single.text,
      'Sorry, can you',
    );
  });
  test('CALL-47 paused topic taps neither throw nor speak', () async {
    final h = CallHarness(callRepoFactory: _safeRepo);
    addTearDown(h.dispose);
    await h.ctl.start();
    await _settle();
    h.ctl.pause(hidden: true);
    await _settle();
    final spoken = h.speech.spoken;
    expect(
      () => h.ctl.pickTopic(
        const CallTopic(label: 'Food', opener: 'What do you cook?'),
      ),
      returnsNormally,
    );
    await _settle();
    expect(h.state.phase, CallPhase.paused);
    expect(h.speech.spoken, spoken);
  });
  test(
    'CALL-46 playback holds the partial turn until a fresh silence window after release',
    () async {
      final h = CallHarness(callRepoFactory: _safeRepo);
      addTearDown(h.dispose);
      await h.ctl.start();
      await _settle();
      h.speech.events.add(const SttPartial('Sorry, can you'));
      h.speech.events.add(const SttVoiceActivity(false));
      await _settle();
      final hold = await h.ctl.beginLocalPlayback();
      expect(hold, isNotNull);
      await Future<void>.delayed(const Duration(milliseconds: 3200));
      expect(h.state.turns.where((t) => t.role == Role.user), isEmpty);
      h.ctl.endLocalPlayback(hold!);
      await _settle();
      await Future<void>.delayed(const Duration(milliseconds: 1000));
      expect(h.state.turns.where((t) => t.role == Role.user), isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 2100));
      await _settle();
      expect(
        h.state.turns.where((t) => t.role == Role.user).single.text,
        'Sorry, can you',
      );
    },
  );

  test(
    'REG-287 retry uses the current model and Off sends no recording',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final speech = TestSpeech(db);
      final llm = _Llm();
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          settingsRepoProvider.overrideWithValue(SettingsRepo(db)),
          callRepoProvider.overrideWithValue(_safeRepo(db)),
          speechServiceProvider.overrideWithValue(speech),
          llmServiceProvider.overrideWithValue(llm),
          callReplyModelRefProvider.overrideWith(ReplyRef.new),
          callGrammarModelRefProvider.overrideWith(GrammarRef.new),
          callPronModelRefProvider.overrideWith(_PronRef.new),
          turnAudioSeamProvider.overrideWithValue(_Audio()),
        ],
      );
      final call = c.read(callProvider.notifier);
      addTearDown(() async {
        await call.stop();
        c.dispose();
        await speech.events.close();
        await db.close();
      });
      await call.start();
      await _settle();
      speech.events.add(
        SttFinal('I visit the village.', pcm16k: List.filled(64, 0)),
      );
      await _settle(30);
      final user = c
          .read(callProvider)
          .turns
          .firstWhere((t) => t.role == Role.user);
      expect(llm.models, ['test/pron']);
      await c.read(callPronModelRefProvider.notifier).set('test/pron2');
      await call.retryPronunciation(user.id);
      expect(llm.models, ['test/pron', 'test/pron2']);
      await c.read(callPronModelRefProvider.notifier).set(null);
      await call.retryPronunciation(user.id);
      expect(llm.models, ['test/pron', 'test/pron2']);
      expect(
        c
            .read(callProvider)
            .turns
            .firstWhere((t) => t.id == user.id)
            .pronAttempts,
        2,
      );
    },
  );
}
