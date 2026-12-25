import 'package:material_ui/material_ui.dart';

/// The painted circle of a filled go action (Send, Generate, Look up), and of
/// the Stop that takes its place. Filled actions keep this size; only plain
/// icon buttons use the compact highlight.
const double kPrimaryActionSize = 40;

/// A circular go action with explicitly paired ink, independent of IconTheme.
class PrimaryActionButton extends StatelessWidget {
  const PrimaryActionButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.sizedByRow = false,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;

  /// Drawn at the size its row gives it, the search box's height beside it
  /// (Lookup's Look up, Weather's Get weather: 36 px at the default text
  /// size, owner, 2026-12-01, BD-SEARCH-HEIGHT C), with no least size or
  /// padded target of its own, which would hold the row taller: its 48 px
  /// target is the `ReachingTarget` round it.
  final bool sizedByRow;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return IconButton.filled(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon),
      iconSize: 24,
      padding: EdgeInsets.zero,
      style: IconButton.styleFrom(
        backgroundColor: colors.primary,
        foregroundColor: colors.onPrimary,
        shape: const CircleBorder(),
        minimumSize: sizedByRow
            ? Size.zero
            : const Size.square(kPrimaryActionSize),
        tapTargetSize: sizedByRow
            ? MaterialTapTargetSize.shrinkWrap
            : MaterialTapTargetSize.padded,
        visualDensity: VisualDensity.standard,
      ),
    );
  }
}
