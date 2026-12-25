import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/fuzzy.dart';
import '../../core/list_search.dart';
import '../../data/repos/agent_repo.dart';
import '../../data/repos/skill_choice.dart';
import '../../l10n/app_localizations.dart';
import '../../services/agents/agent_composer.dart';
import '../../services/agents/agent_registry.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/app_switch.dart';
import '../../ui/widgets/config_panel_widgets.dart' show OptionMark;
import '../../ui/widgets/search_box.dart';
import '../../ui/widgets/settings_paths.dart';
import '../../ui/widgets/tail_kept_text.dart';
import '../agents/agent_avatar.dart';
import '../agents/skill_editor_screen.dart';
import '../agents/skills_screen.dart';
import '../settings/widgets/settings_section.dart';

/// The small "from the agent" mark on an option, or a skill, whose value
/// came from the selected agent (design §4.1). Its tooltip is for the eye
/// and the pointer: a screen reader hears "From the agent" with the row it
/// marks ([OptionMark]), so the mark is no item of its own (owner,
/// 2026-11-29, AGENT-MARK-SR A).
class FromAgentMark extends OptionMark {
  const FromAgentMark({super.key});

  @override
  String semanticsHint(BuildContext context) =>
      AppLocalizations.of(context).agentFromAgent;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(right: AppSpacing.xs),
    child: Tooltip(
      message: AppLocalizations.of(context).agentFromAgent,
      excludeFromSemantics: true,
      child: Icon(
        AppIcons.fromAgent,
        size: 14,
        color: Theme.of(context).colorScheme.primary,
      ),
    ),
  );
}

/// What the Skills sheet shows and changes, for Chat, the Workshop and Draw.
class SkillsSheetConfig {
  const SkillsSheetConfig({
    required this.choice,
    required this.onChanged,
    required this.onReset,
    required this.hint,
    this.agent,
    this.instructions = '',
    this.modelName,
    this.contextWindow = 0,
    this.incognito = false,
    this.sizeLine,
    this.sizeExplain,
  });

  /// The conversation's skills when the sheet opens.
  final SkillChoice choice;

  /// The agent whose skills are listed first and come turned on (Chat's
  /// selected agent, the Workshop's target), or null.
  final Agent? agent;

  /// The instructions sent before the skills, for the size estimate.
  final String instructions;
  final String? modelName;
  final int contextWindow;
  final bool incognito;
  final String hint;

  /// The size box's first line for a formatted token count; null for
  /// Chat's and the Workshop's "Sent with every message". Draw adds the
  /// skills to every image prompt instead.
  final String Function(String tokens)? sizeLine;

  /// The size box's second line; Chat's "Instructions plus the skills that
  /// are on" when null. Draw's count covers its agent's prompt prefix.
  final String? sizeExplain;
  final void Function(String skillId, bool on) onChanged;

  /// Reset to agent: turns the agent's skills back on.
  final VoidCallback onReset;
}

/// The Skills row of a tool's options dropdown (Chat, the Workshop): how
/// many skills are on, opening the Skills sheet. Skills are text, so the row
/// works with every model.
class SkillsOptionRow extends ConsumerWidget {
  const SkillsOptionRow({
    super.key,
    required this.config,
    this.onSheetClosed,
    this.mark,
  });

  final SkillsSheetConfig config;

  /// Called once the sheet closes; a dropdown uses it to stay open.
  final VoidCallback? onSheetClosed;

  /// The "from the agent" mark, as the Web row has; the row is read with it.
  final OptionMark? mark;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final on = config.choice.countIn(ref.watch(agentLibraryProvider).skills);
    final tile = ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
      leading: const SizedBox(width: 24, child: Icon(AppIcons.skill, size: 20)),
      title: Text(l10n.chatSkills, style: theme.textTheme.bodyMedium),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ?mark,
          Text(
            on == 0 ? l10n.chatSkillsOff : l10n.chatSkillsOn(on),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: context.appSecondaryText,
            ),
          ),
          const SizedBox(width: AppSpacing.xs),
          const Icon(AppIcons.chevron, size: 18),
        ],
      ),
      onTap: () async {
        // From the navigator's context: this row unmounts if its dropdown
        // closes while the sheet is up.
        final host = Navigator.of(context).context;
        await showSkillsSheet(host, config);
        onSheetClosed?.call();
      },
    );
    return Semantics(hint: mark?.semanticsHint(context), child: tile);
  }
}

