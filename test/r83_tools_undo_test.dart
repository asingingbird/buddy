import 'dart:async';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// The owner's XC-68.3 A (2026-11-18): a Translate card or a Scribe note
/// deleted while it runs comes back from Undo as its Stop leaves it:
/// Translate's words so far under Stopped; Scribe's Format or Rewrite so far
/// with Stopped, an earlier finished result not marked.

/// Each request a stream the test drives.
class _Llm implements LlmService {
  final streams = <StreamController<LlmStreamEvent>>[];

  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    final stream = StreamController<LlmStreamEvent>();
    streams.add(stream);
    return stream.stream;
  }

  Future<void> started(int count) async {
    for (var i = 0; i < 200 && streams.length < count; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(streams, hasLength(count));
  }

  /// Finishes request [i] with [text].
  Future<void> finish(int i, String text) async {
    streams[i]
      ..add(TextDelta(text))
      ..add(const StreamDone(FinishReason.stop));
    await streams[i].close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Speech implements SpeechService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Model extends TranslateModelRefNotifier {
  @override
  String? build() => 'p/m';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late _Llm llm;
  late ProviderContainer c;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    llm = _Llm();
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        settingsRepoProvider.overrideWithValue(SettingsRepo(db)),
        llmServiceProvider.overrideWithValue(llm),
        translateModelRefProvider.overrideWith(_Model.new),
        speechServiceProvider.overrideWithValue(_Speech()),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.checking()),
        ),
      ],
    );
    c.read(notificationServiceProvider);
    await pumpEventQueue();
  });
  tearDown(() async {
    for (final s in llm.streams) {
      if (!s.isClosed) await s.close();
    }
    c.dispose();
    await db.close();
  });

  /// Presses the removal toast's Undo.
  Future<void> undo() async {
    await pumpEventQueue();
    final toast = c.read(notificationServiceProvider.notifier).pendingToast!;
    expect(toast.action!.label, 'Undo');
    toast.action!.onPressed();
    toast.complete(ToastDismissReason.action);
    await pumpEventQueue();
  }

  group('Translate', () {
    test('a card deleted while it runs comes back with its words so far, '
        'Stopped, as its Stop leaves it', () async {
      final ctl = c.read(translateControllerProvider.notifier);
      await pumpEventQueue();
      ctl.setSourceText('initial', 'Hello, how are you today?');
      final run = ctl.translate('initial');
      await llm.started(1);
      llm.streams.single.add(const TextDelta('Hola, ¿cómo'));
      await pumpEventQueue();
      ctl.deleteEntry('initial');
      expect(
        c
            .read(translateControllerProvider)
            .entries
            .any((e) => e.id == 'initial'),
        isFalse,
      );
      // The deleted run's request ends; Undo never restarts it.
      llm.streams.single.add(const TextDelta(' estás?'));
      await llm.streams.single.close();
      await run;
      await undo();
      final entry = c
          .read(translateControllerProvider)
          .entries
          .singleWhere((e) => e.id == 'initial');
      expect(
        (entry.phase, entry.stopped, entry.translation, entry.error),
        (TranslatePhase.idle, true, 'Hola, ¿cómo', null),
      );
      expect(llm.streams, hasLength(1), reason: 'Undo restarts nothing');
    });

    test('a finished card comes back as it was, unmarked', () async {
      final ctl = c.read(translateControllerProvider.notifier);
      await pumpEventQueue();
      ctl.setSourceText('initial', 'Hello');
      final run = ctl.translate('initial');
      await llm.started(1);
      await llm.finish(0, 'Hola');
      await run;
      ctl.deleteEntry('initial');
      await undo();
      final entry = c
          .read(translateControllerProvider)
          .entries
          .singleWhere((e) => e.id == 'initial');
      expect(
        (entry.phase, entry.stopped, entry.translation),
        (TranslatePhase.done, false, 'Hola'),
      );
    });
  });

  group('Scribe', () {
    Future<String> note(ScribeMode mode) async {
      await c.read(scribeModelProvider.notifier).set('p/m');
      final ctl = c.read(scribeControllerProvider.notifier);
      // Saved notes load first.
      await pumpEventQueue(times: 50);
      final id = c.read(scribeControllerProvider).entries.first.id;
      ctl.setInput(id, 'Meeting notes: the meeting moved to Thursday.');
      ctl.setMode(id, mode);
      return id;
    }

    ScribeEntry entry(String id) =>
        c.read(scribeControllerProvider).entries.singleWhere((e) => e.id == id);

    for (final mode in [ScribeMode.format, ScribeMode.rewrite]) {
      test('${mode.name} deleted while it runs comes back with its result '
          'so far, Stopped', () async {
        final id = await note(mode);
        final ctl = c.read(scribeControllerProvider.notifier);
        final run = ctl.run(id);
        await llm.started(1);
        llm.streams.single.add(const TextDelta('## Meeting notes\n\n- Thurs'));
        await pumpEventQueue();
        ctl.removeEntry(id);
        await llm.streams.single.close();
        await run;
        await undo();
        final back = entry(id);
        expect(back.phase, ScribePhase.stopped);
        expect(back.output, '## Meeting notes\n\n- Thurs');
        expect(back.error, isNull);
        expect(back.status, isNull);
        expect(llm.streams, hasLength(1), reason: 'Undo restarts nothing');
      });

      test('${mode.name}: an earlier, finished result deleted before the new '
          'run wrote anything comes back as it was, not marked', () async {
        final id = await note(mode);
        final ctl = c.read(scribeControllerProvider.notifier);
        final first = ctl.run(id);
        await llm.started(1);
        await llm.finish(0, '## Earlier result');
        await first;
        expect(entry(id).phase, ScribePhase.done);
        final second = ctl.run(id);
        await llm.started(2);
        ctl.removeEntry(id);
        await llm.streams[1].close();
        await second;
        await undo();
        final back = entry(id);
        expect(back.phase, ScribePhase.done);
        expect(back.output, '## Earlier result');
      });
    }

    test('an earlier result cut at the token limit comes back with its '
        'warning, as it was', () async {
      final id = await note(ScribeMode.format);
      final ctl = c.read(scribeControllerProvider.notifier);
      final first = ctl.run(id);
      await llm.started(1);
      llm.streams[0]
        ..add(const TextDelta('## Earlier, cut'))
        ..add(const StreamDone(FinishReason.length));
      await llm.streams[0].close();
      await first;
      expect(
        (entry(id).phase, entry(id).finishReason),
        (ScribePhase.error, FinishReason.length),
      );
      final second = ctl.run(id);
      await llm.started(2);
      ctl.removeEntry(id);
      await llm.streams[1].close();
      await second;
      await undo();
      final back = entry(id);
      expect(
        (back.phase, back.finishReason, back.output),
        (ScribePhase.error, FinishReason.length, '## Earlier, cut'),
      );
    });

    test(
      'an earlier failed run comes back with its error, as it was',
      () async {
        final id = await note(ScribeMode.format);
        final ctl = c.read(scribeControllerProvider.notifier);
        final first = ctl.run(id);
        await llm.started(1);
        await llm.finish(0, '## Earlier result');
        await first;
        final second = ctl.run(id);
        await llm.started(2);
        llm.streams[1].add(
          const StreamError(LlmError(LlmErrorKind.network, 'offline')),
        );
        await llm.streams[1].close();
        await second;
        final failed = entry(id);
        expect(failed.phase, ScribePhase.error);
        expect(failed.error, isNotNull);
        final third = ctl.run(id);
        await llm.started(3);
        ctl.removeEntry(id);
        await llm.streams[2].close();
        await third;
        await undo();
        final back = entry(id);
        expect(
          (back.phase, back.error, back.llmError?.kind, back.output),
          (
            ScribePhase.error,
            failed.error,
            LlmErrorKind.network,
            '## Earlier result',
          ),
        );
      },
    );

    test('a summary (shown only once whole) deleted while it runs puts its '
        'earlier summary back as it was, not marked', () async {
      final id = await note(ScribeMode.summarize);
      final ctl = c.read(scribeControllerProvider.notifier);
      final first = ctl.run(id);
      await llm.started(1);
      await llm.finish(
        0,
        '{"tldr": "The meeting moved to Thursday.", "key_points": '
        '["Thursday"], "action_items": []}',
      );
      await first;
      expect(entry(id).phase, ScribePhase.done);
      expect(entry(id).summary?.tldr, 'The meeting moved to Thursday.');
      final second = ctl.run(id);
      await llm.started(2);
      llm.streams[1].add(const TextDelta('{"tldr": "Half'));
      await pumpEventQueue();
      ctl.removeEntry(id);
      await llm.streams[1].close();
      await second;
      await undo();
      final back = entry(id);
      expect(back.phase, ScribePhase.done);
      expect(back.summary?.tldr, 'The meeting moved to Thursday.');
    });

    test('a first run deleted before it wrote anything shows nothing, as '
        'its Stop leaves it', () async {
      final id = await note(ScribeMode.format);
      final ctl = c.read(scribeControllerProvider.notifier);
      final run = ctl.run(id);
      await llm.started(1);
      ctl.removeEntry(id);
      await llm.streams.single.close();
      await run;
      await undo();
      final back = entry(id);
      expect(back.hasOutput, isFalse);
      expect(back.error, isNull);
      expect(back.phase, isNot(ScribePhase.working));
    });
  });
}
