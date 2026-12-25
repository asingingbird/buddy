import 'dart:async';

import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart';
import 'support/l10n_host.dart';

// SQLite and controller work run on the real clock, the UI on the widget
// clock. Never wait for I/O under FakeAsync.
Future<void> _flush(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 50; i++) {
    await tester.runAsync(pumpEventQueue);
    await tester.pump(const Duration(milliseconds: 16));
    if (ready()) return;
  }
  expect(ready(), isTrue, reason: 'expected asynchronous state did not arrive');
}

void main() {
  testWidgets('a streaming tutor reply shows "…", then its partial text, and '
      'offers Hear again only once it is complete', (tester) async {
    final h = CallHarness();
    final reply = StreamController<LlmStreamEvent>();
    h.llm.heldReply = reply.stream;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      h.container.dispose();
      await tester.pump();
      await tester.runAsync(() async {
        await pumpEventQueue();
        await reply.close();
        await h.speech.events.close();
        await h.db.close();
      });
    });
    await tester.runAsync(() async {
      await h.container.read(callGrammarModelRefProvider.notifier).set(null);
      await h.ctl.start();
      await pumpEventQueue();
    });
    await tester.pumpWidget(
      l10nProviderHost(h.container, const CallScreen(), scaffold: true),
    );
    await tester.pump(const Duration(milliseconds: 400));
    final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));

    // The learner's turn starts the composed reply: the LLM streams it, and
    // TTS reads it sentence by sentence.
    h.speech.events.add(const SttFinal('What did you do this weekend?'));
    await _flush(
      tester,
      () => h.state.turns.any(
        (turn) => turn.role == Role.assistant && turn.streaming,
      ),
    );
    final id = h.state.turns.last.id;
    Finder inReply(Finder finder) => find.descendant(
      of: find.byWidgetPredicate(
        (widget) => widget is CallBubble && widget.turn.id == id,
      ),
      matching: finder,
    );

    // No text yet: the bubble holds a placeholder, not a blank line.
    expect(inReply(find.text('…')), findsOneWidget);
    expect(inReply(find.text(l10n.callHearAgain)), findsNothing);

    // Partial text shows as it arrives, in the same bubble, and Hear again
    // waits: it would read half a reply.
    reply.add(const TextDelta('I went hiking'));
    await _flush(
      tester,
      () => inReply(find.text('I went hiking')).evaluate().isNotEmpty,
    );
    expect(inReply(find.text('…')), findsNothing);
    expect(inReply(find.text(l10n.callHearAgain)), findsNothing);
    reply.add(const TextDelta(' with two friends.'));
    await _flush(
      tester,
      () => inReply(
        find.text('I went hiking with two friends.'),
      ).evaluate().isNotEmpty,
    );
    expect(inReply(find.text('I went hiking')), findsNothing);
    expect(inReply(find.text(l10n.callHearAgain)), findsNothing);
    expect(h.state.turns.last.streaming, isTrue);

    // The finished reply keeps its bubble and offers Hear again.
    reply.add(const StreamDone(FinishReason.stop));
    await _flush(
      tester,
      () => inReply(find.text(l10n.callHearAgain)).evaluate().isNotEmpty,
    );
    expect(h.state.turns.last.id, id);
    expect(h.state.turns.last.streaming, isFalse);
    expect(
      inReply(find.text('I went hiking with two friends.')),
      findsOneWidget,
    );
  });
}
