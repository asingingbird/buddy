import 'dart:async';

import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart';
import 'support/l10n_host.dart';

class _HeldDeleteRepo extends CallRepo {
  _HeldDeleteRepo(super.db);
  final deleting = Completer<void>();
  final entered = Completer<void>();
  bool fail = false;

  @override
  Future<void> deleteSession(String id) async {
    entered.complete();
    await deleting.future;
    if (fail) throw StateError('delete failed');
    await super.deleteSession(id);
  }
}

Finder _row(String title) => find.descendant(
  of: find.descendant(
    of: find.byType(Drawer),
    matching: find.byWidgetPredicate(
      (widget) =>
          widget.key is ValueKey<String> &&
          (widget.key! as ValueKey<String>).value.startsWith(
            'call-history-row:',
          ),
    ),
  ),
  matching: find.text(title),
);

// SQLite and controller teardown run on the real clock, while UI animations
// remain on the widget clock. Never wait for I/O under FakeAsync.
Future<void> _flush(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 50; i++) {
    await tester.runAsync(pumpEventQueue);
    await tester.pump(const Duration(milliseconds: 16));
    if (ready()) return;
  }
  expect(ready(), isTrue, reason: 'expected asynchronous state did not arrive');
}

Future<void> _openHistory(WidgetTester tester, String visibleTitle) async {
  await tester.tap(find.byIcon(Icons.menu));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await _flush(tester, () => _row(visibleTitle).evaluate().isNotEmpty);
}

Future<void> _closeHistory(WidgetTester tester) async {
  Navigator.of(tester.element(find.byType(Drawer))).pop();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _mount(WidgetTester tester, CallHarness h) async {
  await tester.pumpWidget(
    l10nProviderHost(h.container, const CallScreen(), scaffold: true),
  );
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _disposeWidgetHarness(WidgetTester tester, CallHarness h) async {
  await tester.pumpWidget(const SizedBox());
  h.container.dispose();
  await tester.pump();
  await tester.runAsync(() async {
    await pumpEventQueue();
    await h.speech.events.close();
    await h.db.close();
  });
}

/// A History row's Delete, which names its row (XC-50.13).
Finder _deleteRow(AppLocalizations l10n) => find.byWidgetPredicate(
  (w) =>
      w is Tooltip && (w.message ?? '').startsWith(l10n.historyDeleteNamed('')),
);

void main() {
  testWidgets('Undo preserves the partial tutor reply already displayed', (
    tester,
  ) async {
    final h = CallHarness();
    final reply = StreamController<LlmStreamEvent>.broadcast();
    h.llm.heldReply = reply.stream;
    addTearDown(() async {
      await _disposeWidgetHarness(tester, h);
      await tester.runAsync(reply.close);
    });
    await tester.runAsync(() async {
      await h.container.read(callGrammarModelRefProvider.notifier).set(null);
      await h.save('streaming');
      await h.container
          .read(callRepoProvider)
          .setTitle('streaming', 'Streaming');
      await h.ctl.loadSession('streaming');
      await h.ctl.start();
      await pumpEventQueue();
    });
    await _mount(tester, h);
    h.speech.events.add(const SttFinal('Tell me more'));
    await _flush(
      tester,
      () => h.state.turns.any(
        (turn) => turn.role == Role.assistant && turn.streaming,
      ),
    );
    reply.add(const TextDelta('The visible partial reply'));
    await _flush(
      tester,
      () =>
          h.state.turns.last.text == 'The visible partial reply' &&
          find.text('The visible partial reply').evaluate().isNotEmpty,
    );
    expect(h.state.turns.last.streaming, isTrue);
    expect(find.text('The visible partial reply'), findsOneWidget);

    await _openHistory(tester, 'Streaming');
    final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));
    await tester.tap(
      find.descendant(
        of: find.ancestor(
          of: _row('Streaming'),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget.key is ValueKey<String> &&
                (widget.key! as ValueKey<String>).value.startsWith(
                  'call-history-row:',
                ),
          ),
        ),
        matching: _deleteRow(l10n),
      ),
    );
    await _flush(
      tester,
      () => find.text(l10n.actionUndo).evaluate().isNotEmpty,
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(h.state.turns, isEmpty);
    reply.add(const TextDelta(' late text from the retired reply'));
    await tester.tap(find.text(l10n.actionUndo));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await _flush(tester, () => h.ctl.currentSessionId == 'streaming');
    final restored = h.state.turns.last;
    expect(restored.role, Role.assistant);
    expect(restored.text, 'The visible partial reply');
    expect(restored.streaming, isFalse);
    await tester.runAsync(() async {
      final saved = await h.container
          .read(callRepoProvider)
          .loadTurns('streaming');
      expect(saved.last.text, 'The visible partial reply');
      expect(saved.last.streaming, isFalse);
    });
  });

  for (final outcome in ['undo', 'failure', 'success']) {
    testWidgets(
      'reopened History reacts when a non-current deletion settles: $outcome',
      (tester) async {
        late _HeldDeleteRepo repo;
        final h = CallHarness(
          callRepoFactory: (db) => repo = _HeldDeleteRepo(db),
        );
        addTearDown(() async {
          if (!repo.deleting.isCompleted) repo.deleting.complete();
          await _disposeWidgetHarness(tester, h);
        });
        await tester.runAsync(() async {
          await h.save('current');
          await h.save('other');
          await repo.setTitle('current', 'Current');
          await repo.setTitle('other', 'Other');
          await h.ctl.loadSession('current');
        });
        await _mount(tester, h);
        await _openHistory(tester, 'Other');
        final l10n = AppLocalizations.of(
          tester.element(find.byType(CallScreen)),
        );
        await tester.tap(
          find.descendant(
            of: find.ancestor(
              of: _row('Other'),
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget.key is ValueKey<String> &&
                    (widget.key! as ValueKey<String>).value.startsWith(
                      'call-history-row:',
                    ),
              ),
            ),
            matching: _deleteRow(l10n),
          ),
        );
        await _flush(
          tester,
          () => find.text(l10n.actionUndo).evaluate().isNotEmpty,
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(h.ctl.currentSessionId, 'current');
        expect(_row('Other'), findsNothing);
        await _closeHistory(tester);
        await _openHistory(tester, 'Current');
        expect(_row('Other'), findsNothing);

        if (outcome == 'undo') {
          await tester.tap(find.text(l10n.actionUndo));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
        } else {
          repo.fail = outcome == 'failure';
          await tester.pump(const Duration(seconds: 9));
          await tester.pump(const Duration(milliseconds: 400));
          await _flush(tester, () => repo.entered.isCompleted);
          expect(_row('Other'), findsNothing);
          // Reopen once more while the actual repository deletion is held.
          await _closeHistory(tester);
          await _openHistory(tester, 'Current');
          expect(_row('Other'), findsNothing);
          repo.deleting.complete();
        }
        await _flush(tester, () => !h.ctl.pendingDeletionIds.contains('other'));
        if (outcome == 'success') {
          await _flush(tester, () => _row('Current').evaluate().isNotEmpty);
          expect(_row('Other'), findsNothing);
        } else {
          await _flush(tester, () => _row('Other').evaluate().isNotEmpty);
          expect(_row('Other'), findsOneWidget);
        }
        expect(h.ctl.currentSessionId, 'current');
        await tester.runAsync(() async {
          expect(
            await repo.sessionById('other'),
            outcome == 'success' ? isNull : isNotNull,
          );
        });
      },
    );
  }
}
