import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../services/agents/agent_backup.dart';
import '../../services/agents/agent_loader.dart';
import '../../ui/tokens.dart';
import 'agent_diff.dart';
import 'workshop/changes_pane.dart' show AgentSchemaText;

/// Asks which version to keep when a backup merge brings skills whose name
/// matches one of the user's but whose content differs (design §8): one
/// choice for all, or per skill. Returns null when cancelled.
Future<Map<String, SkillConflictChoice>?> askSkillConflicts(
  BuildContext context,
  List<SkillConflict> conflicts,
) => showDialog<Map<String, SkillConflictChoice>>(
  context: context,
  barrierDismissible: false,
  builder: (_) => _SkillConflictDialog(conflicts: conflicts),
);

class _SkillConflictDialog extends StatefulWidget {
  const _SkillConflictDialog({required this.conflicts});
  final List<SkillConflict> conflicts;

  @override
  State<_SkillConflictDialog> createState() => _SkillConflictDialogState();
}

class _SkillConflictDialogState extends State<_SkillConflictDialog> {
  bool _each = false;
  final _choices = <String, SkillConflictChoice>{};

  Map<String, SkillConflictChoice> _all(SkillConflictChoice c) => {
    for (final x in widget.conflicts) x.key: c,
  };

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    if (!_each) {
      return AlertDialog(
        title: Text(l10n.agentsTabSkills),
        content: Text(l10n.importConflictsAll(widget.conflicts.length)),
        actions: [
          TextButton(
            onPressed: () => setState(() => _each = true),
            // Labels centre their lines once they wrap (XC-47).
            child: Text(l10n.importChooseEach, textAlign: TextAlign.center),
          ),
          TextButton(
            onPressed: () => Navigator.of(
              context,
            ).pop(_all(SkillConflictChoice.useImported)),
            child: Text(l10n.importUseBackup, textAlign: TextAlign.center),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(context).pop(_all(SkillConflictChoice.keepMine)),
            child: Text(l10n.importKeepMine, textAlign: TextAlign.center),
          ),
        ],
      );
    }
    final unanswered = widget.conflicts.any((c) => _choices[c.key] == null);
    return AlertDialog(
      title: Text(l10n.agentsTabSkills),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final c in widget.conflicts) ...[
                Text(
                  l10n.importConflictTitle(c.mine.name),
                  style: theme.textTheme.titleSmall,
                ),
                const SizedBox(height: AppSpacing.xs),
                DiffView(
                  before: AgentSchemaText.skill(c.mine, l10n),
                  after: AgentSchemaText.skill(c.theirs, l10n),
                ),
                const SizedBox(height: AppSpacing.xs),
                SegmentedButton<SkillConflictChoice>(
                  emptySelectionAllowed: true,
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(
                      value: SkillConflictChoice.keepMine,
                      label: Text(
                        l10n.importKeepMine,
                        textAlign: TextAlign.center,
                      ),
                    ),
                    ButtonSegment(
                      value: SkillConflictChoice.useImported,
                      label: Text(
                        l10n.importUseBackup,
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ],
                  selected: {?_choices[c.key]},
                  onSelectionChanged: (s) => setState(() {
                    if (s.isEmpty) {
                      _choices.remove(c.key);
                    } else {
                      _choices[c.key] = s.first;
                    }
                  }),
                ),
                const SizedBox(height: AppSpacing.md),
              ],
              if (unanswered)
                Text(
                  l10n.importAnswerAll,
                  style: TextStyle(color: context.appSecondaryText),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.actionCancel),
        ),
        FilledButton(
          onPressed: unanswered
              ? null
              : () => Navigator.of(context).pop(Map.of(_choices)),
          child: Text(l10n.importAction),
        ),
      ],
    );
  }
}
