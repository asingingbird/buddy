import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/stop_controls.dart';
import '../../ui/widgets/whole_words_text.dart';

class CapabilityLevelsRow extends StatelessWidget {
  const CapabilityLevelsRow({
    super.key,
    required this.label,
    required this.onView,
    required this.onProbe,
    this.onStop,
    this.probing = false,
    this.busy = false,
  });

  final String label;
  final VoidCallback onView;
  final Future<void> Function() onProbe;
  final VoidCallback? onStop;
  final bool probing;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Row(
      children: [
        Expanded(
          child: ListTile(
            contentPadding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
            ),
            dense: true,
            // A word wider than the title's room is drawn smaller, never split
            // ("Temperatu" / "re" on a 320 px phone; DESIGN.md §7; owner,
            // 2026-11-25, SET-49 line 11). Its size follows Text size, 13/14
            // of the body text: a dense tile sets 13 px over the theme
            // (owner, 2026-11-30, SET-57.1 A).
            title: WholeWordsText(
              label,
              style: TextStyle(
                fontSize: AppTypography.scaled(context, 13 / 14),
              ),
            ),
            trailing: IconButton(
              tooltip: l10n.actionView,
              iconSize: 24,
              padding: EdgeInsets.zero,
              icon: const Icon(AppIcons.modelDetails),
              onPressed: onView,
            ),
          ),
        ),
        StopFocusHandoff(
          child: probing
              ? CircleStopButton.forIcon(onStop: onStop!, iconSize: 18)
              // The button's own tooltip, so a screen reader finds the button
              // itself named (SET-29 line 3; SET-42 line 2); the theme keeps
              // it 12 px below.
              : TooltipTheme(
                  data: TooltipTheme.of(
                    context,
                  ).copyWith(preferBelow: true, verticalOffset: 12),
                  child: IconButton(
                    tooltip: l10n.modelAutoDetectOne(label),
                    iconSize: 18,
                    visualDensity: VisualDensity.standard,
                    icon: const Icon(AppIcons.connectivityOk),
                    onPressed: busy ? null : onProbe,
                  ),
                ),
        ),
      ],
    );
  }
}
