import 'package:material_ui/material_ui.dart';

import '../../ui/tokens.dart';
import '../../ui/widgets/file_drop_target.dart';
import '../../ui/widgets/search_box.dart';

/// The file drops a library page takes, for the [AgentsSearchPage] in it to
/// place below its search row (owner, 2026-11-16, request 34): the page
/// gives it, the lists it builds needn't carry it.
class LibraryDropScope extends InheritedWidget {
  const LibraryDropScope({super.key, required this.drop, required super.child});

  /// None on a page without Import.
  final FileDropHandler? drop;

  static FileDropHandler? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<LibraryDropScope>()?.drop;

  @override
  bool updateShouldNotify(LibraryDropScope oldWidget) => drop != oldWidget.drop;
}

/// The search row at the top of the Agents and Skills pages' lists.
///
/// Each list puts this row in its own scroll view, so in a short window it
/// scrolls with the rows as one page ([AgentsSearchPage]).
class AgentsSearchRow extends StatelessWidget {
  const AgentsSearchRow({super.key, required this.onChanged, this.controller});

  final ValueChanged<String> onChanged;

  /// The page's query, kept by the page so it survives the list's rebuilds.
  final TextEditingController? controller;

  @override
  Widget build(BuildContext context) {
    // In line with the rows, 16 px from the sides (AGT-38.12),
    // and clear of a side system bar or cutout, as the rows (XC-46).
    return SafeArea(
      top: false,
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.sm,
        ),
        child: SearchBox(controller: controller, onChanged: onChanged),
      ),
    );
  }
}

/// The height of the [AgentsSearchRow] whose field has the focus, as last
/// laid out; null when no search field has it.
double? focusedAgentsSearchRowHeight() {
  RenderBox? row;
  FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
    if (e.widget is! AgentsSearchRow) return true;
    final box = e.findRenderObject();
    if (box is RenderBox && box.hasSize) row = box;
    return false;
  });
  return row?.size.height;
}

