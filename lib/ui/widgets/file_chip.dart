import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../app_icons.dart';
import '../tokens.dart';

/// A file attached to a prompt, as a small chip: a paper clip and the file's
/// name on one line ending in "…" (CHAT-33.6). Chat's bubbles and the share
/// list's prompts draw the same chip (owner, 2026-11-15, CHAT-37.2 A).
class FileChip extends StatelessWidget {
  const FileChip(this.name, {super.key});

  /// The file's name; an empty one shows as "Unnamed file".
  final String name;

  @override
  Widget build(BuildContext context) {
    return Chip(
      avatar: const Icon(AppIcons.attachFile, size: 16),
      label: Text(
        name.isEmpty
            ? AppLocalizations.of(context).chatAttachmentUnnamed
            : name,
        overflow: TextOverflow.ellipsis,
      ),
      visualDensity: VisualDensity.compact,
    );
  }
}

/// A prompt's files as [FileChip]s in a row that wraps, 4 px apart. With
/// [max], only the first [max], then a "+N more" chip for the rest, as the
/// share list shows (pictures stop at 8 there too; owner, 2026-11-15,
/// CHAT-37.2 follow-up). Chat's bubble shows them all.
class FileChips extends StatelessWidget {
  const FileChips(
    this.names, {
    super.key,
    this.max,
    this.inParentLabel = false,
  });

  final List<String> names;
  final int? max;

  /// Whether what the chips say is part of the label of the node around
  /// them, one line each, rather than a node per chip: where that node reads
  /// the text under them too (the share list's turn), so the files are said
  /// first, as drawn (UNC-337).
  final bool inParentLabel;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final shown = max == null || names.length <= max!
        ? names
        : names.take(max!).toList();
    final rest = names.length - shown.length;
    final chips = Wrap(
      spacing: AppSpacing.xs,
      runSpacing: AppSpacing.xs,
      children: [
        for (final name in shown) FileChip(name),
        if (rest > 0)
          Chip(
            label: Text(l10n.shareFilesMore(rest)),
            visualDensity: VisualDensity.compact,
          ),
      ],
    );
    if (!inParentLabel) return chips;
    return Semantics(
      label: [
        for (final name in shown)
          name.isEmpty ? l10n.chatAttachmentUnnamed : name,
        if (rest > 0) l10n.shareFilesMore(rest),
      ].join('\n'),
      child: ExcludeSemantics(child: chips),
    );
  }
}
