import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/list_search.dart';
import '../../data/repos/agent_repo.dart';
import '../../l10n/app_localizations.dart';
import '../../services/agents/agent_registry.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/search_box.dart';
import '../../ui/widgets/tail_kept_text.dart';
import 'agent_avatar.dart';
import 'skill_editor_screen.dart';

/// Picks a library skill to add to an agent (design §5.2): every skill not
/// already on it, with search and "New skill". Returns the skill id.
Future<String?> showSkillPicker(
  BuildContext context, {
  Set<String> exclude = const {},
}) => showAppPickerSheet<String>(
  context: context,
  builder: (context) => _SkillPicker(exclude: exclude),
);

class _SkillPicker extends ConsumerStatefulWidget {
  const _SkillPicker({required this.exclude});
  final Set<String> exclude;

  @override
  ConsumerState<_SkillPicker> createState() => _SkillPickerState();
}

class _SkillPickerState extends ConsumerState<_SkillPicker> {
  String _query = '';

  /// The page that scrolls as one where the list has no room of its own; the
  /// list keeps the sheet's primary scroll.
  final _page = ScrollController();

  /// Keeps the search field, its text and its focus (so the keyboard) as it
  /// moves between the folded and the full layout.
  final _searchKey = GlobalKey();

  /// The least room the list keeps under the title and search before the
  /// three scroll as one: a row's target.
  static const double _room = kMinInteractiveDimension;

  @override
  void dispose() {
    _page.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final library = ref.watch(agentLibraryProvider);
    final loaded = ref.watch(agentRegistryProvider);
    final available = [
      for (final s in library.skills)
        if (!widget.exclude.contains(s.id)) s,
    ];
    // Every word typed, in the name or description, as the Skills page
    // finds them (XC-73.6 A).
    final filter = ListSearch(_query);
    final skills = [
      for (final s in available)
        if (filter.matches([s.name, s.description])) s,
    ];

    Future<void> create() async {
      final navigator = Navigator.of(context);
      final created = await navigator.push<Skill>(
        MaterialPageRoute(builder: (_) => const SkillEditorScreen()),
      );
      if (created != null && mounted) navigator.pop(created.id);
    }

    // As the model picker: while a short on-screen keyboard is up (a phone on
    // its side) the title and New skill fold and the search field is drawn
    // compact at the sheet's top, the results under it; all return when it
    // closes. Else the title and search stay above the list while they leave
    // it a row, and everything scrolls as one page where they don't
    // (XC-50.9).
    final folded = AppPickerSheet.keyboardFoldOf(context);
    final search = Padding(
      key: _searchKey,
      padding: AppPickerSheet.searchPadding(folded: folded),
      child: SearchBox(
        compact: folded,
        onChanged: (v) => setState(() => _query = v),
      ),
    );
    final message = Padding(
      padding: const EdgeInsets.all(AppSpacing.lg),
      // Centred, as the agent picker's: the page's scrolling layout gives
      // the slot the sheet's width, which a bare indicator would fill as an
      // ellipse (REG-303 line 29).
      child: loaded.isLoading
          ? const Center(child: CircularProgressIndicator())
          : Text(
              loaded.hasError
                  ? l10n.errorGeneral
                  : library.skills.isEmpty
                  ? l10n.skillsEmpty
                  : available.isEmpty
                  ? l10n.skillPickerEmpty
                  : l10n.skillPickerNoMatches,
              textAlign: TextAlign.center,
              style: TextStyle(color: context.appSecondaryText),
            ),
    );
    final rows = [
      for (final s in skills)
        ListTile(
          leading: AgentAvatar(
            avatar: s.avatar,
            name: s.name,
            fallback: AppIcons.skill,
            size: 32,
          ),
          title: Text(s.name),
          subtitle: s.description.isEmpty
              ? null
              : Text(
                  TailKeptText.shownHead(s.description),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
          onTap: () => Navigator.of(context).pop(s.id),
        ),
    ];
    Widget list() =>
        skills.isEmpty ? Center(child: message) : ListView(children: rows);
    if (folded) {
      return CustomScrollView(
        primary: false,
        slivers: [
          SliverToBoxAdapter(child: search),
          SliverFillRemaining(child: list()),
        ],
      );
    }
    return Scrollbar(
      controller: _page,
      child: CustomScrollView(
        controller: _page,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          SliverToBoxAdapter(
            child: AppPickerHeader(
              title: l10n.skillPickerTitle,
              actions: [
                AppPickerSheet.headerActionButton(
                  context: context,
                  titleStyle: AppPickerHeader.titleStyleOf(context),
                  icon: const Icon(AppIcons.add),
                  tooltip: l10n.skillNew,
                  onPressed: create,
                ),
              ],
            ),
          ),
          SliverToBoxAdapter(child: search),
          AppPickerSheet.fillOrScroll(
            _room,
            list,
            () => skills.isEmpty
                ? SliverToBoxAdapter(child: message)
                : SliverList.list(children: rows),
          ),
        ],
      ),
    );
  }
}
