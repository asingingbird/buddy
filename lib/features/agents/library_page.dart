import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/log.dart';
import '../../l10n/app_localizations.dart';
import '../../services/notification/notification_service.dart';
import '../../ui/app_icons.dart';
import '../../ui/on_screen_keyboard.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/file_drop_target.dart';
import '../../ui/widgets/speed_dial_button.dart';
import '../../ui/widgets/top_bar.dart';
import 'agents_search_row.dart';

/// Builds a library page's list: the [query] it filters by, its [search] row
/// and the [room] the floating New button takes at the list's foot (see
/// [AgentsSearchPage]).
typedef LibraryListBuilder =
    Widget Function(String query, Widget search, double room);

/// Imports a file into a library page: the one [dropped] on it, or, with
/// none, one the user picks.
typedef LibraryImportRun =
    Future<void> Function(
      BuildContext context,
      WidgetRef ref, {
      XFile? dropped,
    });

/// A library page's Import: the New button's Import and files dropped on
/// the page below its search row (owner, 2026-11-16, request 34; in the New
/// button since 2026-11-21).
@immutable
class LibraryImport {
  const LibraryImport({
    required this.run,
    required this.dropHint,
    required this.refused,
  });

  /// Imports a picked file, or a dropped one: the user's original, read and
  /// never deleted. Several dropped together are imported in turn.
  final LibraryImportRun run;

  /// Shown over the page while files are dragged over it.
  final String dropHint;

  /// The warning for a dropped folder, or a dropped file that can't be read.
  final String refused;
}

/// Settings › Agents and Settings › Skills (design §5.1): a title, a
/// searchable list and the round New button at the foot, whose ways to make
/// one (Import, Workshop, From scratch) fan out around it (owner,
/// 2026-11-21). Settings › MCP servers is the same page.
///
/// The Agents and Skills pages' Import takes either kind of file, as it
/// always has: an agent file brings its skills along, so both pages offer it.
class LibraryPage extends ConsumerStatefulWidget {
  const LibraryPage({
    super.key,
    required this.title,
    required this.newLabel,
    required this.onNew,
    required this.onWorkshop,
    required this.list,
    this.import,
  });

  final String title;

  /// The New button's name, and its From scratch.
  final String newLabel;
  final VoidCallback onNew;

  /// The New button's Workshop: the helper makes one with the user.
  final VoidCallback onWorkshop;

  final LibraryListBuilder list;

  /// The New button's Import and the page's file drops; none without it.
  final LibraryImport? import;

  @override
  ConsumerState<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends ConsumerState<LibraryPage> {
  /// The query, kept here so it survives the list's rebuilds.
  final _search = TextEditingController();
  String _query = '';

  /// The floating New button, and the list it floats over, measured for the
  /// room the button takes at the list's foot ([_buttonRoom]).
  final _buttonKey = GlobalKey();
  final _pagesKey = GlobalKey();

  /// How much of the list's foot the button covers, with a small gap: the
  /// list ends with this much, so its last row scrolls clear of the button
  /// (AGT-33 line 7). Measured after each layout, as the button grows with
  /// the text; the 96 px the lists used to keep until it is.
  double _buttonRoom = AppSpacing.xl * 3;

  void _measureButton() {
    if (!mounted) return;
    final button = _buttonKey.currentContext?.findRenderObject();
    final pages = _pagesKey.currentContext?.findRenderObject();
    if (button is! RenderBox || pages is! RenderBox) return;
    if (!button.hasSize || !pages.hasSize) return;
    final foot = pages.localToGlobal(Offset(0, pages.size.height)).dy;
    final room = foot - button.localToGlobal(Offset.zero).dy + AppSpacing.sm;
    if ((room - _buttonRoom).abs() > 0.5) setState(() => _buttonRoom = room);
  }

  /// Has the focus while the search field has it, for the keyboard fold in
  /// [build].
  final _searchScope = FocusNode(canRequestFocus: false, skipTraversal: true);

  @override
  void initState() {
    super.initState();
    _searchScope.addListener(_refold);
  }

  void _refold() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _search.dispose();
    _searchScope.removeListener(_refold);
    _searchScope.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final import = widget.import;
    WidgetsBinding.instance.addPostFrameCallback((_) => _measureButton());
    // With an on-screen keyboard up for the search in a window too short for
    // the toolbar, the search row and one row (a phone on its side), the
    // toolbar folds and the New button hides, as Chat's and the Workshop's
    // headers fold; both return when the keyboard closes (owner, 2026-11-11,
    // AGT-38.3). Decided from their full heights, so the fold never undoes
    // itself.
    final page =
        MediaQuery.sizeOf(context).height -
        MediaQuery.viewInsetsOf(context).bottom -
        MediaQuery.paddingOf(context).top;
    final searchRow = _searchScope.hasFocus && onScreenKeyboardUp(context)
        ? focusedAgentsSearchRowHeight()
        : null;
    final fold =
        searchRow != null &&
        page - kToolbarHeight <
            searchRow +
                AgentsSearchPage.listGap +
                agentsRowLeastHeight(context);
    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        toolbarHeight: fold ? 0 : kToolbarHeight,
        leading: fold ? const SizedBox.shrink() : const TopBarBackButton(),
        leadingWidth: fold ? 0 : topBarLeadingWidth(1),
        title: fold ? null : Text(widget.title),
      ),
      floatingActionButton: fold
          ? null
          : SpeedDialButton(
              key: _buttonKey,
              tooltip: widget.newLabel,
              actions: [
                if (import != null)
                  SpeedDialAction(
                    icon: AppIcons.importFile,
                    label: l10n.agentImport,
                    onPressed: () => import.run(context, ref),
                  ),
                SpeedDialAction(
                  icon: AppIcons.workshop,
                  label: l10n.agentNewInWorkshop,
                  onPressed: widget.onWorkshop,
                ),
                SpeedDialAction(
                  icon: AppIcons.edit,
                  label: l10n.agentNewFromScratch,
                  onPressed: widget.onNew,
                ),
              ],
            ),
      // Only watches the search field's focus: it adds no node of its own,
      // which would take in the whole page as the field's (REG-267 line
      // 10).
      body: Focus(
        focusNode: _searchScope,
        includeSemantics: false,
        child: KeyedSubtree(
          key: _pagesKey,
          child: LibraryDropScope(
            drop: import == null ? null : _drop(import),
            child: widget.list(
              _query,
              AgentsSearchRow(
                controller: _search,
                onChanged: (v) => setState(() => _query = v),
              ),
              _buttonRoom,
            ),
          ),
        ),
      ),
    );
  }

  /// Files dropped on the page below its search row, each imported in turn
  /// as Import imports a picked one (owner, 2026-11-16, request 34); one
  /// that can't be read is refused and the rest still come in.
  FileDropHandler _drop(LibraryImport import) => FileDropHandler(
    hint: import.dropHint,
    onFiles: (files) async {
      for (final file in files) {
        if (!mounted) return;
        try {
          await import.run(context, ref, dropped: file);
        } catch (error) {
          if (mounted) _refuse(import, error);
        }
      }
    },
    onError: (error, _) => _refuse(import, error),
  );

  /// The import's warning for a dropped folder or a file it can't read.
  void _refuse(LibraryImport import, Object error) {
    AppLog.warn('library', '${import.refused} (${error.runtimeType})');
    ref
        .read(notificationServiceProvider.notifier)
        .flash(import.refused, level: NotificationLevel.warning);
  }
}
