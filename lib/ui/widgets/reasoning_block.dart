import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../app_icons.dart';
import '../tokens.dart';
import 'app_markdown.dart';
import 'text_search.dart';

class ReasoningBlock extends StatelessWidget {
  const ReasoningBlock({super.key, required this.text, required this.fontSize});

  final String text;

  /// Follows the chat content font size (−2) rather than a fixed theme size.
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Material(
      color: Colors.transparent,
      child: Theme(
        data: theme.copyWith(
          dividerColor: Colors.transparent,
          // Match _SearchesBlock so the "Thinking" tab aligns with the "N web
          // searches" tab (same inset, density, and rounded shape).
          listTileTheme: theme.listTileTheme.copyWith(
            visualDensity: VisualDensity.compact,
            minVerticalPadding: 0,
          ),
        ),
        child: ExpansionTile(
          dense: true,
          minTileHeight: 32,
          tilePadding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: 0,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
          collapsedShape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
          childrenPadding: const EdgeInsets.only(
            left: AppSpacing.sm,
            right: AppSpacing.sm,
            bottom: AppSpacing.sm,
          ),
          title: Row(
            children: [
              Icon(
                AppIcons.reasoningEffort,
                size: 16,
                color: theme.colorScheme.outline,
              ),
              const SizedBox(width: AppSpacing.xs),
              Text(
                l10n.chatThinking,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontSize: fontSize,
                ),
              ),
            ],
          ),
          children: [
            Align(
              alignment: Alignment.centerLeft,
              // Markdown, like the reply itself. Models write their reasoning
              // in the same markdown they write everything else — headings,
              // lists, bold — and a plain Text showed all of it as raw source.
              // Tinted (accent) so it still reads as distinct from the neutral
              // response text, not just muted grey.
              // Not searched: the search counts the reply alone.
              child: SearchHighlight.none(
                child: AppMarkdown(
                  data: text,
                  fontSize: fontSize,
                  textColor: context.appAccent.withValues(alpha: 0.85),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