/// The Skills sheet: one switch per skill in the library, the agent's first
/// with its mark, and what they add to every message (design §4.4). As tall
/// as the model picker, with its search field (owner, 2026-11-14, r53).
Future<void> showSkillsSheet(BuildContext context, SkillsSheetConfig config) =>
    showAppPickerSheet<void>(
      context: context,
      builder: (_) => SkillsSheet(config: config),
    );

class SkillsSheet extends ConsumerStatefulWidget {
  const SkillsSheet({super.key, required this.config});

  final SkillsSheetConfig config;

  @override
  ConsumerState<SkillsSheet> createState() => _SkillsSheetState();
}

class _SkillsSheetState extends ConsumerState<SkillsSheet> {
  late var _choice = widget.config.choice;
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

  void _set(String id, bool on) {
    setState(() => _choice = _choice.toggled(id, on));
    widget.config.onChanged(id, on);
  }

  void _reset(List<String> agentSkills) {
    setState(() => _choice = _choice.withAgent(agentSkills));
    widget.config.onReset();
  }

  /// A new skill, from the editor over the sheet, turned on here once saved:
  /// as the agent picker's New agent selects what was just written (owner,
  /// 2026-11-16).
  Future<void> _create() async {
    final created = await Navigator.of(
      context,
    ).push<Skill>(MaterialPageRoute(builder: (_) => const SkillEditorScreen()));
    if (created != null && mounted) _set(created.id, true);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final config = widget.config;
    final library = ref.watch(agentLibraryProvider).skills;
    final loaded = ref.watch(agentRegistryProvider);
    final agent = config.agent;
    final byId = {for (final s in library) s.id: s};
    final agentSkills = [
      for (final id in agent?.skillIds ?? const <String>[])
        if (byId.containsKey(id)) id,
    ];
    final listed = _choice.ordered(library, agentSkills, onOnly: false);
    // A skill is found by its name as the model picker matches a model's,
    // or by every word typed in its name or description, in any order, as
    // the Skills page finds it (XC-73.6 A).
    final filter = ListSearch(_query);
    bool found(Skill skill) =>
        filter.isEmpty ||
        fuzzyMatches(_query.trim(), skill.name) ||
        filter.matches([skill.name, skill.description]);
    final ofAgent = listed.take(agentSkills.length).where(found).toList();
    final others = listed.skip(agentSkills.length).where(found).toList();
    final system = AgentComposer.compose(
      config.instructions,
      _choice.ordered(library, agentSkills),
    );
    final note = theme.textTheme.bodySmall?.copyWith(
      color: context.appSecondaryText,
    );
    Widget card(List<Skill> skills, {required bool marked}) => StackedRowsCard(
      rows: [
        for (final s in skills)
          _SkillSwitch(
            skill: s,
            value: _choice.on.contains(s.id),
            mark: marked,
            onChanged: (on) => _set(s.id, on),
          ),
      ],
    );
    // As the model picker: while a short on-screen keyboard is up (a phone on
    // its side) the title folds and the search field is drawn compact at the
    // sheet's top, the list under it; all return when it closes. Else the
    // title and search stay above the list while they leave it a row, and
    // everything scrolls as one page where they don't (XC-50.9).
    final folded = AppPickerSheet.keyboardFoldOf(context);
    final search = Padding(
      key: _searchKey,
      padding: AppPickerSheet.searchPadding(folded: folded),
      child: SearchBox(
        compact: folded,
        onChanged: (v) => setState(() => _query = v),
      ),
    );
    final rows = <Widget>[
      // While a query is typed the explanation steps aside, so what it finds
      // (or "No matching skills") starts right under the field, as in the
      // model picker, also at 320 px with OS text ×2 (ChkChatUi58).
      if (_query.trim().isEmpty) ...[
        Text(config.hint, style: note),
        if (config.incognito) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(l10n.chatSkillsIncognito, style: note),
        ],
        const SizedBox(height: AppSpacing.sm),
      ],
      // Until the library is read, and where it can't be, a spinner or the
      // general error, as the skill picker shows: never the empty library's
      // invitation to add a skill (owner, 2026-11-18, AGT-51.4 A).
      if (library.isEmpty && loaded.isLoading)
        const Padding(
          padding: EdgeInsets.all(AppSpacing.lg),
          child: Center(child: CircularProgressIndicator()),
        )
      else if (library.isEmpty && loaded.hasError)
        Padding(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Text(
            l10n.errorGeneral,
            textAlign: TextAlign.center,
            style: TextStyle(color: context.appSecondaryText),
          ),
        )
      else if (library.isEmpty)
        SettingsPathText(
          l10n.chatSkillsEmpty,
          style: theme.textTheme.bodyMedium,
        )
      else ...[
        if (ofAgent.isEmpty && others.isEmpty)
          Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Text(
              l10n.chatSkillsNoMatches,
              textAlign: TextAlign.center,
              style: TextStyle(color: context.appSecondaryText),
            ),
          ),
        if (ofAgent.isNotEmpty) ...[
          // The label alone: Reset to agent is in the header, so the row
          // keeps its height and nothing under it moves (owner, 2026-11-15,
          // REG-263.7).
          SettingsSectionLabel(
            label: _ofAgentLabel(l10n, agent!.name),
            upperCase: false,
          ),
          const SizedBox(height: AppSpacing.xs),
          card(ofAgent, marked: true),
          if (others.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.sm),
            SettingsSectionLabel(label: l10n.chatSkillsOthers),
            const SizedBox(height: AppSpacing.xs),
          ],
        ],
        if (others.isNotEmpty) card(others, marked: false),
        const SizedBox(height: AppSpacing.sm),
        _SizeBox(
          tokens: TokenEstimate.of(system),
          modelName: config.modelName,
          contextWindow: config.contextWindow,
          line: config.sizeLine,
          explain: config.sizeExplain,
        ),
      ],
      const SizedBox(height: AppSpacing.md),
    ];
    const inset = EdgeInsets.symmetric(horizontal: AppSpacing.md);
    Widget list() => ListView(
      padding: inset,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: rows,
    );
    if (folded) {
      return CustomScrollView(
        primary: false,
        slivers: [
          if (library.isNotEmpty) SliverToBoxAdapter(child: search),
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
              title: l10n.chatSkills,
              actions: [
                if (_choice.lacksAny(agentSkills))
                  AppPickerSheet.headerActionButton(
                    context: context,
                    titleStyle: AppPickerHeader.titleStyleOf(context),
                    icon: const Icon(AppIcons.resetAgent),
                    tooltip: l10n.agentResetToAgent,
                    onPressed: () => _reset(agentSkills),
                  ),
                AppPickerSheet.headerActionButton(
                  context: context,
                  titleStyle: AppPickerHeader.titleStyleOf(context),
                  icon: const Icon(AppIcons.add),
                  tooltip: l10n.skillNew,
                  onPressed: _create,
                ),
                AppPickerSheet.headerActionButton(
                  context: context,
                  titleStyle: AppPickerHeader.titleStyleOf(context),
                  icon: const Icon(AppIcons.navSettings),
                  tooltip: l10n.chatSkillsManage,
                  // Settings › Skills, the skill library.
                  onPressed: () {
                    final router = GoRouter.of(context);
                    Navigator.of(context).pop();
                    router.push(SkillsScreen.route);
                  },
                ),
              ],
            ),
          ),
          // Nothing to search in an empty library: the field comes once
          // there is a skill (owner, 2026-11-16, request 22).
          if (library.isNotEmpty) SliverToBoxAdapter(child: search),
          AppPickerSheet.fillOrScroll(
            _room,
            list,
            () => SliverPadding(
              padding: inset,
              sliver: SliverList.list(children: rows),
            ),
          ),
        ],
      ),
    );
  }
}

