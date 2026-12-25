import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../services/image/image_provider_error.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_text_context_menu.dart';
import 'draw_controller.dart';

/// Provider prose is untrusted diagnostic data, never Markdown or instructions.
class DrawFailurePanel extends StatelessWidget {
  const DrawFailurePanel({super.key, required this.failure});
  final DrawFailure failure;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final label = drawFailureLabel(l10n, failure);
    final details = switch (failure) {
      DrawBackendFailure(error: final ImageProviderError error) =>
        error.providerDetails,
      _ => null,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (label != null)
          Text(
            label,
            style: Theme.of(
              context,
            ).textTheme.bodyMedium?.copyWith(color: context.appInk),
          ),
        if (details != null)
          ExpansionTile(
            key: ValueKey(details),
            initiallyExpanded: false,
            tilePadding: EdgeInsets.zero,
            dense: true,
            minTileHeight: 48,
            shape: const Border(),
            collapsedShape: const Border(),
            childrenPadding: const EdgeInsets.only(bottom: AppSpacing.sm),
            // 13/14 of the body text, following Text size: a dense tile
            // sets 13 px over the theme (owner, 2026-11-30, SET-57.1 A).
            title: Text(
              l10n.drawProviderDetails,
              style: TextStyle(
                fontSize: AppTypography.scaled(context, 13 / 14),
              ),
            ),
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: SelectableText(
                  details,
                  style: Theme.of(context).textTheme.bodyMedium,
                  contextMenuBuilder: appTextContextMenu,
                ),
              ),
            ],
          ),
      ],
    );
  }
}
