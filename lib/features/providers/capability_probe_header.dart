import 'package:material_ui/material_ui.dart';

import '../../ui/widgets/beside_or_below.dart';
import '../../ui/widgets/whole_words_text.dart';
import 'probe_progress_button.dart';

/// The Capabilities heading with Auto-detect at its end. Auto-detect keeps its
/// place and size while probing; it becomes its own Stop.
///
/// Where the heading wouldn't fit beside Auto-detect, Auto-detect goes on
/// its own line under the heading, which keeps its full size (owner,
/// 2026-11-25, SET-49 line 11 B, with the owner's note: "but should align
/// the "auto detect" button and the word "Capabilities""). Its box, and its
/// Stop's outline while probing, starts at the heading's first letter, the
/// icon 12 px in (owner, 2026-11-27, SET-51.15 B). The fit is tested on the
/// whole heading on one line (a 320 px phone split "Capabil" / "ities", and
/// 模型能力 wrapped to 模型能 / 力), so at 320 px Auto-detect goes under it
/// in Chinese as in English (owner, 2026-11-29, CAP-HEADING-FIT A). A
/// heading too wide for even the whole row is drawn smaller, never split
/// (§7).
class CapabilityProbeHeader extends StatelessWidget {
  const CapabilityProbeHeader({
    super.key,
    required this.heading,
    required this.probeLabel,
    required this.onPressed,
    this.percent,
    this.onStop,
  });

  final String heading;
  final String probeLabel;
  final int? percent;
  final VoidCallback? onPressed;
  final VoidCallback? onStop;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.labelLarge;
    final line = TextPainter(
      text: TextSpan(
        text: heading,
        style: DefaultTextStyle.of(context).style.merge(style),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: 1,
    )..layout();
    final width = line.width;
    line.dispose();
    return BesideOrBelow(
      // The whole heading on one line, not just its longest word: a heading
      // isn't wrapped beside its button.
      longestWord: width,
      gap: 16,
      belowGap: 0,
      // Under the heading, the button's box (and, while probing, its Stop's
      // outline) starts where the heading's text does, its icon 12 px in
      // (owner, 2026-11-27, SET-51.15 B).
      belowStart: 0,
      lead: WholeWordsText(heading, style: style),
      trail: ProbeProgressButton(
        label: probeLabel,
        percent: percent,
        onPressed: onPressed,
        onStop: onStop,
      ),
    );
  }
}
