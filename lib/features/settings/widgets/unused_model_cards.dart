import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/byte_size.dart';
import '../../../l10n/app_localizations.dart';
import '../../../services/notification/durable_removal.dart';
import '../../../ui/app_icons.dart';
import '../../../ui/tokens.dart';
import '../../../ui/widgets/confirm_destructive_dialog.dart';
import '../../../ui/widgets/min_row_height.dart';
import 'settings_section.dart';

/// One model on disk that its catalog no longer offers, as Unused models on
/// disk lists it.
class UnusedModelEntry {
  const UnusedModelEntry({
    required this.removalKey,
    required this.name,
    required this.status,
    required this.sizeBytes,
    required this.delete,
  });

  /// Its key in [deferredItemRemovalsProvider] while Delete can be undone.
  final String removalKey;
  final String name;

  /// "No longer used", or "Replaced by …" for a retired model.
  final String status;
  final int sizeBytes;

  /// Deletes its files once Undo has closed.
  final Future<void> Function(Ref owner) delete;
}

/// Unused models on disk: a heading and a card per model, each with a red
/// Delete that asks first and offers Undo for eight seconds (speech since
/// e55630d1, OCR since the owner's 2026-11-24 request). Nothing removes
/// these files but the user.
class UnusedModelCards extends ConsumerWidget {
  const UnusedModelCards({
    super.key,
    required this.entries,
    this.followsCard = false,
  });

  final List<UnusedModelEntry> entries;

  /// Whether a model card stands right above, so the gap is a card gap.
  final bool followsCard;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final pending = ref.watch(deferredItemRemovalsProvider);
    final visible = entries
        .where((entry) => !pending.contains(entry.removalKey))
        .toList();
    return visible.isEmpty
        ? const SizedBox.shrink()
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(height: followsCard ? AppSpacing.md : AppSpacing.lg),
              SettingsSectionLabel(label: l10n.speechUnusedModelsTitle),
              const SizedBox(height: AppSpacing.sm),
              for (final entry in visible)
                // The 8 px gap every other model card on the page
                // keeps (owner, 2026-11-11, SET-33.4).
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                  child: SettingsCard(
                    // Name, status and size: three lines in a 72 px card or
                    // more, centred, as Settings' other rows keep (owner,
                    // 2026-11-28, SET-54.12 A).
                    child: MinRowHeight(
                      child: ListTile(
                        // The on-device cards' 8 px end padding, so Delete
                        // ends in their controls' column (owner,
                        // 2026-11-18, SET-45.4 A).
                        contentPadding: const EdgeInsets.fromLTRB(
                          AppSpacing.md,
                          0,
                          AppSpacing.sm,
                          0,
                        ),
                        title: Text(entry.name),
                        subtitle: Text(
                          '${entry.status}\n'
                          '${formatByteSize(entry.sizeBytes, style: ByteSizeStyle.model)}',
                        ),
                        trailing: Tooltip(
                          message: l10n.modelActionDelete,
                          excludeFromSemantics: true,
                          child: IconButton(
                            // Red, as every Delete (owner, 2026-11-19,
                            // MENU-2 A note).
                            icon: Semantics(
                              label: l10n.modelNamedDelete(entry.name),
                              child: Icon(
                                AppIcons.delete,
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                            onPressed: () async {
                              final confirmed = await confirmDestructive(
                                context,
                                title: l10n.confirmDestructiveTitle(entry.name),
                                body: l10n.confirmDestructiveModel,
                                actionLabel: l10n.actionDelete,
                              );
                              if (!confirmed || !context.mounted) return;
                              ref
                                  .read(deferredItemRemovalsProvider.notifier)
                                  .remove(
                                    entry.removalKey,
                                    entry.delete,
                                    successMessage: l10n.historyItemDeleted,
                                    failureMessage:
                                        l10n.removalModelFilesFailed,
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
