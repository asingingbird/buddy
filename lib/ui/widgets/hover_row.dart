import 'package:material_ui/material_ui.dart';

/// A row that highlights while the pointer is over it WITHOUT being tappable.
///
/// For rows whose actions are only their buttons (Browse models' rows, Web
/// search's API keys): a ListTile with `onTap == null` draws no hover state,
/// and an InkWell would make the whole row a tap target. The highlight, the
/// primary colour at 6%, is painted here, inside the row, so it never escapes
/// into an ancestor Material.
class HoverRow extends StatefulWidget {
  const HoverRow({
    super.key,
    required this.child,
    required this.radius,
    this.staticColor,
  });

  final Widget child;
  final double radius;

  /// Always-on background (e.g. the light-blue wash on an already-added model,
  /// a key list's stripe), shown even when not hovered; the hover is drawn
  /// over it.
  final Color? staticColor;

  @override
  State<HoverRow> createState() => _HoverRowState();
}

class _HoverRowState extends State<HoverRow> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final bg = _hovering
        ? Color.alphaBlend(
            Theme.of(context).colorScheme.primary.withValues(alpha: 0.06),
            widget.staticColor ?? Colors.transparent,
          )
        : widget.staticColor;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(widget.radius),
        ),
        child: widget.child,
      ),
    );
  }
}
