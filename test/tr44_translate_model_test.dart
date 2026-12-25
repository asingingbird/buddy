import 'dart:async';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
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

/// TR-44.5 A (owner, 2026-11-25: "change the model only affect the next
/// request, translate should do the same"). Translate already took its
/// model and languages as a run starts; this pins it.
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
    test('TR-44.5: a model or language chosen applies to the next run '
        'only', () async {
      final a = addCard('One');
      final first = controller.translate(a);
      await pumpEventQueue();
      llm.runs.single.result.complete('Un');
      await first;
      expect(entry(a).translation, 'Un');
      final b = addCard('Two');
      final second = controller.translate(b);
      await pumpEventQueue();
      expect(llm.runs, hasLength(2));

      await container.read(translateModelRefProvider.notifier).set('p/n');
      controller.setTarget(TranslateLang.ja);
      await pumpEventQueue();
      expect(llm.runs, hasLength(2), reason: 'nothing is sent again');
      expect(entry(a).translation, 'Un');
      expect(entry(a).phase, TranslatePhase.done);
      llm.runs[1].result.complete('Deux');
      await second;
      expect(llm.runs[1].request.modelRef, 'p/m');
      expect(entry(b).translation, 'Deux');
      expect(entry(b).translationLanguage, isNot(TranslateLang.ja));

      // The next run takes them. Its language goes with its words: until
      // they arrive the card keeps its translation, in its own language
      // (owner, 2026-11-28, TR-01 A).
      final again = controller.translate(a);
      await pumpEventQueue();
      expect(llm.runs, hasLength(3));
      expect(llm.runs[2].request.modelRef, 'p/n');
      expect(entry(a).translation, 'Un');
      expect(entry(a).translationLanguage, isNot(TranslateLang.ja));
      llm.runs[2].result.complete('イチ');
      await again;
      expect(entry(a).translation, 'イチ');
      expect(entry(a).translationLanguage, TranslateLang.ja);
    });
  });
}
