import 'dart:async';

import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/voice/mic_button.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Speech implements SpeechService {
  final events = StreamController<SttEvent>.broadcast();

  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async => const SpeechAvailability.available('test');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  // With no model to send to, Chat greys out + and the mic together. The mic
  // drew its icon in the working ink, so it looked tappable beside a dimmed +.
  testWidgets('a disabled mic dims as the composer dims its + button', (
    tester,
  ) async {
    final speech = _Speech();
    final scope = ProviderContainer(
      overrides: [speechServiceProvider.overrideWithValue(speech)],
    );
    final enabledText = TextEditingController();
    final disabledText = TextEditingController();
    addTearDown(scope.dispose);
    addTearDown(enabledText.dispose);
    addTearDown(disabledText.dispose);
    addTearDown(speech.events.close);
    await tester.pumpWidget(
      l10nProviderHost(
        scope,
        Column(
          children: [
            MicButton(
              key: const ValueKey('on'),
              controller: enabledText,
              enabled: true,
            ),
            MicButton(
              key: const ValueKey('off'),
              controller: disabledText,
              enabled: false,
            ),
          ],
        ),
        scaffold: true,
      ),
    );

    Color ink(String key) => tester
        .widget<Icon>(
          find.descendant(
            of: find.byKey(ValueKey(key)),
            matching: find.byIcon(AppIcons.mic),
          ),
        )
        .color!;

    final working = ink('on');
    expect(ink('off'), working.withValues(alpha: 0.4));
    // A disabled mic still can't be pressed.
    final disabled = tester.widget<IconButton>(
      find.descendant(
        of: find.byKey(const ValueKey('off')),
        matching: find.byType(IconButton),
      ),
    );
    expect(disabled.onPressed, isNull);
  });
}
