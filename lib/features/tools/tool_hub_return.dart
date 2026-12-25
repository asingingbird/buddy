import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/widgets/top_bar.dart';

/// Whether this tool page was pushed over the Tools hub: the hub opens a tool
/// that is not on the nav bar as a page in the Tools branch, like a Settings
/// sub-page. A tool shown as its own tab is its branch's first page.
bool isPushedToolPage(BuildContext context) =>
    !(ModalRoute.of(context)?.isFirst ?? true);

/// The back arrow of a tool page pushed over the Tools hub, for a SIMPLE tool
/// AppBar (one with no other leading buttons); null on a tab root, so the
/// AppBar shows its default.
///
/// Screens that already have a leading cluster (Chat/Draw/Call) prepend a bare
/// [ToolBackButton] when [isPushedToolPage] and widen `leadingWidth` instead.
Widget? toolBackLeading(BuildContext context) =>
    isPushedToolPage(context) ? const ToolBackButton() : null;

/// "Back to Tools": the Settings sub-pages' back button (platform back icon,
/// [Navigator.maybePop], so the page slides out with its route) with a tooltip
/// naming where it goes. Bare inside a leading cluster; inset on its own.
class ToolBackButton extends StatelessWidget {
  const ToolBackButton({super.key});

  @override
  Widget build(BuildContext context) =>
      TopBarBackButton(tooltip: AppLocalizations.of(context).toolsBackToHub);
}
