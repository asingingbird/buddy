import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../domain/entities/provider.dart' as ent;
import '../../l10n/app_localizations.dart';
import '../app_icons.dart';
import '../tokens.dart';
import 'first_line_icon.dart';

/// Tells the user which providers still need an API key.
///
/// Shared because the gap is not specific to one screen: a backup restored
/// without its keys (exported without them, or API keys left off on restore)
/// brings EVERY cloud provider back keyless at once — the provider list and
/// the cloud speech section alike. Showing it in only one of them left
/// voice models silently unusable, with the explanation on a screen the user had
/// no reason to open.
///
/// Renders nothing when [providers] is empty, so callers can pass an unfiltered
/// keyless list without guarding first.
class MissingKeyBanner extends StatelessWidget {
  const MissingKeyBanner({super.key, required this.providers});

  /// The providers with no key stored. Use [keylessAmong] to build it.
  final List<ent.Provider> providers;

  /// The subset of [all] that has no API key.
  ///
  /// The synthetic `local` provider runs local weights and has no key to add,
  /// and one saved without a key ([ent.Provider.keyless]) needs none.
  static List<ent.Provider> keylessAmong(Iterable<ent.Provider> all) => [
    for (final p in all)
      if (p.keyPreview.isEmpty && p.id != ent.kLocalProviderId && !p.keyless) p,
  ];

  @override
  Widget build(BuildContext context) {
    if (providers.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final names = providers.map((p) => p.name).join(l10n.listSeparator);
    final textStyle = theme.textTheme.bodySmall?.copyWith(
      color: cs.onErrorContainer,
    );
    const keySize = 24.0;
    // A line shorter than the key starts lower, so its middle is the key's.
    final textTop = math.max(
      0.0,
      (keySize - textLineHeight(context, textStyle)) / 2,
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: cs.errorContainer.withValues(alpha: 0.8),
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: cs.onErrorContainer.withValues(alpha: 0.1)),
        ),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          // A status row: the key on the message's first line, however many
          // lines it wraps to (owner, 2026-11-11, XC-50.6).
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FirstLineIcon(
                AppIcons.apiKeyMissing,
                style: textStyle,
                size: keySize,
                color: cs.onErrorContainer,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(top: textTop),
                  child: Text(
                    providers.length == 1
                        ? l10n.providerMissingKeySingle(names)
                        : l10n.providerMissingKeyMultiple(names),
                    style: textStyle,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
