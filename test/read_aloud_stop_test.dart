import 'package:buddy/features/voice/read_aloud_button.dart';
import 'package:buddy/features/voice/voice_status_controller.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Voice extends VoiceStatusController {
  int stops = 0;
  @override
  VoiceStatus build() => const VoiceStatus();

  void play(String id) => state = VoiceStatus(
    activity: VoiceActivity.reading,
    playingMessageId: id,
  );

  @override
  Future<void> stop() async {
    stops++;
    state = const VoiceStatus();
  }
}

void main() {
  testWidgets(
    'read-aloud Stop matches message action paint and restores on cancel',
    (tester) async {
      final scope = ProviderContainer(
        overrides: [voiceStatusProvider.overrideWith(_Voice.new)],
      );
      addTearDown(scope.dispose);
      await tester.pumpWidget(
        l10nProviderHost(
          scope,
          const Scaffold(
            body: MessageActions(
              children: [
                MessageActionButton(
                  icon: AppIcons.copy,
                  label: 'Copy',
                  onPressed: _noop,
                ),
                ReadAloudButton(messageId: 'reply', text: 'Read this'),
              ],
            ),
          ),
        ),
      );
      final action = find.descendant(
        of: find.byType(ReadAloudButton),
        matching: find.byType(MessageActionButton),
      );
      final slot = tester.getRect(action);
      final paint = find
          .descendant(of: action, matching: find.byType(Material))
          .last;
      final chip = tester.getSize(paint);
      final chipShape = tester.widget<Material>(paint).shape;
      expect(chip, const Size(31, 31));
      final voice = scope.read(voiceStatusProvider.notifier) as _Voice;
      voice.play('another-reply');
      await tester.pump();
      expect(find.byType(MessageActionStop), findsNothing);
      voice.play('reply');
      await tester.pump();
      final stop = find.byType(MessageActionStop);
      expect(action, findsNothing);
      // The Stop highlights in Read's own rounded square, in its place; at
      // rest it is the chip's icon size, no bigger than Copy beside it.
      final stopPaint = find
          .descendant(of: stop, matching: find.byType(Material))
          .last;
      expect(tester.getSize(stopPaint), chip);
      expect(tester.widget<Material>(stopPaint).shape, chipShape);
      expect(
        tester.getSize(
          find.descendant(of: stop, matching: find.byType(StopGlyph)),
        ),
        const Size.square(kMessageActionIconSize),
      );
      expect(tester.getRect(stop), slot);
      expect(find.text('Stop'), findsNothing);
      await tester.tap(stop);
      await tester.pump();
      expect(voice.stops, 1);
      expect(stop, findsNothing);
      expect(tester.getRect(action), slot);
      await tester.pumpWidget(const SizedBox());
    },
  );
}

void _noop() {}
