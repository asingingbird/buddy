import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../data/repos/repos_provider.dart';
import '../../../l10n/app_localizations.dart';
import '../../../ui/tokens.dart';

/// Settings key recording that the Workshop's introduction was read.
const kWorkshopIntroSeenKey = 'workshop.introSeen';

/// Shows the Workshop's introduction once, the first time the Workshop opens
/// (its tool or Edit with AI): what it is, what it does and how to use it,
/// and that ordinary chats belong in Chat (owner, 2026-11-16). Closing it, by
/// its button or outside it, is stored locally; "Delete all data" clears it,
/// so it shows again.
Future<void> showWorkshopIntroIfNeeded(
  BuildContext context,
  WidgetRef ref,
) async {
  final settings = ref.read(settingsRepoProvider);
  if (await settings.getBool(kWorkshopIntroSeenKey) ?? false) return;
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (_) => const WorkshopIntroDialog(),
  );
  await settings.setBool(kWorkshopIntroSeenKey, true);
}

/// The Workshop's first-open introduction.
class WorkshopIntroDialog extends StatelessWidget {
  const WorkshopIntroDialog({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.workshopIntroTitle),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.workshopIntroWhat),
            const SizedBox(height: AppSpacing.sm),
            Text(l10n.workshopIntroHow),
            const SizedBox(height: AppSpacing.sm),
            Text(l10n.workshopIntroNotChat),
          ],
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.actionGotIt),
        ),
      ],
    );
  }
}
