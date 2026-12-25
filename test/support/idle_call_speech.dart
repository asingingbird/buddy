import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Option tests do not open audio hardware or warm up speech engines.
class IdleCallSpeech implements SpeechService {
  @override
  Future<void> warmUpCall({String language = 'en'}) async {}
  @override
  Future<bool> hasVoiceInputDevice() async => false;
  @override
  Future<void> cancelListening() async {}
  @override
  Future<void> stopSpeaking() async {}
  @override
  Future<double> callTtsSpeedPref() async => 1;
  @override
  Future<bool> callUsesCloudTts() async => false;

  /// Whether a cloud read-aloud model is chosen; Kokoro otherwise.
  bool cloudReadAloud = false;
  @override
  Future<bool> readAloudCloudChosen() async => cloudReadAloud;
  @override
  Future<int> callTtsSpeakerPref() async => 3;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Options/copy fixtures must finish real persisted initialization and any
/// history review before waiting for animations; a pending Stop spinner is
/// deliberately continuous and is not something pumpAndSettle can drain.
Future<void> settleIdleCall(
  WidgetTester tester,
  ProviderContainer container,
) async {
  await tester.pump();
  await tester.runAsync(() async {
    await container.read(callLanguageProvider.notifier).ready;
    await pumpEventQueue();
  });
  bool pending() {
    final state = container.read(callProvider);
    return state.starting || state.requestPending || state.reviewing;
  }

  // Riverpod schedules Flutter notifications on frames; waiting on a listener
  // inside runAsync starves those notifications. Drain I/O and frames together
  // until the observed operation state is ready, rather than a fixed delay.
  for (var frame = 0; frame < 50 && pending(); frame++) {
    await tester.runAsync(pumpEventQueue);
    await tester.pump();
  }
  expect(
    pending(),
    isFalse,
    reason: 'Call initialization/review did not finish',
  );
  expect(container.read(callProvider).phase, CallPhase.idle);
  await tester.pumpAndSettle();
}
