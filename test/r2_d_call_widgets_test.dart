import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart' show ProviderKind, Role;
import 'package:buddy/domain/speech/speech.dart' show SttFinal;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/models/model_picker_sheet.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart';
import 'support/idle_call_speech.dart';
import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _HeldDeleteRepo extends CallRepo {
  _HeldDeleteRepo(super.db);
  final deleting = Completer<void>();
  bool fail = false;
  @override
  Future<void> deleteSession(String id) async {
    await deleting.future;
    if (fail) throw StateError('delete failed');
    await super.deleteSession(id);
  }
}

void main() {
  for (final vendor in ['openai', 'elevenlabs', 'deepgram']) {
    testWidgets('Call cloud $vendor speed exposes only supported range', (
      tester,
    ) async {
      final h = CallHarness();
      h.speech.cloudTtsOverride = true;
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(h.dispose);
      });
      await tester.binding.setSurfaceSize(const Size(600, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.runAsync(() async {
        await h.container
            .read(providerRepoProvider)
            .upsertProvider(
              ent.Provider(
                id: 'voice',
                name: 'Voice',
                kind: ProviderKind.openAiCompatible,
                baseUrl: 'https://voice.example',
                keyRef: 'voice.key',
                extraHeaders: {'x-voice-vendor': vendor},
              ),
            );
        await h.container
            .read(settingsRepoProvider)
            .setString('voice.tts.readaloud.model', 'voice/model');
        await h.speech.setCallTtsSpeedPref(1.5);
        // A completed history turn keeps the options scene idle: this test
        // exercises vendor speed preferences, not a background grammar review.
        await h.container
            .read(callRepoProvider)
            .saveSession(
              sessionId: 'speed-options',
              language: 'en',
              turns: const [
                CallTurn(
                  id: 'speed-user',
                  role: Role.user,
                  text: 'Speed options',
                  reviewed: true,
                ),
              ],
            );
        await h.ctl.loadSession('speed-options');
      });
      await tester.pumpWidget(
        l10nProviderHost(h.container, const CallScreen(), scaffold: true),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await settleIdleCall(tester, h.container);
      final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));
      await tester.tap(find.text(l10n.chatOptions));
      await tester.pump(const Duration(milliseconds: 400));
      await settleIdleCall(tester, h.container);
      await tester.tap(find.text(l10n.callSpeed));
      await settleIdleCall(tester, h.container);
      final expectedCopy = vendor == 'deepgram'
          ? l10n.callSpeedUnavailable
          : l10n.callSpeedDisplay(vendor == 'elevenlabs' ? '1.20' : '1.50');
      // Native SQLite completions do not count as scheduled Flutter frames.
      // Wait for the saved value/vendor to reach the sheet, not just its slide.
      for (
        var i = 0;
        i < 50 && find.text(expectedCopy).evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(pumpEventQueue);
        await tester.pump();
      }
      expect(find.text(expectedCopy), findsOneWidget);
      if (vendor == 'deepgram') {
        expect(find.byType(Slider), findsNothing);
        expect(find.text(l10n.callSpeedUnavailable), findsOneWidget);
      } else {
        final slider = tester.widget<Slider>(find.byType(Slider));
        expect(slider.min, vendor == 'elevenlabs' ? 0.7 : 0.5);
        expect(slider.max, vendor == 'elevenlabs' ? 1.2 : 2.0);
        expect(slider.value, vendor == 'elevenlabs' ? 1.2 : 1.5);
        slider.onChanged!(1.0);
        slider.onChangeEnd!(1.0);
        await tester.runAsync(pumpEventQueue);
        expect(await tester.runAsync(h.speech.callTtsSpeedPref), 1.0);
      }
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final scenario in [
    'untouched',
    'closed',
    'paused',
    'muted',
    'newer',
    'failure',
  ]) {
    final undo = scenario != 'failure';
    final newer = scenario == 'newer';
    testWidgets(
      newer
          ? 'History Undo keeps a newer live call and restores the old row'
          : scenario == 'paused' || scenario == 'muted'
          ? 'REG196 History Undo restores the detached open call once $scenario'
          : undo
          ? 'History Undo restores the detached open call ($scenario drawer)'
          : 'History keeps deleting row hidden and restores it on failure',
      (tester) async {
        late _HeldDeleteRepo repo;
        final h = CallHarness(
          callRepoFactory: (db) => repo = _HeldDeleteRepo(db),
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox());
          if (!repo.deleting.isCompleted) repo.deleting.complete();
          await tester.runAsync(pumpEventQueue);
          h.container.dispose();
          await tester.pump();
          await tester.runAsync(h.db.close);
        });
        await tester.runAsync(() async {
          await h.save('original');
          await repo.setTitle('original', 'Original');
          await h.ctl.loadSession('original');
        });
        await tester.pumpWidget(
          l10nProviderHost(h.container, const CallScreen(), scaffold: true),
        );
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.byIcon(Icons.menu));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.runAsync(pumpEventQueue);
        await tester.pump();
        final l10n = AppLocalizations.of(
          tester.element(find.byType(CallScreen)),
        );
        final rows = find.descendant(
          of: find.byType(Drawer),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget.key is ValueKey<String> &&
                (widget.key! as ValueKey<String>).value.startsWith(
                  'call-history-row:',
                ),
          ),
        );
        for (
          var i = 0;
          i < 50 &&
              find
                  .descendant(of: rows, matching: find.text('Original'))
                  .evaluate()
                  .isEmpty;
          i++
        ) {
          await tester.runAsync(pumpEventQueue);
          await tester.pump();
        }
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: rows, matching: find.text('Original')),
          findsOneWidget,
        );
        await tester.tap(
          find.descendant(
            of: rows,
            // A row's Delete names it (XC-50.13).
            matching: findTooltip(l10n.historyDeleteNamed('Original')),
          ),
        );
        await tester.runAsync(pumpEventQueue);
        await tester.pump();
        for (
          var i = 0;
          i < 50 && find.text(l10n.actionUndo).evaluate().isEmpty;
          i++
        ) {
          await tester.runAsync(pumpEventQueue);
          await tester.pump();
        }
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
        expect(h.ctl.currentSessionId, isNull);
        expect(h.state.turns, isEmpty);
        expect(
          find.descendant(of: rows, matching: find.text('Original')),
          findsNothing,
        );
        if (undo) {
          String? replacementId;
          if (newer) {
            var started = false;
            await tester.runAsync(() async {
              unawaited(h.ctl.start().then((_) => started = true));
            });
            for (var i = 0; i < 50 && !started; i++) {
              await tester.runAsync(pumpEventQueue);
              await tester.pump();
            }
            expect(started, isTrue, reason: 'replacement call did not start');
            await tester.runAsync(() async {
              h.speech.events.add(
                const SttFinal('This belongs to the new call'),
              );
              await pumpEventQueue();
            });
            await tester.pump();
            replacementId = h.ctl.currentSessionId;
            expect(replacementId, isNotNull);
            expect(h.state.active, isTrue);
          }
          if (scenario == 'closed') {
            tester
                .state<ScaffoldState>(
                  find
                      .descendant(
                        of: find.byType(CallScreen),
                        matching: find.byType(Scaffold),
                      )
                      .first,
                )
                .closeDrawer();
            await tester.pump(const Duration(milliseconds: 400));
          }
          // Hiding the app pauses Call and opening Options mutes it; neither
          // replaces the empty call the delete left.
          if (scenario == 'paused') h.ctl.pause();
          if (scenario == 'muted') h.ctl.mute();
          await tester.tap(find.text(l10n.actionUndo));
          await tester.pump(const Duration(milliseconds: 300));
          await tester.pump(const Duration(milliseconds: 300));
          await tester.runAsync(pumpEventQueue);
          await tester.pump();
          if (newer) {
            expect(h.ctl.currentSessionId, replacementId);
            expect(h.state.active, isTrue);
            expect(
              h.state.turns.any((t) => t.text.contains('This belongs')),
              isTrue,
            );
          }
        } else {
          repo.fail = true;
          await tester.pump(const Duration(seconds: 9));
          await tester.pump(const Duration(milliseconds: 300));
          await tester.runAsync(pumpEventQueue);
          await tester.pump();
          expect(
            find.descendant(of: rows, matching: find.text('Original')),
            findsNothing,
          );
          repo.deleting.complete();
          await tester.runAsync(pumpEventQueue);
          await tester.pump();
          await tester.pumpAndSettle();
          expect(find.textContaining('delete failed'), findsNothing);
          // REG-156: a delayed history deletion failure names the action.
          expect(find.text(l10n.removalHistoryFailed), findsOneWidget);
        }
        if (scenario == 'closed') {
          await tester.tap(find.byIcon(Icons.menu));
          await tester.pump(const Duration(milliseconds: 400));
        }
        for (
          var i = 0;
          i < 50 &&
              ((undo && !newer && h.ctl.currentSessionId != 'original') ||
                  find
                      .descendant(of: rows, matching: find.text('Original'))
                      .evaluate()
                      .isEmpty);
          i++
        ) {
          await tester.runAsync(pumpEventQueue);
          await tester.pump();
        }
        if (!newer) expect(h.ctl.currentSessionId, undo ? 'original' : isNull);
        expect(
          find.descendant(of: rows, matching: find.text('Original')),
          findsOneWidget,
        );
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  // Read speaks the learner's own sentence as well as the tutor's reply, so
  // its failure doesn't say "the reply" (coordinator's reading of owner
  // requests 2026-11-14 item 2, row 37).
  for (final (role, locale) in const [
    (Role.user, Locale('zh')),
    (Role.assistant, Locale('en')),
  ]) {
    testWidgets('Read on a ${role.name} turn wraps voice errors in '
        '${locale.languageCode} UI copy that names no reply', (tester) async {
      final h = CallHarness();
      h.speech.ttsError = 'engine unavailable';
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        h.container.dispose();
        await tester.pump();
        await tester.runAsync(h.db.close);
      });
      await tester.pumpWidget(
        l10nProviderHost(
          h.container,
          CallBubble(
            turn: CallTurn(id: 'read', role: role, text: 'Hello'),
          ),
          locale: locale,
          scaffold: true,
        ),
      );
      await tester.pump();
      final l10n = AppLocalizations.of(tester.element(find.byType(CallBubble)));
      await tester.tap(
        find.text(
          role == Role.user ? l10n.callHearCorrect : l10n.callHearAgain,
        ),
      );
      await tester.runAsync(pumpEventQueue);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(
        find.text(l10n.callErrorReadAloudFailed(l10n.errorGeneral)),
        findsOneWidget,
      );
      expect(find.text('engine unavailable'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('Call History searches titles and untitled rows', (tester) async {
    final h = CallHarness();
    addTearDown(() async {
      h.container.dispose();
      await h.db.close();
    });
    await tester.runAsync(() async {
      await h.save('cooking');
      await h.save('travel');
      await h.save('untitled');
      await h.container.read(callRepoProvider).setTitle('cooking', 'Cooking');
      await h.container.read(callRepoProvider).setTitle('travel', 'Travel');
      await h.ctl.loadSession('cooking');
    });
    await tester.pumpWidget(
      l10nProviderHost(h.container, const CallScreen(), scaffold: true),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.runAsync(() async {
      await tester.tap(find.byIcon(Icons.menu));
      await tester.pump(const Duration(milliseconds: 400));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump(const Duration(milliseconds: 400));
    await tester.runAsync(pumpEventQueue);
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 1));
    });
    await tester.pump();
    expect(find.byType(HistorySearchField), findsOneWidget);
    await tester.enterText(
      find.descendant(
        of: find.byType(HistorySearchField),
        matching: find.byType(TextField),
      ),
      'cooking',
    );
    await tester.pump();
    final drawerRows = find.descendant(
      of: find.byType(Drawer),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget.key is ValueKey<String> &&
            (widget.key! as ValueKey<String>).value.startsWith(
              'call-history-row:',
            ),
      ),
    );
    expect(
      find.descendant(of: drawerRows, matching: find.text('Travel')),
      findsNothing,
    );
    expect(
      find.descendant(of: drawerRows, matching: find.text('Cooking')),
      findsOneWidget,
    );
    await tester.enterText(
      find.descendant(
        of: find.byType(HistorySearchField),
        matching: find.byType(TextField),
      ),
      'absent',
    );
    await tester.pump();
    final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));
    expect(find.text(l10n.historyNoMatches), findsOneWidget);
    await tester.enterText(
      find.descendant(
        of: find.byType(HistorySearchField),
        matching: find.byType(TextField),
      ),
      l10n.commonUntitled,
    );
    await tester.pump();
    expect(
      find.descendant(of: drawerRows, matching: find.text(l10n.commonUntitled)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: drawerRows, matching: find.text('Cooking')),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('hide pauses Call and focus loss alone does not pause', (
    tester,
  ) async {
    final h = CallHarness();
    addTearDown(() async {
      h.container.dispose();
      await h.db.close();
    });
    await tester.runAsync(() async {
      await h.ctl.start();
      await pumpEventQueue();
    });
    await tester.pumpWidget(
      l10nProviderHost(h.container, const CallScreen(), scaffold: true),
    );
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(h.state.phase, isNot(CallPhase.paused));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    expect(h.state.phase, CallPhase.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(h.state.phase, CallPhase.paused);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'REG196 app return resumes an idle History review only while Call shows',
    (tester) async {
      final h = CallHarness();
      addTearDown(() async {
        if (h.llm.grammarGate?.isCompleted == false) {
          h.llm.grammarGate!.complete();
        }
        h.container.dispose();
        await h.db.close();
      });
      Future<void> settle(bool Function() done) async {
        for (var i = 0; i < 50 && !done(); i++) {
          await tester.runAsync(pumpEventQueue);
          await tester.pump();
        }
      }

      Future<void> show(bool visible) async {
        await tester.pumpWidget(
          l10nProviderHost(
            h.container,
            TickerMode(enabled: visible, child: const CallScreen()),
            scaffold: true,
          ),
        );
        await tester.pump();
      }

      await tester.runAsync(() async {
        await h.save('original');
        h.llm.grammarGate = Completer<void>();
        await h.ctl.loadSession('original');
      });
      await show(true);
      await settle(() => h.llm.grammarRequests == 1);
      expect(h.llm.grammarRequests, 1);
      // Switching to another tab pauses Call, cancelling the review pass.
      await show(false);
      await settle(() => !h.state.reviewing);
      h.llm.grammarGate!.complete();
      h.llm.grammarGate = null;
      await tester.runAsync(pumpEventQueue);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.runAsync(pumpEventQueue);
      await tester.pump();
      expect(h.llm.grammarRequests, 1);
      expect(h.state.turns.single.reviewed, isFalse);
      // Returning to the Call tab resumes the review.
      await show(true);
      await settle(() => h.state.turns.single.reviewed);
      expect(h.llm.grammarRequests, 2);
      expect(h.state.turns.single.reviewed, isTrue);
      expect(h.speech.listens, 0);
    },
  );
  testWidgets('REG-219 leaving a pushed Call page pauses it and reopening '
      'resumes it', (tester) async {
    final h = CallHarness();
    addTearDown(() async {
      h.container.dispose();
      await h.db.close();
    });
    Future<void> settle(bool Function() done) async {
      for (var i = 0; i < 50 && !done(); i++) {
        await tester.runAsync(pumpEventQueue);
        await tester.pump();
      }
    }

    // A Call page pushed over Tools: leaving it disposes the screen while the
    // app's provider scope stays.
    await tester.pumpWidget(
      l10nProviderHost(h.container, const SizedBox(), scaffold: true),
    );
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    // A listening call animates, so the route transitions are pumped through.
    Future<void> transition() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    Future<void> open() async {
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(builder: (_) => const CallScreen()),
        ),
      );
      await transition();
    }

    Future<void> leave() async {
      navigator.pop();
      await transition();
      expect(tester.takeException(), isNull);
      await settle(() => h.state.phase == CallPhase.paused);
    }

    await open();
    await settle(() => h.state.phase == CallPhase.listening);
    expect(h.state.phase, CallPhase.listening);
    expect(h.speech.listens, 1);
    await leave();
    expect(h.state.phase, CallPhase.paused);
    expect(h.speech.cancelledInputs, 1, reason: 'the microphone is closed');
    await open();
    await settle(() => h.speech.listens == 2);
    expect(h.state.phase, CallPhase.listening);
    expect(h.speech.listens, 2);
    await leave();
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('REG-233.5 reopening a pushed Call page resumes an interrupted '
      'History review', (tester) async {
    final h = CallHarness();
    addTearDown(() async {
      if (h.llm.grammarGate?.isCompleted == false) {
        h.llm.grammarGate!.complete();
      }
      h.container.dispose();
      await h.db.close();
    });
    Future<void> settle(bool Function() done) async {
      for (var i = 0; i < 50 && !done(); i++) {
        await tester.runAsync(pumpEventQueue);
        await tester.pump();
      }
    }

    await tester.pumpWidget(
      l10nProviderHost(h.container, const SizedBox(), scaffold: true),
    );
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    Future<void> open() async {
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(builder: (_) => const CallScreen()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    await tester.runAsync(() async {
      await h.save('original');
      h.llm.grammarGate = Completer<void>();
      await h.ctl.loadSession('original');
    });
    await open();
    await settle(() => h.llm.grammarRequests == 1);
    expect(h.llm.grammarRequests, 1);
    // Leaving the page pauses Call, cancelling the review pass.
    navigator.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await settle(() => !h.state.reviewing);
    expect(h.state.reviewing, isFalse);
    h.llm.grammarGate!.complete();
    h.llm.grammarGate = null;
    await tester.runAsync(pumpEventQueue);
    expect(h.state.turns.single.reviewed, isFalse);
    await open();
    await settle(() => h.state.turns.single.reviewed);
    expect(h.llm.grammarRequests, 2);
    expect(h.state.turns.single.reviewed, isTrue);
    expect(h.speech.listens, 0, reason: "History's microphone stays closed");
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('CALL-32.2 a Call page reopened after a hide keeps the call '
      'paused until a tap', (tester) async {
    final h = CallHarness();
    addTearDown(() async {
      h.container.dispose();
      await h.db.close();
    });
    Future<void> settle(bool Function() done) async {
      for (var i = 0; i < 50 && !done(); i++) {
        await tester.runAsync(pumpEventQueue);
        await tester.pump();
      }
    }

    Future<void> lifecycle(List<AppLifecycleState> states) async {
      states.forEach(tester.binding.handleAppLifecycleStateChanged);
      await tester.pump();
    }

    await tester.pumpWidget(
      l10nProviderHost(h.container, const SizedBox(), scaffold: true),
    );
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    Future<void> transition() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    Future<void> open() async {
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(builder: (_) => const CallScreen()),
        ),
      );
      await transition();
    }

    await open();
    await settle(() => h.state.phase == CallPhase.listening);
    expect(h.speech.listens, 1);
    // Hiding Buddy pauses the call, and showing it again leaves it paused.
    await lifecycle([AppLifecycleState.inactive, AppLifecycleState.hidden]);
    expect(h.state.phase, CallPhase.paused);
    await lifecycle([AppLifecycleState.inactive, AppLifecycleState.resumed]);
    // Closing the page and opening it again from Tools shows it paused too.
    navigator.pop();
    await transition();
    await open();
    await settle(() => h.speech.listens > 1);
    expect(h.state.phase, CallPhase.paused);
    expect(h.speech.listens, 1, reason: 'the microphone waits for a tap');
    await tester.tap(findTooltip('Tap to resume'));
    await settle(() => h.state.phase == CallPhase.listening);
    expect(h.state.phase, CallPhase.listening);
    expect(h.speech.listens, 2);
    navigator.pop();
    await transition();
    await settle(() => h.state.phase == CallPhase.paused);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('CALL-32.3 a call left paused on its page and then hidden waits '
      'for a tap when the page opens again', (tester) async {
    final h = CallHarness();
    addTearDown(() async {
      h.container.dispose();
      await h.db.close();
    });
    Future<void> settle(bool Function() done) async {
      for (var i = 0; i < 50 && !done(); i++) {
        await tester.runAsync(pumpEventQueue);
        await tester.pump();
      }
    }

    Future<void> lifecycle(List<AppLifecycleState> states) async {
      states.forEach(tester.binding.handleAppLifecycleStateChanged);
      await tester.pump();
    }

    await tester.pumpWidget(
      l10nProviderHost(h.container, const SizedBox(), scaffold: true),
    );
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    Future<void> transition() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    Future<void> open() async {
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(builder: (_) => const CallScreen()),
        ),
      );
      await transition();
    }

    await open();
    await settle(() => h.state.phase == CallPhase.listening);
    expect(h.speech.listens, 1);
    // Leaving the page pauses the call; no Call screen is left to see a hide.
    navigator.pop();
    await transition();
    await settle(() => h.state.phase == CallPhase.paused);
    expect(h.state.phase, CallPhase.paused);
    await lifecycle([AppLifecycleState.inactive, AppLifecycleState.hidden]);
    await lifecycle([AppLifecycleState.inactive, AppLifecycleState.resumed]);
    await open();
    await settle(() => h.speech.listens > 1);
    expect(h.state.phase, CallPhase.paused);
    expect(h.speech.listens, 1, reason: 'the microphone waits for a tap');
    await tester.tap(findTooltip('Tap to resume'));
    await settle(() => h.state.phase == CallPhase.listening);
    expect(h.state.phase, CallPhase.listening);
    expect(h.speech.listens, 2);
    navigator.pop();
    await transition();
    await settle(() => h.state.phase == CallPhase.paused);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('CALL-32.2 a call started after a hide resumes on its tab, as '
      'one leaving the tab paused does', (tester) async {
    final h = CallHarness();
    addTearDown(() async {
      h.container.dispose();
      await h.db.close();
    });
    Future<void> settle(bool Function() done) async {
      for (var i = 0; i < 50 && !done(); i++) {
        await tester.runAsync(pumpEventQueue);
        await tester.pump();
      }
    }

    Future<void> show(bool visible) async {
      await tester.pumpWidget(
        l10nProviderHost(
          h.container,
          TickerMode(enabled: visible, child: const CallScreen()),
          scaffold: true,
        ),
      );
      await tester.pump();
    }

    await show(true);
    await settle(() => h.state.phase == CallPhase.listening);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(h.state.phase, CallPhase.paused);
    // History's New starts another call; the hide paused the one before it.
    final hidePaused = h.speech.listens;
    unawaited(h.ctl.newSession());
    await settle(() => h.speech.listens > hidePaused);
    expect(h.state.phase, CallPhase.listening);
    final listens = h.speech.listens;
    await show(false);
    await settle(() => h.state.phase == CallPhase.paused);
    await show(true);
    await settle(() => h.state.phase == CallPhase.listening);
    expect(h.state.phase, CallPhase.listening);
    expect(h.speech.listens, listens + 1);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('the pronunciation picker offers only audio-input models', (
    tester,
  ) async {
    final h = CallHarness();
    addTearDown(() async {
      h.container.dispose();
      await h.db.close();
    });
    final repo = h.container.read(providerRepoProvider);
    await repo.ensureLocalProvider();
    for (final audio in [true, false]) {
      await repo.upsertModel(
        ent.Model(
          id: audio ? 'audio' : 'text',
          providerId: ent.kLocalProviderId,
          apiName: audio ? 'audio' : 'text',
          displayName: audio ? 'Hears audio' : 'Text only',
          caps: ent.ModelCapabilities(audioIn: audio),
        ),
      );
    }
    await tester.runAsync(
      () => h.container.read(providersControllerProvider.future),
    );
    await tester.binding.setSurfaceSize(const Size(600, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      l10nProviderHost(h.container, const CallScreen(), scaffold: true),
    );
    await tester.pump(const Duration(milliseconds: 500));
    final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));
    await tester.tap(find.text(l10n.chatOptions));
    await tester.pump(const Duration(milliseconds: 800));
    await tester.ensureVisible(find.text(l10n.callPronModel));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text(l10n.callPronModel));
    await tester.pump(const Duration(milliseconds: 800));

    expect(find.byType(ModelPickerSheet), findsOneWidget);
    expect(find.text('Hears audio'), findsOneWidget);
    expect(find.text('Text only'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Options has button semantics and an enabled InkWell', (
    tester,
  ) async {
    final h = CallHarness();
    addTearDown(() async {
      h.container.dispose();
      await h.db.close();
    });
    await tester.binding.setSurfaceSize(const Size(600, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      l10nProviderHost(h.container, const CallScreen(), scaffold: true),
    );
    await tester.pump(const Duration(milliseconds: 500));
    final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));
    final options = find.text(l10n.chatOptions);
    final mic = find.byWidgetPredicate(
      (widget) => widget is Tooltip && widget.message == l10n.callTapToStart,
    );
    expect(tester.getSemantics(mic).flagsCollection.isButton, isTrue);
    expect(
      tester.getSemantics(mic).flagsCollection.isEnabled,
      h.state.starting ? Tristate.isFalse : Tristate.isTrue,
    );
    expect(
      tester.getSemantics(options),
      matchesSemantics(
        isButton: true,
        hasEnabledState: true,
        isEnabled: true,
        hasTapAction: true,
        // Keyboard focus is reported on the control's own node (CALL-39.9).
        isFocusable: true,
        hasFocusAction: true,
        label: l10n.chatOptions,
      ),
    );
    // The coordinator constrained the ink to the rounded square icon box,
    // rather than drawing it over the caption.
    final ink = find.ancestor(
      of: find.byIcon(Icons.tune),
      matching: find.byType(InkWell),
    );
    expect(ink, findsWidgets);
    final inkWidget = tester.widget<InkWell>(ink.first);
    inkWidget.onTap?.call();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text(l10n.callModels), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    semantics.dispose();
  });

  testWidgets('topic pills expose enabled button semantics', (tester) async {
    final h = CallHarness();
    h.llm.reply = 'TOPIC: Food | What do you cook?';
    addTearDown(() async {
      h.container.dispose();
      await h.db.close();
    });
    final semantics = tester.ensureSemantics();
    await tester.binding.setSurfaceSize(const Size(600, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(() async {
      await h.ctl.start();
      await pumpEventQueue();
    });
    await tester.pumpWidget(
      l10nProviderHost(h.container, const CallScreen(), scaffold: true),
    );
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 500));
    final topic = find.text('Food');
    expect(topic, findsOneWidget);
    final node = tester.getSemantics(topic);
    expect(node.flagsCollection.isButton, isTrue);
    expect(node.flagsCollection.isEnabled, Tristate.isTrue);
    await tester.pumpWidget(const SizedBox());
    semantics.dispose();
  });

  testWidgets('language selection leaves history idle and clears its turns', (
    tester,
  ) async {
    // Chinese is offered with a cloud read-aloud model (owner, REG-196.8).
    final h = CallHarness()..speech.cloudTtsOverride = true;
    addTearDown(() async {
      h.container.dispose();
      await h.db.close();
    });
    await h.save('history');
    await h.ctl.loadSession('history');
    await tester.binding.setSurfaceSize(const Size(600, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      l10nProviderHost(h.container, const CallScreen(), scaffold: true),
    );
    await tester.pump(const Duration(milliseconds: 500));
    final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));
    await tester.tap(find.text(l10n.chatOptions));
    await tester.pump(const Duration(milliseconds: 800));
    await tester.ensureVisible(find.text(l10n.callLanguage));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text(l10n.callLanguage));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    await tester.tap(find.text(l10n.callLanguageChinese));
    await tester.runAsync(() async {
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pump();
    expect(h.state.language, 'zh');
    expect(h.state.phase, CallPhase.idle);
    expect(h.state.turns, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });
}
