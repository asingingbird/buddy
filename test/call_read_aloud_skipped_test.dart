import 'dart:async';

import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart';
import 'support/l10n_host.dart';

/// SPEECH-56 A (the owner, 2026-11-30): in Call, where the voice is the
/// conversation, a turn whose read left sentences out (their requests failed
/// twice) says so once the turn has been read, as Chat and Translate do:
/// "Some sentences couldn't be read aloud.", kept in Notifications.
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

  Iterable<AppNotification> notices() {
    final words = h.container
        .read(appLocalizationsProvider)
        .voiceReadAloudSkipped;
    return h.container
        .read(notificationServiceProvider)
        .where((notice) => notice.message == words);
  }

  test('the greeting', () async {
    h.speech.heldSpeech = Stream.fromIterable(const [
      TtsStarted(),
      TtsCompleted(skipped: 1),
    ]);

    await h.ctl.start();
    await pumpEventQueue();

    expect(notices(), hasLength(1));
    expect(notices().single.level, NotificationLevel.warning);
  });

  test('a reply, and nothing for a reply read whole', () async {
    await h.ctl.start();
    await pumpEventQueue();
    expect(notices(), isEmpty, reason: 'the greeting was read whole');

    h.speech.replyEnding = const TtsCompleted(skipped: 1);
    h.speech.events.add(const SttFinal('I went to the park'));
    await pumpEventQueue();

    expect(
      h.state.turns.where((turn) => turn.role == Role.assistant),
      hasLength(2),
    );
    expect(notices(), hasLength(1));
  });

  testWidgets('Hear again on a turn', (tester) async {
    widgetTester = tester;
    final voice = StreamController<TtsEvent>();
    h.speech.heldSpeech = voice.stream;
    await tester.runAsync(() async {
      h.container.read(callProvider);
      await pumpEventQueue();
    });
    await tester.pumpWidget(
      l10nProviderHost(
        h.container,
        CallBubble(
          turn: CallTurn(
            id: 'read',
            role: Role.assistant,
            text: 'Take the bus. Do not take the ferry.',
          ),
          language: 'en',
        ),
        scaffold: true,
      ),
    );
    await tester.pump();
    final l10n = h.container.read(appLocalizationsProvider);

    await tester.tap(find.text(l10n.callHearAgain));
    await tester.pump();
    voice.add(const TtsStarted());
    voice.add(const TtsCompleted(skipped: 1));
    final closed = voice.close();
    await tester.pump();
    await tester.runAsync(() async => await closed);
    await tester.pump();

    expect(find.text(l10n.voiceReadAloudSkipped), findsOneWidget);
    expect(notices(), hasLength(1));
    expect(find.text(l10n.callHearAgain), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 9));
  });
}
