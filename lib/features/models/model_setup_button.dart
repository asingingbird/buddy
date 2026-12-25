import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';

/// The same setup destination on every conversation's empty-model surface.
class ModelSetupButton extends StatelessWidget {
  const ModelSetupButton({super.key});

  @override
  Widget build(BuildContext context) => FilledButton(
    onPressed: () => context.push('/settings/providers'),
    // Centred lines once it wraps, under the centred title and text (owner,
    // 2026-11-11, XC-47).
    child: Text(
      AppLocalizations.of(context).providerTitle,
      textAlign: TextAlign.center,
    ),
  );
}
