import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/widgets/error_presenter.dart';
import '../../ui/widgets/scroll_when_short.dart';

export '../../ui/widgets/error_presenter.dart';

/// The message for a tool whose online service couldn't be reached.
String toolServiceError(AppLocalizations l10n) => l10n.toolServiceUnreachable;

/// A tool page's error: the shared panel as the page's whole body, centred
/// and, when the body is too short for it (a phone on its side, the largest
/// text), scrolling to its message's end and Retry (TOOLS-35).
class ToolErrorView extends StatelessWidget {
  const ToolErrorView({super.key, required this.message, this.onRetry});
  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => ScrollWhenShort(
    child: SharedErrorPanel(
      error: message,
      onRetry: onRetry,
      icon: Icons.cloud_off_outlined,
      errorContext: ErrorContext.tool,
    ),
  );
}
