import 'dart:async';
import 'dart:convert';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Model extends TranslateModelRefNotifier {
  @override
  String? build() => 'p/m';
}

class _Run {
  _Run(this.request);
  final ChatTurnRequest request;
  final result = Completer<String>();
}

/// A model that streams [partial] at once, then waits for its run's
/// result; a source "fail" fails.
class _Llm implements LlmService {
  final runs = <_Run>[];
  String? partial;

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    final run = _Run(request);
    runs.add(run);
    if (request.messages.last.text == 'fail') {
      yield StreamError(const LlmError(LlmErrorKind.server, 'down'));
      return;
    }
    if (partial case final text?) yield TextDelta(text);
    yield TextDelta(await run.result.future);
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// TR-44.8 A (owner, 2026-11-25): a card still being translated when the
/// history is saved is saved as its Stop leaves it, so a run the app's end
/// cut comes back marked Stopped.
void main() {
  group('runs and history', () {
    late AppDatabase db;
    late ProviderContainer container;
    late _Llm llm;
    late TranslateController controller;

    ProviderContainer host() => ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        translateModelRefProvider.overrideWith(_Model.new),
        llmServiceProvider.overrideWithValue(llm),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.checking()),
        ),
      ],
    );

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      llm = _Llm();
      container = host();
      controller = container.read(translateControllerProvider.notifier);
      await pumpEventQueue();
    });

    tearDown(() async {
      for (final run in llm.runs) {
        if (!run.result.isCompleted) run.result.complete('');
      }
      await pumpEventQueue();
      container.dispose();
      await db.close();
    });

    TranslationEntry entry(String id) => container
        .read(translateControllerProvider)
        .entries
        .firstWhere((entry) => entry.id == id);

    String addCard(String source) {
      controller.addEntry();
      final id = container.read(translateControllerProvider).entries.last.id;
      controller.setSourceText(id, source);
      return id;
    }

    // Translate already took its model and languages as a run starts:
    // choosing a model (Translate's picker only sets it) runs nothing again
    // and leaves a run under way on its own model. Pinned here as the
    // owner's rule.
    test('TR-44.8: a card still being translated is saved as its Stop '
        'leaves it, and comes back so after a relaunch', () async {
      llm.partial = 'Partial';
      final a = addCard('Half');
      final run = controller.translate(a);
      await pumpEventQueue();
      expect(entry(a).translation, 'Partial');
      // Another card's run starts: the history is saved meanwhile.
      final b = addCard('Other');
      final other = controller.translate(b);
      await pumpEventQueue();
      final saved =
          (jsonDecode(
                    (await container
                        .read(settingsRepoProvider)
                        .getString('translate.history'))!,
                  )
                  as List)
              .cast<Map<String, dynamic>>();
      final savedA = saved.firstWhere((row) => row['id'] == a);
      expect(savedA['tgt'], 'Partial');
      expect(savedA['stopped'], isTrue);
      // The app ends here: the runs never finish.
      container.dispose();
      container = host();
      container.read(translateControllerProvider);
      await pumpEventQueue();
      final restored = entry(a);
      expect(restored.translation, 'Partial');
      expect(restored.stopped, isTrue);
      expect(restored.phase, TranslatePhase.idle);
      for (final r in llm.runs) {
        r.result.complete('');
      }
      await Future.wait([run, other]);
    });

    test(
      'TR-44.8: a run that fails is saved as it ended, not Stopped',
      () async {
        final id = addCard('fail');
        await controller.translate(id);
        await pumpEventQueue();
        expect(entry(id).phase, TranslatePhase.error);
        final saved =
            (jsonDecode(
                      (await container
                          .read(settingsRepoProvider)
                          .getString('translate.history'))!,
                    )
                    as List)
                .cast<Map<String, dynamic>>();
        expect(
          saved.firstWhere((row) => row['id'] == id),
          isNot(contains('stopped')),
        );
      },
    );
  });
}
