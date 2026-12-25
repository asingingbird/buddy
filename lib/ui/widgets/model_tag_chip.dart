import 'package:material_ui/material_ui.dart';

import '../../domain/entities/provider.dart' as ent;
import '../../l10n/app_localizations.dart';
import '../tag_content_palette.dart';
import 'tag_pill.dart';

/// A tag on a model's row: the small [TagPill], its name whole however long
/// (owner, 2026-11-24, SET-47 line 5 A).
class ModelTagChip extends StatelessWidget {
  const ModelTagChip({super.key, required this.tag});

  final ent.Tag tag;

  @override
  Widget build(BuildContext context) => TagPill(
    label: ent.tagLabel(AppLocalizations.of(context), tag),
    compact: true,
    fill: TagContentPalette.swatch(tag.colorValue).withValues(alpha: 0.18),
    outline: TagContentPalette.swatch(tag.colorValue).withValues(alpha: 0.5),
  );
}