class _SkillSwitch extends StatelessWidget {
  const _SkillSwitch({
    required this.skill,
    required this.value,
    required this.mark,
    required this.onChanged,
  });

  final Skill skill;
  final bool value;
  final bool mark;
  final ValueChanged<bool> onChanged;

  static const _fromAgent = FromAgentMark();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final tokens = TokenEstimate.of(AgentComposer.skillSection(skill));
    return MergeSemantics(
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
        // The 28 px picture centred on a 24 px column, as in the options
        // card, so skill names start where the MCP servers sheet's server
        // names do (REG-247.9; owner, 2026-11-15, C67-4).
        leading: SizedBox(
          width: 24,
          height: 28,
          child: OverflowBox(
            maxWidth: 28,
            child: AgentAvatar(
              avatar: skill.avatar,
              name: skill.name,
              fallback: AppIcons.skill,
              size: 28,
            ),
          ),
        ),
        title: Text(skill.name, style: theme.textTheme.bodyMedium),
        // A long description is cut to "…" so the token count after it
        // always shows.
        subtitle: TailKeptText(
          lead: skill.description.trim(),
          tail: l10n.chatSkillsTokens(formatTokens(tokens)),
          style: theme.textTheme.bodySmall?.copyWith(
            color: context.appSecondaryText,
          ),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (mark) _fromAgent,
            // The row is the one Tab stop and toggles; the switch only
            // takes a tap, as in a SwitchListTile (XC-56).
            ExcludeFocus(
              child: AppSwitch(
                // The row's title reads the name; merged, the switch adds
                // only its state, so the row is read once, and the mark's
                // words after it (owner, 2026-11-29, AGENT-MARK-SR A).
                label: '',
                hint: mark ? _fromAgent.semanticsHint(context) : null,
                value: value,
                onChanged: onChanged,
                activeTrackColor: theme.colorScheme.primary,
              ),
            ),
          ],
        ),
        onTap: () => onChanged(!value),
      ),
    );
  }
}

