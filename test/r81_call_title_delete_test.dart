import 'dart:async';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:flutter_test/flutter_test.dart';
import 'r2_d_call_support.dart';

void main() {
  for (final background in [false, true]) {
    for (final direct in [false, true]) {
      test(
        'XC-66.5 Call title delete background=$background direct=$direct',
        () async {
          final h = CallHarness(
            callRepoFactory: (db) => CallRepo(
              db,
              deleteAudio: (_) async {},
              sweepAudio: (_) async {},
            ),
          );
          addTearDown(h.dispose);
          h.llm.titleGate = Completer<void>();
          await h.ctl.start();
          await pumpEventQueue();
          final id = h.ctl.currentSessionId!;
          for (var i = 0; i < 3; i++) {
            h.speech.events.add(SttFinal('I enjoy cooking meal $i'));
            await pumpEventQueue();
          }
          await h.llm.titleEntered.future.timeout(const Duration(seconds: 5));
          final token = h.llm.calls
              .singleWhere((c) => c.request.maxOutputTokens == 128)
              .cancel!;
          if (background) {
            await h.save('other');
            await h.ctl.loadSession('other');
            expect(
              token.isCancelled,
              isFalse,
              reason: 'Navigation preserves title ownership',
            );
          }
          if (direct) {
            await h.ctl.deleteSession(id);
          } else {
            final detach = h.ctl.detachSessionForDeletion(id);
            expect(
              token.isCancelled,
              isTrue,
              reason: 'Cancelled before pending deletion awaits',
            );
            await detach;
            h.ctl.cancelSessionDeletion(id);
            await h.ctl.loadSession(id);
          }
          expect(token.isCancelled, isTrue);
          h.llm.titleGate!.complete();
          await pumpEventQueue();
          final row = await h.container.read(callRepoProvider).sessionById(id);
          if (direct) {
            expect(row, isNull);
          } else {
            expect(row!.title, isEmpty);
            expect(
              h.llm.titleTurns.where(
                (request) => request.messages
                    .expand((m) => m.parts)
                    .whereType<TextPart>()
                    .any((p) => p.text.contains('I enjoy cooking meal 0')),
              ),
              hasLength(1),
              reason: 'Undo does not resume cancelled title',
            );
          }
        },
      );
    }
  }
}
