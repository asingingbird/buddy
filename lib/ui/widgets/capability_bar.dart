import 'package:material_ui/material_ui.dart';
import '../../l10n/app_localizations.dart';
import '../tokens.dart';
import 'tool_app_bar_title.dart';

/// The status shown under a capability symbol: either a colored dot
/// (available/unavailable) or a short text/number (e.g. "0.7", "high").
sealed class CapStatus {
  const CapStatus();
}

/// An accent (on) / grey (off) availability dot.
class CapDot extends CapStatus {
  const CapDot(this.on);
  final bool on;
}

/// A short value label under the symbol (e.g. temperature "0.7", effort "high",
/// count "4", size "1:1"). [muted] greys it out when the setting is unavailable.
class CapText extends CapStatus {
  const CapText(this.value, {this.muted = false});
  final String value;
  final bool muted;
}

/// One capability cell: an [icon] with a [status] beneath it, and a [tooltip]
/// describing it. When [available] is false the icon is greyed and a grey dot
/// is shown, regardless of [status].
class CapCell {
  const CapCell({
    required this.icon,
    required this.tooltip,
    required this.status,
    this.available = true,
  });

  final IconData icon;
  final String tooltip;
  final CapStatus status;
  final bool available;
}

/// A tight, horizontally-scrollable row of capability [cells]. Each cell is a
/// fixed-min-width column (symbol on top, status dot/text under it) so columns
/// align and are wide enough to fit their text. Tapping anywhere on the bar
/// invokes [onTap] (used to open a dropdown settings panel).
///
/// Reused by Chat, Draw and the Workshop; the cells + panel differ per tool,
/// the layout does not. The bar is one button, so screen readers stop on it:
/// it is named [label], "Model settings" by default, as
/// [FoldedCapabilityButton] is on a narrow screen.
class CapabilityBar extends StatelessWidget {
  const CapabilityBar({
    super.key,
    required this.cells,
    this.onTap,
    this.cellWidth = 40,
    this.label,
    this.hint,
    this.focusNode,
    this.expanded,
  });

  final List<CapCell> cells;
  final VoidCallback? onTap;

  /// The bar's name for screen readers; null: "Model settings". Chat with
  /// no model names it for the agent picker a tap opens (REG-247.37).
  final String? label;

  /// What a tap does, for screen readers; null: none.
  final String? hint;

  /// Whether the dropdown the bar opens is open, read as collapsed or
  /// expanded, as the dropdown pills are (owner, 2026-11-18, APP-27.2 A);
  /// null where a tap opens no dropdown (Chat's agent picker sheet).
  final bool? expanded;

  /// Min width of each cell — wide enough for a short number/word (e.g. "high").
  final double cellWidth;

  /// The bar's focus: the options menu's `childFocusNode`, so the keyboard
  /// goes into the menu it opens and back to the bar (`MenuKeyboardFocus`).
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final fs = AppTypography.scaled(context, 1);
    return Material(
      type: MaterialType.transparency,
      child: TextButton(
        onPressed: onTap,
        focusNode: focusNode,
        style: TextButton.styleFrom(
          minimumSize: Size.zero,
          padding: EdgeInsets.zero,
          visualDensity: VisualDensity.standard,
          tapTargetSize: MaterialTapTargetSize.padded,
          animationDuration: Duration.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(kToolBarElementRadius),
          ),
        ),
        child: Semantics(
          label: label ?? AppLocalizations.of(context).chatModelSettings,
          hint: hint,
          expanded: expanded,
          child: Padding(
            // 2 px, plus the extra air the header reserves for this bar.
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: 2 + kConfigBarExtraHeight / 2,
            ),
            // Shrink-wraps to just the cells; scrolls horizontally only if the
            // parent is too narrow to fit them.
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  for (final c in cells)
                    _Cell(cell: c, width: cellWidth, fontSize: fs),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The capability bar folded into one button, for a narrow screen. Every
/// option, the agent included, lives in the dropdown it opens.
class FoldedCapabilityButton extends StatelessWidget {
  const FoldedCapabilityButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.focusNode,
    this.expanded,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  /// As [CapabilityBar.focusNode].
  final FocusNode? focusNode;

  /// As [CapabilityBar.expanded].
  final bool? expanded;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      iconSize: 20,
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.standard,
      constraints: const BoxConstraints.tightFor(
        width: kIconButtonHighlight,
        height: kIconButtonHighlight,
      ),
      onPressed: onPressed,
      focusNode: focusNode,
      // On the icon, so the state joins the button's own node, as the ⋮
      // menus' does.
      icon: Semantics(expanded: expanded, child: Icon(icon)),
    );
  }
}

class _Cell extends StatelessWidget {
  const _Cell({
    required this.cell,
    required this.width,
    required this.fontSize,
  });
  final CapCell cell;
  final double width;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final iconColor = cell.available
        ? theme.colorScheme.onSurfaceVariant
        : theme.colorScheme.outlineVariant;

    return Tooltip(
      message: cell.tooltip,
      waitDuration: const Duration(milliseconds: 300),
      child: Container(
        constraints: BoxConstraints(minWidth: width),
        height:
            toolBarElementHeight(
              fontSize,
              textScaler: MediaQuery.textScalerOf(context),
            ) -
            4,
        // 4 px each side, so two text readouts side by side stand at least
        // 8 px apart once larger text fills their cells ("Auto  Auto", not
        // "Auto Auto"; owner, 2026-11-30, XC-73.2 A). At the default sizes
        // the cells are wider than their text, so nothing moves.
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(cell.icon, size: 18, color: iconColor),
            const SizedBox(height: 1),
            SizedBox(
              height: MediaQuery.textScalerOf(
                context,
              ).scale(fontSize * 0.9).clamp(7.0, double.infinity),
              child: Center(child: _status(context)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _status(BuildContext context) {
    final theme = Theme.of(context);
    // Unavailable always shows a grey dot, whatever the requested status.
    if (!cell.available) {
      return _dot(theme.colorScheme.outlineVariant);
    }
    return switch (cell.status) {
      CapDot(:final on) => _dot(
        on ? theme.colorScheme.primary : theme.colorScheme.outlineVariant,
      ),
      CapText(:final value, :final muted) => Text(
        value,
        maxLines: 1,
        overflow: TextOverflow.visible,
        strutStyle: StrutStyle.fromTextStyle(
          theme.textTheme.labelSmall!.copyWith(height: 1),
          forceStrutHeight: true,
        ),
        style: theme.textTheme.labelSmall?.copyWith(
          height: 1,
          color: muted
              ? theme.colorScheme.onSurfaceVariant
              : theme.colorScheme.primary,
        ),
      ),
    };
  }

  Widget _dot(Color color) => Container(
    width: 7,
    height: 7,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}