/// The least height of an Agents-screen row: its name on one line and one
/// line under it, with a list tile's padding, or a two-line tile's height if
/// that is more.
double agentsRowLeastHeight(BuildContext context) {
  final theme = Theme.of(context);
  final tiles = ListTileTheme.of(context);
  double line(TextStyle? style) {
    final painter = TextPainter(
      text: TextSpan(text: 'M', style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final height = painter.height;
    painter.dispose();
    return height;
  }

  final name = line(tiles.titleTextStyle ?? theme.textTheme.bodyLarge);
  final detail = line(tiles.subtitleTextStyle ?? theme.textTheme.bodyMedium);
  return (name + detail + 2 * AppSpacing.sm).clamp(72.0, double.infinity);
}

/// A tab's [search] row above its list, while that leaves the list room for
/// a row clear of the screen's floating New button ([buttonRoom], the height
/// the button takes at the page's foot); in a shorter page, such as a phone
/// on its side at OS text ×2, the row scrolls with the list as one page
/// (AGT-33 line 7: the fixed row left 30 px above the button, so no
/// row's buttons could be uncovered). Either way the list ends with
/// [buttonRoom], so its last row scrolls clear of the button, and a
/// [message] in place of rows sits above the button: in a page too short
/// for the search row, the message and the button, the page opens scrolled
/// to its end, or short of it where the end would take the message's top
/// above the page's, so the whole message shows above the button; not while
/// the search field has the focus (owner, 2026-11-11, AGT-38.5).
class AgentsSearchPage extends StatefulWidget {
  const AgentsSearchPage({
    super.key,
    required this.search,
    required this.buttonRoom,
    this.message,
    this.list,
  }) : assert((message == null) != (list == null));

  final Widget search;
  final double buttonRoom;

  /// Shown in place of the list, centred above the button, with
  /// [AgentsSearchPage.messagePadding] around it, and read out as it comes
  /// ("No matches" while typing), on every library page (XC-58 line 4).
  final Widget? message;

  /// Around a [message] on every side.
  static const messagePadding = EdgeInsets.all(AppSpacing.xl);

  /// The room the list keeps at its top, under the search row's own 8 px,
  /// so its first row (or MCP servers' intro) starts 16 px under the field,
  /// as every list's first item under a search field (the layer rule,
  /// DESIGN.md §4).
  static const listGap = AppSpacing.sm;

  /// The list, with [header] at its top (the search row and [listGap] under
  /// it while the page is one, [listGap] alone otherwise) and [end] of
  /// padding at its end.
  final Widget Function(Widget? header, double end)? list;

  @override
  State<AgentsSearchPage> createState() => _AgentsSearchPageState();
}

class _AgentsSearchPageState extends State<AgentsSearchPage> {
  /// Keeps the search row, its text and focus, as the page moves it.
  final _searchKey = GlobalKey();

  /// Has the focus while the search field has it.
  final _searchFocus = FocusNode(canRequestFocus: false, skipTraversal: true);

  /// The message's scroll and the message itself, measured once laid out
  /// to open the page where the message shows above the button.
  final _messageScroll = ScrollController();
  final _messageKey = GlobalKey();

  /// Whether the message page has been opened where it shows the message:
  /// once each time a message takes the list's place.
  bool _messageOpened = false;

  @override
  void dispose() {
    _searchFocus.dispose();
    _messageScroll.dispose();
    super.dispose();
  }

  /// Opens the message page at its end, or where the message's top reaches
  /// the page's top if that comes first; decided again after each layout
  /// until the page is too short for the message, and not once it has been
  /// scrolled.
  void _openMessage() {
    if (!mounted || _messageOpened || !_messageScroll.hasClients) return;
    if (_searchFocus.hasFocus) return;
    final position = _messageScroll.position;
    final page = context.findRenderObject();
    final message = _messageKey.currentContext?.findRenderObject();
    if (page is! RenderBox || message is! RenderBox || !message.hasSize) {
      return;
    }
    if (position.maxScrollExtent <= 0) return;
    _messageOpened = true;
    if (position.pixels != 0) return;
    final top =
        message.localToGlobal(Offset.zero).dy -
        page.localToGlobal(Offset.zero).dy;
    position.jumpTo(top.clamp(0.0, position.maxScrollExtent));
  }

  /// The search row's height as last laid out; null before.
  double? _searchHeight() {
    final box = _searchKey.currentContext?.findRenderObject();
    return box is RenderBox && box.hasSize ? box.size.height : null;
  }

  @override
  Widget build(BuildContext context) {
    final search = KeyedSubtree(
      key: _searchKey,
      child: Focus(focusNode: _searchFocus, child: widget.search),
    );
    final room = agentsRowLeastHeight(context);
    // The page below the search row takes dropped files, where the page
    // gives any ([LibraryDropScope]); in a page that scrolls as one, the
    // whole page, as the row scrolls away with it.
    final drop = LibraryDropScope.maybeOf(context);
    Widget dropping(Widget child) => drop == null
        ? child
        : FileDropTarget(
            hint: drop.hint,
            onFiles: drop.onFiles,
            onError: drop.onError,
            enabled: drop.enabled,
            child: child,
          );
    return LayoutBuilder(
      builder: (context, constraints) {
        final searchHeight = _searchHeight();
        if (searchHeight == null) {
          // Decided again once the row is laid out.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) setState(() {});
          });
        }
        const gap = SizedBox(height: AgentsSearchPage.listGap);
        final onePage =
            searchHeight != null &&
            constraints.maxHeight -
                    searchHeight -
                    AgentsSearchPage.listGap -
                    widget.buttonRoom <
                room;
        final message = widget.message;
        if (message != null) {
          final centred = Padding(
            padding: EdgeInsets.only(bottom: widget.buttonRoom),
            // Clear of a side system bar or cutout, as the search row
            // (XC-46; XC-58 line 1).
            child: SafeArea(
              top: false,
              bottom: false,
              child: Center(
                child: Padding(
                  padding: AgentsSearchPage.messagePadding,
                  child: KeyedSubtree(
                    key: _messageKey,
                    child: Semantics(liveRegion: true, child: message),
                  ),
                ),
              ),
            ),
          );
          WidgetsBinding.instance.addPostFrameCallback((_) => _openMessage());
          return CustomScrollView(
            controller: _messageScroll,
            slivers: [
              SliverToBoxAdapter(child: search),
              SliverFillRemaining(
                hasScrollBody: false,
                child: dropping(centred),
              ),
            ],
          );
        }
        _messageOpened = false;
        final list = widget.list!;
        if (onePage) {
          return dropping(
            list(
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [search, gap],
              ),
              widget.buttonRoom,
            ),
          );
        }
        return Column(
          children: [
            search,
            Expanded(child: dropping(list(gap, widget.buttonRoom))),
          ],
        );
      },
    );
  }
}
