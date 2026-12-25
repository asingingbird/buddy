import 'package:material_ui/material_ui.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../../services/crypto/passphrase_policy.dart';
import '../../../../ui/app_icons.dart';
import '../../../../ui/tokens.dart';
import '../../../../ui/widgets/first_line_icon.dart';
import '../../../../ui/widgets/whole_words_text.dart';

class BackupPassphraseRulesGrid extends StatelessWidget {
  const BackupPassphraseRulesGrid({super.key, required this.passphrase});
  final String passphrase;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final flaws = passphrase.isEmpty
        ? PassphraseFlaw.values
        : passphraseFlaws(passphrase);
    TextStyle? ruleStyle(PassphraseFlaw rule) =>
        theme.textTheme.bodySmall?.copyWith(
          color: flaws.contains(rule)
              ? theme.colorScheme.onSurfaceVariant
              : context.appInk,
          fontWeight: flaws.contains(rule) ? FontWeight.w400 : FontWeight.w500,
        );
    final rules = <PassphraseFlaw, String>{
      PassphraseFlaw.tooShort: l10n.backupPassphraseRuleLength(
        kMinBackupPassphraseLength,
      ),
      PassphraseFlaw.noUppercase: l10n.backupPassphraseRuleUpper,
      PassphraseFlaw.noLowercase: l10n.backupPassphraseRuleLower,
      PassphraseFlaw.noDigit: l10n.backupPassphraseRuleDigit,
      PassphraseFlaw.noSymbol: l10n.backupPassphraseRuleSymbol,
      PassphraseFlaw.common: l10n.backupRuleUncommon,
    };
    return LayoutBuilder(
      builder: (context, constraints) {
        // Two columns where every rule's longest word fits its column beside
        // the icon; otherwise one, so no word is split (DATA-45). Measured in
        // the met rule's weight, so typing doesn't move the grid.
        final column = (constraints.maxWidth - AppSpacing.sm) / 2;
        final text = column - 16 - AppSpacing.xs - AppSpacing.actionGap;
        final twoColumns =
            constraints.maxWidth >= 280 &&
            rules.entries.every(
              (rule) =>
                  WholeWordsText.longestWord(
                    context,
                    rule.value,
                    style: ruleStyle(
                      rule.key,
                    )?.copyWith(fontWeight: FontWeight.w500),
                  ) <=
                  text,
            );
        final width = twoColumns ? column : constraints.maxWidth;
        return Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.xs,
          children: [
            for (final rule in rules.entries)
              SizedBox(
                width: width,
                child: Semantics(
                  label: l10n.backupRuleState(
                    rule.value,
                    flaws.contains(rule.key)
                        ? l10n.backupRuleMissing
                        : l10n.backupRuleMet,
                  ),
                  child: ExcludeSemantics(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: AppSpacing.xs,
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          FirstLineIcon(
                            flaws.contains(rule.key)
                                ? AppIcons.roundCheckOff
                                : AppIcons.statusSuccess,
                            style: ruleStyle(rule.key),
                            size: 16,
                            color: flaws.contains(rule.key)
                                ? theme.colorScheme.onSurfaceVariant
                                : theme.colorScheme.primary,
                          ),
                          const SizedBox(
                            width: AppSpacing.xs + AppSpacing.actionGap,
                          ),
                          Expanded(
                            child: Text(rule.value, style: ruleStyle(rule.key)),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
