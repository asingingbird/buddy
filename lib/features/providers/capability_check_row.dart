import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/stop_controls.dart';
import '../../ui/widgets/whole_words_text.dart';

/// One capability checkbox with its own re-probe button.
///
/// A full auto-detect is eight requests and takes a while, but usually only one
/// flag is in doubt — a gateway returned a generic 400, or a model gained a
/// capability. Re-probing that single one is seconds instead of a minute.
///
/// The checkbox stays editable regardless: a probe can be wrong, and every
/// capability must remain hand-correctable.
class CapabilityCheckRow extends StatelessWidget {
  const CapabilityCheckRow({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.onProbe,
    this.onStop,
    this.probing = false,
    this.busy = false,
  });

  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  /// Re-probes just this capability. Null hides the button — used where there is
  /// nothing to probe against, e.g. before an API name has been entered.
  final Future<void> Function()? onProbe;
  final VoidCallback? onStop;

  /// This row's probe is running.
  final bool probing;

  /// Another probe is running, so this row's button is disabled — two probes
  /// against the same model at once would race to write the same fields.
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Row(
      children: [
        // The row is one Tab stop and one screen-reader stop, read with its
        // name and the box's state, as a CheckboxListTile; the box itself
        // only takes a tap (UNC-347).
        Expanded(
          child: MergeSemantics(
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
              trailing: SizedBox(
                width: 48,
                height: 48,
                child: Center(
                  child: ExcludeFocus(
                    child: Checkbox(
                      value: value,
                      onChanged: (v) => onChanged(v ?? false),
                    ),
                  ),
                ),
              ),
              onTap: () => onChanged(!value),
            ),
          ),
        ),
        if (onProbe != null)
          StopFocusHandoff(
            child: probing
                ? CircleStopButton.forIcon(onStop: onStop!, iconSize: 18)
                // The button's own tooltip, so a screen reader finds the
                // button itself named (SET-29 line 3; SET-42 line 2); the
                // theme keeps it 12 px below.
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
