import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../app_icons.dart';
import '../tokens.dart';
import 'control_hit_target.dart';
import 'pill_list_editor.dart' show PinMarkBorder;
import 'whole_words_text.dart';

/// A tag's pill: in Manage tags, a model's Tags dialog and a model's row,
/// and a cloud voice model's speaker (owner, 2026-11-25, SET-49 line 7 A).
///
/// The name shows whole: wider than its room, it wraps between words at its
/// full size and the pill grows taller to hold it, by the rule for text wider
/// than its room (owner, 2026-11-10, XC-45.12; owner, 2026-11-24, SET-47
/// line 5 A), as Weather's Recently used chip does. Flutter's chip keeps one
/// line's height, so it cut a long name inside a word. A short name looks as
/// the chip drew it: 8 px corners, the name [_inset] in from each side in
/// the chip's label style and neutral ink (XC-28), one line 38 px tall in a
/// 48 px row ([compact]: 30 px, the smaller text and no row).
///
/// With [selected] it is a filter pill: a check before the name while
/// selected, and a tap calls [onSelected] with the other state. With
/// [pinned] a small mark sits in its corner, as in the pill editor.
class TagPill extends StatelessWidget {
  const TagPill({
    super.key,
    required this.label,
    required this.fill,
    this.outline,
    this.pinned = false,
    this.selected,
    this.onSelected,
    this.compact = false,
    this.semanticsTooltip,
  });

  final String label;
  final Color fill;

  /// The 1 px outline's colour, or none.
  final Color? outline;
  final bool pinned;

  /// Whether a filter pill is selected; null for a pill that is not one.
  final bool? selected;
  final ValueChanged<bool>? onSelected;

  /// The small pill of a model's row.
  final bool compact;

  /// The words of a [Tooltip] wrapped around the pill, said on the pill's
  /// own node, where a screen reader stops, rather than on the tooltip's
  /// (REG-247 line 27): a speaker's gender and description.
  final String? semanticsTooltip;

  /// The outline's width, counted in the insets so a pill with none is the
  /// same size.
  static const _outline = 1.0;

  /// The name's start and end inset, as the chip's padding and label padding.
  static const _inset = AppSpacing.md + _outline;

  /// The check's size and the room after it, as a selected chip's.
  static const _checkSize = 18.0;
  static const _checkGap = AppSpacing.sm + 2;

  /// The label style the chips drew with: the theme's labelLarge ([compact]:
  /// at 0.8 of the theme size) in neutral ink.
  static TextStyle styleOf(BuildContext context, {bool compact = false}) =>
      (Theme.of(context).textTheme.labelLarge ?? const TextStyle()).copyWith(
        fontSize: compact ? AppTypography.scaled(context, 0.8) : null,
        color: Theme.of(context).colorScheme.onSurface,
      );

  @override
  Widget build(BuildContext context) {
    final style = styleOf(context, compact: compact);
    final checked = selected ?? false;
    final radius = BorderRadius.circular(AppRadius.xs);
    final vertical = compact
        ? AppSpacing.sm - _outline
        : AppSpacing.sm + _outline;
    final onTap = onSelected == null ? null : () => onSelected!(!checked);
    Widget pill = Material(
      color: fill,
      shape: PinMarkBorder(
        borderRadius: radius,
        side: outline == null
            ? BorderSide.none
            : BorderSide(color: outline!, width: _outline),
        pinned: pinned,
        markColor: context.appAccent,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        borderRadius: radius,
        child: Padding(
          padding: EdgeInsetsDirectional.fromSTEB(
            checked ? AppSpacing.sm + _outline : _inset,
            vertical,
            _inset,
            vertical,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (checked) ...[
                Icon(
                  AppIcons.statusCheck,
                  size: _checkSize,
                  color: style.color,
                ),
                const SizedBox(width: _checkGap),
              ],
              // As wide as the name's longest line: the pill doesn't
              // stretch past its name.
              Flexible(
                child: DefaultTextStyle.merge(
                  textWidthBasis: TextWidthBasis.longestLine,
                  child: WholeWordsText(label, style: style),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    // The chip's 48 px row, the room around a one-line pill its hit area
    // where it can be tapped.
    if (!compact) pill = ControlHitTarget(child: pill);
    return Semantics(
      container: true,
      button: onTap != null,
      enabled: onTap != null ? true : null,
      selected: selected,
      value: pinned ? AppLocalizations.of(context).pillListPinned : null,
      tooltip: semanticsTooltip,
      child: pill,
    );
  }
}
