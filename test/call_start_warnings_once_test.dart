import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/domain/speech/speech.dart'
    show SpeechAvailability, SpeechRemedy;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/settings/voice_settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/speech/tts_script.dart';
import 'package:buddy/ui/widgets/linked_text.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'call_no_model_once_test.dart' show settle;
import 'r2_d_call_support.dart';
import 'support/returning_user_db.dart';

/// CALL-52 line 2 (owner, 2026-11-24, A): Call's other start warnings, the
/// missing voice-input model and Kokoro's English-only voice in a call in
/// another language, follow "No model is set to reply": the warning pops up
/// once in an app run, and its sentence shows under the conversation with
/// its link, in place of the tap-to-start hint, whenever the call can't
/// start. Read keeps its warning on every tap.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  // No dedupe window: only the once-per-run rule may hold a repeat back.
  final noWindow = notificationDedupeWindowProvider.overrideWithValue(
    Duration.zero,
  );

  /// The two warnings: how to make the harness meet each, its sentence,
  /// its linked phrase, the page it names and the screen it opens.
  final cases = [
    (
      name: 'no voice-input model',
      meet: (CallHarness h) async => h.speech.inputAvailability =
          const SpeechAvailability.unavailable(SpeechRemedy.downloadModel),
      sentence: en.voiceNoInputModelRemedy,
      phrase: en.notificationsLinkDownloadModel,
      page: en.settingsProviders,
      // Providers & models at its speech models.
      opened: () => find.byWidgetPredicate(
        (w) => w is ProvidersScreen && w.initialSection == 'speech',
      ),
    ),
    (
      name: 'Kokoro and a 中文 call',
      meet: (CallHarness h) async {
        h.speech.kokoroOnly = true;
        await h.container.read(callLanguageProvider.notifier).set('zh');
      },
      sentence: en.voiceReadAloudEnglishOnly(readAloudLanguageName(en, 'zh')),
      phrase: '${en.settingsTitle} → ${en.settingsVoice}',
      page: en.settingsVoice,
      opened: () => find.byType(VoiceSettingsScreen),
    ),
  ];

  for (final c in cases) {
    group(c.name, () {
      /// Every toast raised, by its words.
      List<String> toasts(CallHarness h) {
        final shown = <String>[];
        h.container.listen(notificationToastSignalProvider, (_, _) {
          final toast = h.container
              .read(notificationServiceProvider.notifier)
              .pendingToast;
          if (toast != null) shown.add(toast.notice.message);
        });
        return shown;
      }

      test('each start says it under the conversation; the warning pops '
          'up once a run', () async {
        final h = CallHarness(l10n: en, overrides: [noWindow]);
        addTearDown(h.dispose);
        await c.meet(h);
        final shown = toasts(h);
        final language = h.container.read(callLanguageProvider);
        for (var visit = 0; visit < 3; visit++) {
          await h.ctl.start(language: language);
          await pumpEventQueue();
          expect(h.state.error, c.sentence, reason: 'visit $visit');
          expect(h.state.phase, CallPhase.idle);
        }
        expect(shown, [c.sentence]);
        expect(
          h.container
              .read(notificationServiceProvider)
              .where((n) => n.message == c.sentence),
          hasLength(1),
        );
        expect(h.speech.listens, 0, reason: 'no call started');
        expect(h.llm.calls, isEmpty);
      });

      test('a fresh app raises it once again', () async {
        for (var run = 0; run < 2; run++) {
          final h = CallHarness(l10n: en, overrides: [noWindow]);
          await c.meet(h);
          final shown = toasts(h);
          final language = h.container.read(callLanguageProvider);
          await h.ctl.start(language: language);
          await h.ctl.start(language: language);
          await pumpEventQueue();
          expect(shown, [c.sentence], reason: 'run $run');
          await h.dispose();
        }
      });

      testWidgets('three visits: one warning, the sentence under the '
          'conversation each time, its link opening its page', (tester) async {
        final h = CallHarness(l10n: en, overrides: [noWindow]);
        addTearDown(() async {
          h.container.dispose();
          await h.db.close();
        });
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        tester.platformDispatcher.localesTestValue = [const Locale('en')];
        addTearDown(tester.platformDispatcher.clearLocalesTestValue);
        FlutterSecureStorage.setMockInitialValues({});
        await tester.runAsync(() => markPrivacyNoticeSeen(h.db));
        await tester.runAsync(() => c.meet(h));
        final shown = toasts(h);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: h.container,
            child: const BuddyApp(),
          ),
        );
        await settle(tester, rounds: 5);
        final router = h.container.read(routerProvider);
        for (var visit = 0; visit < 3; visit++) {
          router.go('/call');
          await settle(tester);
          final line = tester.widget<LinkedText>(find.byType(LinkedText));
          expect(line.text, c.sentence, reason: 'visit $visit');
          expect(line.link!.textInside(c.sentence), c.phrase);
          expect(find.text(en.callEmptyHint), findsNothing);
          router.go('/');
          await settle(tester);
        }
        expect(shown, [c.sentence]);

        router.go('/call');
        await settle(tester);
        final semantics = tester.ensureSemantics();
        await tester.pump();
        tester.semantics.tap(
          find.semantics.byLabel(
            RegExp(
              RegExp.escape(en.notificationsLinkSemantics(c.phrase, c.page)),
            ),
          ),
        );
        await settle(tester);
        semantics.dispose();
        expect(c.opened(), findsOneWidget);
        expect(h.speech.listens, 0, reason: 'no call started');
        // The page's own timers (its section's highlight) run out.
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 10));
      });
    });
  }

  test('Read keeps its English-only warning on every tap', () async {
    final h = CallHarness(l10n: en, overrides: [noWindow]);
    addTearDown(h.dispose);
    final sink = h.container.read(notificationServiceProvider.notifier);
    final shown = <String>[];
    h.container.listen(notificationToastSignalProvider, (_, _) {
      final toast = sink.pendingToast;
      if (toast != null) shown.add(toast.notice.message);
    });
    for (var tap = 0; tap < 3; tap++) {
      sink.readAloudNeedsCloudVoice('Kokoro reads English only.');
      sink.missingSpeechInput('No voice-input model installed.');
    }
    await pumpEventQueue();
    expect(shown, hasLength(6));
  });
}
