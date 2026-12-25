import 'package:material_ui/material_ui.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../../ui/app_icons.dart';
import '../../../../ui/tokens.dart';
import '../../../../ui/widgets/min_row_height.dart';
import '../../../../ui/widgets/whole_words_text.dart';

/// The checkbox selects a scope; the separate row target refines its contents.
///
/// The box and the title line up with the `CheckboxListTile`s of the card
/// above: the box centred 36 px in, the title starting 72 px in (DATA-46.2).
class BackupHistoryScopeRow extends StatelessWidget {
  const BackupHistoryScopeRow({
    super.key,
    required this.title,
    required this.summary,
    required this.value,
    required this.onToggle,
    required this.onChoose,
    this.empty = false,
  });
  final String title;
  final String summary;
  final bool? value;
  final VoidCallback onToggle;
  final VoidCallback onChoose;
  final bool empty;

  static const double _box = 44;
  static const double _boxCentre = 36;
  static const double _titleStart = 72;
  static const double _chevron = 18;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final titleStyle = theme.textTheme.bodyLarge;
    final summaryText = empty ? l10n.backupHistoryEmpty : summary;
    final summaryStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final chooseStyle = theme.textTheme.labelMedium?.copyWith(
      color: theme.colorScheme.primary,
    );
    return Row(
      children: [
        Padding(
          padding: const EdgeInsets.only(left: _boxCentre - _box / 2),
          child: Tooltip(
            message: l10n.backupToggleAllTooltip,
            child: SizedBox(
              width: _box,
              height: _box,
              child: Checkbox(
                tristate: true,
                value: value,
                onChanged: empty ? null : (_) => onToggle(),
                semanticLabel: title,
              ),
            ),
          ),
        ),
        Container(width: 1, height: 36, color: context.appHairline),
        Expanded(
          child: Semantics(
            button: !empty,
            enabled: !empty,
            child: InkWell(
              onTap: empty ? null : onChoose,
              // 72 px or more, its words centred, as the Include rows above
              // (owner, 2026-11-27, SET51.17-SCOPE B).
              child: MinRowHeight(
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(
                    start: _titleStart - _boxCentre - _box / 2 - 1,
                    end: AppSpacing.md,
                    top: AppSpacing.sm,
                    bottom: AppSpacing.sm,
                  ),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      // The word Choose gives way where a word of the title or
                      // the summary wouldn't fit beside it; the chevron stays
                      // and the whole row still opens the picker (DATA-45).
                      final longest = [
                        WholeWordsText.longestWord(
                          context,
                          title,
                          style: titleStyle,
                        ),
                        WholeWordsText.longestWord(
                          context,
                          summaryText,
                          style: summaryStyle,
                        ),
                      ].reduce((a, b) => a > b ? a : b);
                      final choose = TextPainter(
                        text: TextSpan(
                          text: l10n.backupChooseItems,
                          style: chooseStyle,
                        ),
                        textDirection: Directionality.of(context),
                        textScaler: MediaQuery.textScalerOf(context),
                      )..layout();
                      final chooseWidth = choose.width;
                      choose.dispose();
                      final showChoose =
                          constraints.maxWidth -
                              AppSpacing.sm -
                              chooseWidth -
                              AppSpacing.xs -
                              _chevron >=
                          longest;
                      return Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(title, style: titleStyle),
                                const SizedBox(height: AppSpacing.xs),
                                Text(summaryText, style: summaryStyle),
                              ],
                            ),
                          ),
                          if (!empty) ...[
                            const SizedBox(width: AppSpacing.sm),
                            if (showChoose) ...[
                              Text(l10n.backupChooseItems, style: chooseStyle),
                              const SizedBox(width: AppSpacing.xs),
                            ],
                            Icon(
                              AppIcons.chevron,
                              size: _chevron,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ],
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
