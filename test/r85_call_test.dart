import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart' show AppDatabase;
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
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'r2_d_call_support.dart';

Future<void> _settle([int rounds = 12]) async {
  for (var i = 0; i < rounds; i++) {
    await pumpEventQueue();
  }
}

class _Pron extends CallPronModelRefNotifier {
  @override
  String? build() => 'test/pron';
}

/// A recognizer that accepts the one-pass re-decode of a finished turn and
/// never answers it, as an on-device one still decoding does.
class _RedecodeSpeech extends TestSpeech {
  _RedecodeSpeech(super.db);
  @override
  bool rescore(Uint8List pcm16, int requestId) => true;
}

/// Each pronunciation request (the recording's upload).
class _PronLlm extends TestLlm {
  int uploads = 0;
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    if (request.modelRef == 'test/pron') {
      uploads++;
      yield const TextDelta('{"score":90,"words":[]}');
      yield const StreamDone(FinishReason.stop);
      return;
    }
    yield* super.chat(request, cancel: cancel);
  }
}

class _Clips extends TurnAudioSeam {
  @override
  Future<String?> save(String turnId, List<int> pcm) async => '$turnId.wav';
  @override
  Future<Uint8List?> read(String audioRef) async => Uint8List(64);
  @override
  Future<void> delete(String audioRef) async {}
}

/// The real Call controller with a pronunciation model, in a provider scope
/// of its own, as the app's is.
class _Call {
  _Call() {
    speech = _RedecodeSpeech(db);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        settingsRepoProvider.overrideWithValue(SettingsRepo(db)),
        callRepoProvider.overrideWithValue(
          CallRepo(db, deleteAudio: (_) async {}, sweepAudio: (_) async {}),
        ),
        audioSourceProvider.overrideWithValue(TestAudio()),
        speechServiceProvider.overrideWithValue(speech),
        llmServiceProvider.overrideWithValue(llm),
        callReplyModelRefProvider.overrideWith(ReplyRef.new),
        callGrammarModelRefProvider.overrideWith(GrammarRef.new),
        callPronModelRefProvider.overrideWith(_Pron.new),
        turnAudioSeamProvider.overrideWithValue(_Clips()),
      ],
    );
  }
  final db = AppDatabase(NativeDatabase.memory());
  final llm = _PronLlm();
  late final _RedecodeSpeech speech;
  late final ProviderContainer container;
  CallController get ctl => container.read(callProvider.notifier);

  /// Starts a call and says one sentence; returns the call's id.
  Future<String> speak() async {
    await ctl.start();
    await _settle();
    speech.events.add(
      const SttFinal(
        'I visited the village last weekend.',
        pcm16k: [1, 2, 3, 4],
      ),
    );
    await _settle();
    return ctl.currentSessionId!;
  }

  /// Waits out the 3 s bound on the re-decode, and what follows it.
  Future<void> outwaitRedecode() async {
    await Future<void>.delayed(const Duration(milliseconds: 3300));
    await _settle();
  }

  Future<void> close() async {
    await speech.events.close();
    await db.close();
  }
}

/// [body]'s uncaught errors, the first line of each.
Future<List<String>> _errors(Future<void> Function() body) async {
  final errors = <String>[];
  await runZonedGuarded(
    body,
    (e, _) => errors.add(e.toString().split('\n').first),
  );
  return errors;
}

/// CALL-50 line 1: the controller goes with its provider scope (the app's
/// restart after Delete all data or a restore, or its exit) while a turn
/// waits up to 3 s for its re-decode. The check read the controller's state
/// after that and threw "Cannot use the Ref … after it has been disposed".
void main() {
  group('CALL-50 line 1: a turn waiting for its re-decode when the Call '
      'controller is disposed', () {
    test('throws nothing and sends nothing', () async {
      final call = _Call();
      final errors = await _errors(() async {
        await call.speak();
        call.container.dispose();
        await call.outwaitRedecode();
      });
      await call.close();
      expect(errors, isEmpty);
      expect(call.llm.uploads, 0);
    });

    test('nor after its call was deleted', () async {
      final call = _Call();
      final errors = await _errors(() async {
        final id = await call.speak();
        await call.ctl.detachSessionForDeletion(id);
        call.container.dispose();
        await call.outwaitRedecode();
      });
      await call.close();
      expect(errors, isEmpty);
      expect(call.llm.uploads, 0);
    });

    test('nor after the call was stopped', () async {
      final call = _Call();
      final errors = await _errors(() async {
        await call.speak();
        await call.ctl.stop();
        call.container.dispose();
        await call.outwaitRedecode();
      });
      await call.close();
      expect(errors, isEmpty);
      expect(call.llm.uploads, 0);
    });

    test('a controller still alive sends the check after the wait, as '
        'before', () async {
      final call = _Call();
      final errors = await _errors(() async {
        await call.speak();
        expect(call.llm.uploads, 0, reason: 'waiting for the re-decode');
        await call.outwaitRedecode();
        expect(call.llm.uploads, 1);
        await call.ctl.stop();
        await _settle();
        call.container.dispose();
      });
      await call.close();
      expect(errors, isEmpty);
    });
  });
}
