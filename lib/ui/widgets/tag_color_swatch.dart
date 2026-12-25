import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../tag_content_palette.dart';
import 'control_hit_target.dart';

/// A row of [TagColorSwatch]es, wrapping as needed. Each 28 px circle sits in
/// a 48 px target; the row is shifted back by the target's margin so the
/// first circle starts where the field, chips and headings above it start,
/// its target overhanging the dialog's padding (owner, 2026-11-11, REG-247.11).
/// `FormDialog` keeps that padding inside its body, so the overhang takes
/// taps too and every circle keeps its whole target.
class TagColorRow extends StatelessWidget {
  const TagColorRow({
    super.key,
    required this.colors,
    required this.selected,
    required this.onSelected,
  });

  final List<int> colors;
  final int selected;
  final ValueChanged<int> onSelected;

  /// The space between a circle and its target's edge.
  static const double inset =
      (kMinInteractiveDimension - TagColorSwatch.size) / 2;

  @override
  Widget build(BuildContext context) {
    final start = Directionality.of(context) == TextDirection.ltr ? -1 : 1;
    return Transform.translate(
      offset: Offset(start * inset, 0),
      child: Wrap(
        children: [
          for (final c in colors)
            TagColorSwatch(
              color: c,
              selected: selected == c,
              onTap: () => onSelected(c),
            ),
        ],
      ),
    );
  }
}

class TagColorSwatch extends StatelessWidget {
  const TagColorSwatch({
    super.key,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final int color;
  final bool selected;
  final VoidCallback onTap;

  /// The painted circle's diameter.
  static const double size = 28;

  /// What a screen reader calls it: the colour's name, or its hex code for
  /// one outside the palette (owner, 2026-11-28, SET-54.16 A).
  static String label(AppLocalizations l10n, int color) => l10n.tagColorLabel(
    TagContentPalette.nameOf(l10n, color) ??
        '#${color.toRadixString(16).padLeft(8, '0').substring(2)}',
  );

  @override
  Widget build(BuildContext context) => Semantics(
    label: label(AppLocalizations.of(context), color),
    selected: selected,
    button: true,
    child: ControlHitTarget(
      child: Material(
        color: TagContentPalette.swatch(color),
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          customBorder: const CircleBorder(),
          child: SizedBox(
            width: size,
            height: size,
            child: selected
                ? Icon(
                    Icons.check,
                    color: TagContentPalette.selectionInk(color),
                    size: 20,
                  )
                : null,
          ),
        ),
      ),
    ),
  );
}