/// What the skills on add to every message, next to the model's context
/// window, as the agent editor shows it (design §4.4). It informs; it never
/// blocks.
class _SizeBox extends StatelessWidget {
  const _SizeBox({
    required this.tokens,
    required this.modelName,
    required this.contextWindow,
    required this.line,
    required this.explain,
  });

  final int tokens;
  final String? modelName;
  final int contextWindow;
  final String Function(String tokens)? line;
  final String? explain;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final small = theme.textTheme.bodySmall?.copyWith(
      color: context.appOptionText,
    );
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            (line ?? l10n.chatSkillsSizeEveryMessage)(formatTokens(tokens)),
            style: theme.textTheme.bodyMedium,
          ),
          Text(explain ?? l10n.chatSkillsSizeExplain, style: small),
          if (contextWindow > 0 && modelName != null)
            Text(
              l10n.agentSizeContext(modelName!, formatTokens(contextWindow)),
              style: small,
            ),
        ],
      ),
    );
  }
}

/// A token count with thousands separators, as the agent editor shows it.
String formatTokens(int n) => NumberFormat.decimalPattern('en').format(n);

/// "Skills from `<agent>`" in the section labels' upper case, but with the
/// agent's name as the user wrote it.
String _ofAgentLabel(AppLocalizations l10n, String name) {
  const slot = '\u{E000}';
  return l10n.chatSkillsOfAgent(slot).toUpperCase().replaceFirst(slot, name);
}
