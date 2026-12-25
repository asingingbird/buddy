import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../app_icons.dart';
import '../tokens.dart';

/// The compact ‹ 1/N › pager that switches which retry version of a Chat
/// reply, a Draw card or a Workshop reply is shown, at the end of its footer
/// (`ActionsPagerFooter`). The left chevron is greyed at the first version,
/// the right at the last; a [locked] pager is greyed whole: a Workshop reply
/// keeps the version shown once a request was sent after it (owner,
/// 2026-11-15).
class VersionPager extends StatelessWidget {
  const VersionPager({
    super.key,
    required this.index,
    required this.count,
    required this.onSelect,
    this.locked = false,
  });

  final int index;
  final int count;
  final ValueChanged<int> onSelect;
  final bool locked;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Padding(
      padding: const EdgeInsets.only(
        top: AppSpacing.actionGap,
        bottom: AppSpacing.xs,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _PagerArrow(
            icon: AppIcons.navPrev,
            tooltip: l10n.actionPrevious,
            enabled: !locked && index > 0,
            onPressed: () => onSelect(index - 1),
          ),
          Flexible(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
              // The arrows keep their size; a large counter may wrap
              // instead of overflowing the footer's available width. Read
              // as "Version 1 of 2", and a locked one says why (XC-57).
              child: Semantics(
                container: true,
                label: l10n.versionPagerLabel(index + 1, count),
                hint: locked ? l10n.versionPagerLockedHint : null,
                child: ExcludeSemantics(
                  child: Text(
                    '${index + 1}/$count',
                    style: AppTypography.micro(context).copyWith(
                      color: locked
                          ? context.appSecondaryText
                          : context.appAccent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ),
          _PagerArrow(
            icon: AppIcons.navNext,
            tooltip: l10n.actionNext,
            enabled: !locked && index < count - 1,
            onPressed: () => onSelect(index + 1),
          ),
        ],
      ),
    );
  }
}

/// A tight chevron button for [VersionPager]; greyed out (non-interactive)
/// when [enabled] is false.
class _PagerArrow extends StatelessWidget {
  const _PagerArrow({
    required this.icon,
    required this.tooltip,
    required this.enabled,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      iconSize: 16,
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.standard,
      constraints: const BoxConstraints.tightFor(width: 28, height: 28),
      color: context.appSecondaryText,
      disabledColor: context.appSecondaryText.withValues(alpha: 0.3),
      icon: Icon(icon),
      onPressed: enabled ? onPressed : null,
    );
  }
}
