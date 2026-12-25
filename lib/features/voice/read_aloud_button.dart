import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../services/speech/speech_service_provider.dart';
import '../../ui/app_icons.dart';
import '../../ui/widgets/copy_button.dart';
import '../../ui/widgets/stop_controls.dart';
import 'voice_status_controller.dart';

/// A read-aloud action for an assistant message: tap to speak [text] via TTS,
/// tap again to stop. Styled as a [MessageActionButton] chip so it sits inline
/// with Copy/Retry. Shows a Stop glyph while this message is being read.
///
/// Playback state lives in [voiceStatusProvider] (session-level), NOT in this
/// widget — so scrolling the list (which disposes off-screen message widgets)
/// does not stop read-aloud. This button only triggers toggle + reflects
/// whether ITS message ([messageId]) is the one currently playing.
class ReadAloudButton extends ConsumerWidget {
  const ReadAloudButton({
    super.key,
    required this.messageId,
    required this.text,
  });

  final String messageId;
  final String text;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final reading = ref.watch(
      voiceStatusProvider.select(
        (s) =>
            s.activity == VoiceActivity.reading &&
            s.playingMessageId == messageId,
      ),
    );
    // The same chip as Read, so it hovers in the same rounded square, with
    // the Stop at the chip's icon size like Copy and Retry beside it; focus
    // moves between them.
    return StopFocusHandoff(
      child: reading
          ? MessageActionStop(
              onStop: () => ref.read(voiceStatusProvider.notifier).stop(),
            )
          : MessageActionButton(
              icon: AppIcons.readAloud,
              label: l10n.voiceReadAloudStart,
              onPressed: () => ref
                  .read(voiceStatusProvider.notifier)
                  .toggle(messageId, text),
              // Preload on hover (desktop) while Chat is idle. The speech
              // service also guards reads owned by other screens, including
              // pending resolution.
              onHover: () {
                if (ref.read(voiceStatusProvider).activity ==
                    VoiceActivity.none) {
                  ref.read(speechServiceProvider).warmUp();
                }
              },
            ),
    );
  }
}
