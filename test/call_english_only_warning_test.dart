import 'dart:async';

import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_voices.dart' show kCallLanguageAuto;
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart';
import 'support/l10n_host.dart';

/// Call gives the same Kokoro "reads English only" warning as Chat, Translate
/// and OCR: its transcript Read warns on every tap, and a live call warns once
/// for the sentences its spoken replies skip (owner, 2026-11-06, CALL-30).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late CallHarness h;
  WidgetTester? widgetTester;
  setUp(() {
    h = CallHarness();
    widgetTester = null;
  });
  tearDown(() async {
    final tester = widgetTester;
    if (tester == null) {
      await h.dispose();
    } else {
      await tester.runAsync(h.dispose);
    }
  });

  Future<void> pumpRead(
    WidgetTester tester, {
    required String text,
    required String language,
  }) async {
    widgetTester = tester;
    await tester.runAsync(() async {
      h.container.read(callProvider);
      await pumpEventQueue();
    });
    await tester.pumpWidget(
      l10nProviderHost(
        h.container,
        CallBubble(
          turn: CallTurn(id: 'read', role: Role.assistant, text: text),
          language: language,
        ),
        scaffold: true,
      ),
    );
    await tester.pump();
  }

  testWidgets('Read on a Chinese call warns, on every tap, that Kokoro reads '
      'English only', (tester) async {
    h.speech.readAvailability = const SpeechAvailability.unavailable(
      SpeechRemedy.useCloudVoice,
    );
    await pumpRead(tester, text: '听起来很不错！公园里人多吗？', language: 'zh');
    final l10n = h.container.read(appLocalizationsProvider);
    final message = l10n.voiceReadAloudEnglishOnly(
      l10n.settingsVoiceLanguageZh,
    );
    // Over two lines in the toast: it says the short text, the centre keeps
    // the whole one (owner, 2026-11-13).
    final summary = l10n.voiceReadAloudEnglishOnlyShort(
      l10n.settingsVoiceLanguageZh,
    );
    final toast = find.text(summary);

    await tester.tap(find.text(l10n.callHearAgain));
    await tester.pump();
    await tester.pump();
    expect(toast, findsOneWidget);
    // The toast has no button to the setting: a tap on it opens the centre,
    // which links to it (owner, 2026-11-13, TOAST-2 A).
    expect(find.text(l10n.settingsVoice), findsNothing);
    await tester.pump(const Duration(seconds: 9));
    await tester.pump(const Duration(seconds: 1));
    expect(toast, findsNothing);

    // A second tap warns again rather than staying silent.
    await tester.tap(find.text(l10n.callHearAgain));
    await tester.pump();
    await tester.pump();
    expect(toast, findsOneWidget);

    expect(h.speech.spoken, 0);
    final notice = h.container.read(notificationServiceProvider).single;
    expect(notice.message, message);
    expect(notice.summary, summary);
    expect(notice.action, NotificationAction.voiceSettings);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 9));
  });

  testWidgets('Read warns about a skipped Chinese sentence and keeps reading '
      'the English ones', (tester) async {
    final voice = StreamController<TtsEvent>();
    var cancelled = false;
    voice.onCancel = () {
      cancelled = true;
    };
    h.speech.heldSpeech = voice.stream;
    await pumpRead(
      tester,
      text: 'Nice! 公园 means park. Was it busy?',
      language: 'en',
    );
    final l10n = h.container.read(appLocalizationsProvider);
    await tester.tap(find.text(l10n.callHearAgain));
    await tester.pump();
    voice.add(const TtsStarted());
    voice.add(const TtsUnsupportedScript(SpeechScript.han));
    await tester.pump();
    await tester.pump();

    expect(
      find.text(
        l10n.voiceReadAloudEnglishOnlyShort(l10n.settingsVoiceLanguageZh),
      ),
      findsOneWidget,
    );
    // The English sentences still play: the read is neither cancelled nor
    // shown as finished.
    expect(cancelled, isFalse);
    expect(find.text(l10n.actionStop), findsOneWidget);

    final closed = voice.close();
    await tester.pump();
    await tester.runAsync(() async => await closed);
    await tester.pump();
    expect(find.text(l10n.callHearAgain), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 9));
  });

  group('an Auto-detect call with Kokoro reads each turn in its language', () {
    const english = 'That sounds lovely! Was the park very busy this morning?';
    const chinese = '听起来很不错！公园里人多吗？';

    Future<void> tapRead(WidgetTester tester, Finder button) async {
      await tester.tap(button);
      await tester.pump();
      await tester.pump();
    }

    for (final role in [Role.assistant, Role.user]) {
      testWidgets('${role == Role.user ? 'Read' : 'Hear again'} reads an '
          'English turn and warns for a Chinese one', (tester) async {
        widgetTester = tester;
        h.speech.kokoroOnly = true;
        await tester.runAsync(() async {
          h.container.read(callProvider);
          await pumpEventQueue();
        });
        await tester.pumpWidget(
          l10nProviderHost(
            h.container,
            Column(
              children: [
                for (final (id, text) in [('en', english), ('zh', chinese)])
                  CallBubble(
                    turn: CallTurn(id: id, role: role, text: text),
                    language: kCallLanguageAuto,
                  ),
              ],
            ),
            scaffold: true,
          ),
        );
        await tester.pump();
        final l10n = h.container.read(appLocalizationsProvider);
        final button = find.text(
          role == Role.user ? l10n.callHearCorrect : l10n.callHearAgain,
        );
        final warning = l10n.voiceReadAloudEnglishOnlyShort(
          l10n.settingsVoiceLanguageZh,
        );

        await tapRead(tester, button.first);
        expect(h.speech.spokenLocales, ['en']);
        expect(h.container.read(notificationServiceProvider), isEmpty);

        await tapRead(tester, button.last);
        expect(find.text(warning), findsOneWidget);
        expect(h.speech.spokenLocales, ['en']);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 9));
      });
    }

    testWidgets('and again after the call is reopened from History', (
      tester,
    ) async {
      widgetTester = tester;
      h.speech.kokoroOnly = true;
      await tester.runAsync(() async {
        await h.container
            .read(callRepoProvider)
            .saveSession(
              sessionId: 'auto',
              language: kCallLanguageAuto,
              turns: [
                CallTurn(id: 'auto-en', role: Role.assistant, text: english),
                CallTurn(id: 'auto-zh', role: Role.assistant, text: chinese),
              ],
            );
        await h.ctl.loadSession('auto');
      });
      expect(h.state.language, kCallLanguageAuto);
      await tester.binding.setSurfaceSize(const Size(600, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        l10nProviderHost(h.container, const CallScreen(), scaffold: true),
      );
      await tester.pump(const Duration(milliseconds: 500));
      final l10n = h.container.read(appLocalizationsProvider);
      final button = find.text(l10n.callHearAgain);
      expect(button, findsNWidgets(2));

      await tapRead(tester, button.first);
      expect(h.speech.spokenLocales, ['en']);
      expect(h.container.read(notificationServiceProvider), isEmpty);

      await tapRead(tester, button.last);
      expect(
        find.text(
          l10n.voiceReadAloudEnglishOnlyShort(l10n.settingsVoiceLanguageZh),
        ),
        findsOneWidget,
      );
      expect(h.speech.spokenLocales, ['en']);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 9));
    });
  });

  test('a live call warns once about skipped sentences, and again in the next '
      'call', () async {
    h.speech.skippedScript = SpeechScript.han;
    final l10n = h.container.read(appLocalizationsProvider);
    final message = l10n.voiceReadAloudEnglishOnly(
      l10n.settingsVoiceLanguageZh,
    );
    final notifications = h.container.read(
      notificationServiceProvider.notifier,
    );
    var warnings = 0;
    final signal = h.container.listen(notificationToastSignalProvider, (_, _) {
      if (notifications.pendingToast?.notice.message == message) warnings++;
    });
    addTearDown(signal.close);

    // The greeting skips a sentence: the first skip of the call warns.
    await h.ctl.start();
    await pumpEventQueue();
    expect(warnings, 1);

    // The reply skips one too, but this call has already said why.
    h.speech.events.add(const SttFinal('I went to the park'));
    await pumpEventQueue();
    expect(
      h.state.turns.where((turn) => turn.role == Role.assistant),
      hasLength(2),
    );
    expect(warnings, 1);

    // A new call warns again.
    await h.ctl.newSession();
    await pumpEventQueue();
    expect(warnings, 2);
    expect(
      h.container
          .read(notificationServiceProvider)
          .where((notice) => notice.message == message),
      hasLength(1),
    );
  });
}
