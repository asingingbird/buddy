import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../data/repos/agent_repo.dart';
import '../../../domain/llm/message.dart';
import '../../../l10n/app_localizations.dart';
import '../../../services/agents/agent_registry.dart';
import '../../../services/agents/agent_schema.dart';
import '../../../services/mcp/mcp_providers.dart';
import '../../../ui/app_icons.dart';
import '../../../ui/tokens.dart';
import '../../../ui/widgets/first_line_icon.dart';
import '../../models/model_display_name.dart';
import '../../settings/widgets/settings_section.dart';
import '../agent_diff.dart';
import '../check_issue_text.dart';
import 'workshop_controller.dart';

/// The Changes pane (design §7.2): the latest open proposal as a diff
/// against the target's saved version, one checkbox per part, rendered by the
/// app — never by the model.
class ChangesPane extends ConsumerStatefulWidget {
  const ChangesPane({
    super.key,
    required this.proposal,
    required this.onApply,
    required this.onDiscard,
    required this.onOpenInEditor,
    this.header,
    this.headerFoot = 0,
    this.onePage = false,
  });

  final ProposalPart? proposal;
  final Future<void> Function(Set<String> checked) onApply;
  final VoidCallback onDiscard;
  final void Function(Set<String> checked) onOpenInEditor;

  /// The narrow Workshop's header rows and Conversation/Changes row, above
  /// the pane, or at the top of the one page it makes with them in a window
  /// that [onePage] calls short; with no proposal, the note fills what the
  /// header leaves, or the two scroll (owner, 2026-11-09, AGT-31.11).
  final Widget? header;

  /// How far the [header]'s box reaches below what it shows (the
  /// Conversation/Changes tabs' target past their outline), taken off the
  /// gap under it, as the conversation's list takes it off its own.
  final double headerFoot;

  /// Whether the window is too short for the conversation's header, three
  /// lines of it and its message box, so that the conversation scrolls as one
  /// page: the proposal, its Profile/Skills tabs and its buttons then scroll
  /// below [header] as one page too, from the top.
  final bool onePage;

  @override
  ConsumerState<ChangesPane> createState() => _ChangesPaneState();
}

class _ChangesPaneState extends ConsumerState<ChangesPane> {
  Set<String> _checked = {};
  String? _forProposal;
  bool _skillsTab = false;
  bool _applying = false;

  /// The target was deleted: every section shows ticked and can't be
  /// cleared, as the whole proposal is what Open in editor takes.
  bool _wholeProposal = false;

  void _sync(List<String> sections) {
    final id = widget.proposal?.id;
    if (id != _forProposal) {
      _forProposal = id;
      _checked = ref
          .read(workshopControllerProvider.notifier)
          .checkedSections(widget.proposal!);
      _skillsTab = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final p = widget.proposal;
    final ctl = ref.read(workshopControllerProvider.notifier);
    final ws = ref.watch(workshopControllerProvider);
    final lib = ref.watch(agentLibraryProvider);
    final header = widget.header;
    // A proposal with no document to review (one a damaged store read as
    // none) reads as no proposal.
    if (p == null || (p.deletion == null && !ctl.hasDocument(p))) {
      final none = Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Text(
          l10n.workshopNoProposal,
          textAlign: TextAlign.center,
          style: TextStyle(color: context.appSecondaryText),
        ),
      );
      // From the top, as with a proposal, and in a pane too short for it, as
      // in a short, wide window at OS text ×2, scrolling, in both layouts
      // (owner, 2026-11-11, AGT-38.16).
      return CustomScrollView(
        slivers: [
          if (header != null) SliverToBoxAdapter(child: header),
          SliverFillRemaining(hasScrollBody: false, child: Center(child: none)),
        ],
      );
    }
    // A server deleted from this device leaves the proposal, and comes
    // back if its delete is undone (owner, 2026-11-18, REG-276.23 A).
    ref.watch(mcpServersProvider);
    final sections = ctl.sectionsOf(p);
    _sync(sections);
    final isSkill = AgentSchema.formatOf(p.document) == AgentSchema.skillFormat;
    final deletion = p.deletion;
    // Retry here is the Retry under the proposal's reply (owner, 2026-11-15):
    // offered only while that reply is the last one; under a reply the user
    // hid, there is none until Show.
    final last = ws.lastReply;
    final retryable = last?.proposals.any((x) => x.id == p.id) ?? false;
    final retryHidden = retryable && last!.hidden;
    // A deleted target has nothing changed on both sides, and Apply can only
    // refuse it: Changes says so from the start, as Apply would (AGT-31.12).
    // Nothing there can be ticked or applied, and Retry is offered at once;
    // Open in editor takes the whole proposal, including unsaved new
    // skills, to make the item again (owner, 2026-11-10, AGT-33.3–4).
    final gone = _wholeProposal = ctl.targetDeleted(p);
    _checked = gone ? sections.toSet() : ctl.checkedSections(p);
    final skillSections = [
      for (final s in sections)
        if (s.startsWith('skill:') ||
            s.startsWith('remove:') ||
            s.startsWith('server:'))
          s,
    ];
    final profile = [
      for (final s in sections)
        if (!skillSections.contains(s)) s,
    ];
    final rows = deletion != null
        ? _deletionRows(context, p, deletion, lib)
        : isSkill
        ? _skillProfile(context, p, lib, profile)
        : _skillsTab
        ? _skillEntries(context, p, lib, skillSections)
        : _agentProfile(context, p, lib, profile);

    // The layers below the top bar, or below the Conversation/Changes tabs,
    // by the layer rule (DESIGN.md §4): the Profile/Skills tabs 8 px under
    // what shows above them, the first card 16 px under those, or under
    // the bar or the tabs where there are none, and all 16 px in from the
    // sides. A tab row's 48 px target reaches 4 px past its outline, so the
    // gaps, measured from the outline, take that off.
    const tabsFoot = (kMinInteractiveDimension - 40) / 2;
    final above = header == null ? 0.0 : widget.headerFoot;
    final hasTabs = !isSkill && deletion == null;
    final tabs = !hasTabs
        ? null
        : Padding(
            padding: EdgeInsets.fromLTRB(
              AppSpacing.md,
              math.max(0.0, AppSpacing.sm - above - tabsFoot),
              AppSpacing.md,
              0,
            ),
            child: SegmentedButton<bool>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(value: false, label: Text(l10n.workshopProfile)),
                ButtonSegment(
                  value: true,
                  label: Text(l10n.workshopSkillsTab(skillSections.length)),
                ),
              ],
              selected: {_skillsTab},
              onSelectionChanged: (s) => setState(() => _skillsTab = s.first),
            ),
          );
    final details = [
      ...rows,
      if (!gone && ctl.conflictsOf(p).isNotEmpty)
        _warning(context, l10n.agtProposalChanged),
      // Buddy's check of a proposal made after Undo's request: it marks one
      // that wouldn't put back exactly the earlier version, and never
      // blocks it (owner, 2026-11-20, UNDO-AI A2).
      if (!gone && ctl.undoMismatch(p))
        _warning(context, l10n.workshopUndoMismatch),
      const SizedBox(height: AppSpacing.sm),
      Text(
        l10n.workshopWhy(_summary(l10n, p, sections)),
        style: theme.textTheme.bodySmall,
      ),
      if (ctl.proposedModel(p))
        Text(
          l10n.workshopModelDropped,
          style: theme.textTheme.bodySmall?.copyWith(
            color: context.appSecondaryText,
          ),
        ),
      if (ws.applyError != null || gone) ...[
        const SizedBox(height: AppSpacing.sm),
        Text(
          // Localize for the user; the helper gets the raw issues.
          l10n.workshopNoLongerApplies(
            ws.applyError
                    ?.map((i) => checkIssueText(l10n, i))
                    .join(l10n.sentenceSeparator) ??
                l10n.workshopTargetDeleted,
          ),
          style: TextStyle(color: theme.colorScheme.error),
        ),
      ],
      if ((ws.applyError != null || gone) && retryable) ...[
        if (retryHidden)
          Text(
            l10n.workshopRedoHiddenReply,
            style: TextStyle(color: context.appSecondaryText),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            // Greyed while a reply is on its way: a new request can't be
            // sent until it ends.
            onPressed: retryHidden || ws.sending || ws.modelRef == null
                ? null
                : () => unawaited(ctl.retry()),
            child: Text(l10n.actionRetry),
          ),
        ),
      ],
    ];
    final detailsPadding = EdgeInsets.fromLTRB(
      AppSpacing.md,
      math.max(0.0, AppSpacing.md - (hasTabs ? tabsFoot : above)),
      AppSpacing.md,
      AppSpacing.sm,
    );
    final buttons = Padding(
      padding: const EdgeInsets.all(AppSpacing.sm),
      child: Wrap(
        alignment: WrapAlignment.end,
        spacing: AppSpacing.xs,
        runSpacing: AppSpacing.xs,
        children: [
          TextButton(
            onPressed: widget.onDiscard,
            child: Text(l10n.workshopDiscard),
          ),
          // A deletion has nothing to edit.
          if (deletion == null)
            OutlinedButton(
              onPressed: () => widget.onOpenInEditor(_checked),
              child: Text(l10n.workshopOpenInEditor),
            ),
          FilledButton(
            onPressed: _applying || _checked.isEmpty || gone
                ? null
                : () async {
                    setState(() => _applying = true);
                    await widget.onApply(_checked);
                    if (mounted) setState(() => _applying = false);
                  },
            child: Text(l10n.workshopApply(_checked.length)),
          ),
        ],
      ),
    );
    if (header != null && widget.onePage) {
      // From the top, so the row Changes was chosen in shows first.
      return ListView(
        children: [
          header,
          ?tabs,
          Padding(
            padding: detailsPadding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: details,
            ),
          ),
          const Divider(height: 1),
          buttons,
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ?header,
        ?tabs,
        Expanded(
          child: ListView(padding: detailsPadding, children: details),
        ),
        const Divider(height: 1),
        buttons,
      ],
    );
  }

  /// What a deletion takes (owner, 2026-11-20, UNDO-AI.2 A): the agent or
  /// skill, and an agent's skills that go with it.
  List<Widget> _deletionRows(
    BuildContext context,
    ProposalPart p,
    ({String type, String id}) d,
    AgentLibrary lib,
  ) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final ctl = ref.read(workshopControllerProvider.notifier);
    final kept = p.document['name'];
    final name =
        (d.type == 'skill' ? lib.skill(d.id)?.name : lib.agent(d.id)?.name) ??
        (kept is String ? kept : '');
    final brought = ctl.broughtSkills(p);
    return [
      Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.sm),
        child: SettingsCard(
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.sm),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  d.type == 'skill'
                      ? l10n.workshopDeleteSkill(name)
                      : l10n.workshopDeleteAgent(name),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (brought.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    l10n.workshopDeleteBrought(
                      brought
                          .map((s) => l10n.workshopUndoItem(s.name))
                          .join(l10n.listSeparator),
                    ),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: context.appSecondaryText,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    ];
  }

  /// [locked] sections are always applied (a new item needs its name), so
  /// their checkbox shows ticked and cannot be cleared; so does every section
  /// of a proposal whose target was deleted ([_wholeProposal]).
  Widget _section(
    String key,
    String label,
    String before,
    String after, {
    Widget? extra,
    String? item,
    bool locked = false,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: AppSpacing.sm),
    child: SettingsCard(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: ExcludeSemantics(
                    child: SettingsSectionLabel(label: label),
                  ),
                ),
                Semantics(
                  container: true,
                  label: item == null
                      ? label
                      : AppLocalizations.of(
                          context,
                        ).agentSettingLine(label, item),
                  child: Checkbox(
                    value: locked || _checked.contains(key),
                    onChanged: locked || _wholeProposal
                        ? null
                        : (v) => setState(() {
                            ref
                                .read(workshopControllerProvider.notifier)
                                .setSectionChecked(
                                  widget.proposal!,
                                  key,
                                  v == true,
                                );
                            v == true
                                ? _checked.add(key)
                                : _checked.remove(key);
                          }),
                  ),
                ),
              ],
            ),
            Semantics(
              container: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (ref
                          .read(workshopControllerProvider.notifier)
                          .manualChangesOf(widget.proposal!)[key]
                      case final fields?)
                    Text(
                      AppLocalizations.of(context).workshopManualFields(
                        fields
                            .map(
                              (path) => checkIssueFieldText(
                                AppLocalizations.of(context),
                                path,
                              ),
                            )
                            .toSet()
                            .join(AppLocalizations.of(context).listSeparator),
                      ),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: context.appSecondaryText,
                      ),
                    ),
                  DiffView(before: before, after: after),
                  ?extra,
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );

  List<Widget> _agentProfile(
    BuildContext context,
    ProposalPart p,
    AgentLibrary lib,
    List<String> keys,
  ) {
    final l10n = AppLocalizations.of(context);
    final a = AgentSchema.parseAgent(
      ref
          .read(workshopControllerProvider.notifier)
          .mergedDocument(p, keys.toSet()),
    );
    // Only the agent the document names is being edited; no id = new.
    final cur = lib.agent(a.id);
    String identity(String name, String avatar, String desc) => [
      name,
      if (avatar.isNotEmpty) avatar,
      if (desc.isNotEmpty) desc,
    ].join('\n');
    // A proposal keeps the agent's pin, so both sides read the effort as the
    // tier that model runs it at.
    final pinned = ref.watch(modelForRefProvider(cur?.modelRef));
    // Until the server list has loaded, and for a server not on this device
    // the names of servers deleted here, the agent's servers are left out
    // (the same lines on both sides) rather than named "MCP server".
    final names = ref.watch(agentToolServersProvider);
    final deleted = ref.watch(mcpServersProvider).hasValue
        ? watchDeletedServerNames(ref, [
            for (final s in [?cur?.settings, a.parsedSettings])
              for (final id in s.tools.keys) ?AgentToolIds.mcpServerId(id),
          ], names)
        : null;
    final toolServers = deleted == null ? null : names;
    String settings(AgentSettings s) => agentSettingsDiffText(
      l10n,
      s,
      model: pinned,
      toolServers: toolServers,
      deletedNames: deleted ?? const {},
    );
    return [
      for (final k in keys)
        switch (k) {
          ProposalSection.identity => _section(
            k,
            l10n.agentSectionIdentity,
            cur == null ? '' : identity(cur.name, cur.avatar, cur.description),
            identity(a.nameText, a.avatarText, a.descriptionText),
            locked: cur == null,
          ),
          ProposalSection.instructions => _section(
            k,
            l10n.agentSectionInstructions,
            cur?.instruction ?? '',
            a.instructionsText,
          ),
          ProposalSection.settings => _section(
            k,
            l10n.agentSectionSettings,
            cur == null ? '' : settings(cur.settings),
            settings(a.parsedSettings),
          ),
          _ => const SizedBox.shrink(),
        },
    ];
  }

  /// [p]'s reason, for its Why line. A Turn on the app filed when a server
  /// was saved from a card is worded as it is shown, from the servers it
  /// turns on now, its rows under [sections], by their names now and in the
  /// app's language now: "Turn on Notion and GitHub for this agent" once a
  /// second server joined it (owner, 2026-11-27, AGT-56.3 A). Until the
  /// servers' names have loaded, or with no row left, it reads as filed;
  /// nothing stored changes, and Retry still tells the helper its own words
  /// ([WorkshopHelper.turnOnSummary]).
  String _summary(
    AppLocalizations l10n,
    ProposalPart p,
    List<String> sections,
  ) {
    if (!WorkshopController.isTurnOn(p)) return p.summary;
    final names = ref.watch(agentToolServersProvider);
    final servers = <String>[];
    for (final section in sections) {
      if (!section.startsWith('server:')) continue;
      final name = names[section.substring(7)];
      if (name == null) return p.summary;
      servers.add(name);
    }
    if (servers.isEmpty) return p.summary;
    final last = servers.removeLast();
    return l10n.workshopMcpProposalTurnOn(
      servers.isEmpty
          ? last
          : l10n.workshopMcpProposalServersAnd(
              servers.join(l10n.listSeparator),
              last,
            ),
    );
  }

  List<Widget> _skillEntries(
    BuildContext context,
    ProposalPart p,
    AgentLibrary lib,
    List<String> keys,
  ) {
    final l10n = AppLocalizations.of(context);
    final a = AgentSchema.parseAgent(
      ref.read(workshopControllerProvider.notifier).editDocument(p),
    );
    final out = <Widget>[];
    for (final k in keys) {
      // One of the user's MCP servers turned on or off for the agent, shown
      // as a skill change is (requests 32, 35).
      if (k.startsWith('server:')) {
        final id = k.substring(7);
        final on = proposedServers(p.document)[id] ?? false;
        final names = ref.watch(agentToolServersProvider);
        // Only a server set up here has a row once the list has loaded
        // (REG-276.23 A); until then, one deleted here reads by the name it
        // had then (REG-276.2).
        final name =
            names[id] ??
            agentDeletedServerName(
              id,
              toolServers: names,
              deletedNames:
                  watchDeletedServerNames(ref, [id], names) ?? const {},
            ) ??
            id;
        out.add(
          _section(
            k,
            name,
            on ? l10n.agentMcpServerOff : l10n.agentMcpServerOn,
            on ? l10n.agentMcpServerOn : l10n.agentMcpServerOff,
          ),
        );
        continue;
      }
      if (k.startsWith('remove:')) {
        final s = lib.skill(k.substring(7));
        out.add(
          _section(
            k,
            l10n.agentRemoveSkill,
            s?.name ?? k.substring(7),
            '',
            item: s?.name ?? k.substring(7),
          ),
        );
        continue;
      }
      final e = a.skills[int.parse(k.substring(6))];
      if (e.refId != null) {
        final s = lib.skill(e.refId);
        out.add(
          _section(
            k,
            l10n.agentAddFromLibrary,
            '',
            s?.name ?? e.refId!,
            item: s?.name ?? e.refId!,
          ),
        );
        continue;
      }
      final next = e.inline!.toSkill(id: '');
      final existing = lib.skills
          .where((s) => s.name.trim().toLowerCase() == next.name.toLowerCase())
          .firstOrNull;
      final users = existing == null ? 0 : lib.agentsUsing(existing.id).length;
      out.add(
        _section(
          k,
          next.name,
          existing == null ? '' : AgentSchemaText.skill(existing, l10n),
          AgentSchemaText.skill(next, l10n),
          extra: users > 1
              ? Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.xs),
                  child: Text(
                    '⚠ ${l10n.workshopUsedByWarning(next.name, users)}',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                )
              : null,
        ),
      );
    }
    return out;
  }

  List<Widget> _skillProfile(
    BuildContext context,
    ProposalPart p,
    AgentLibrary lib,
    List<String> keys,
  ) {
    final l10n = AppLocalizations.of(context);
    final s = AgentSchema.parseSkill(
      ref
          .read(workshopControllerProvider.notifier)
          .mergedDocument(p, keys.toSet()),
    );
    final cur = s.id == null ? null : lib.skill(s.id);
    final next = s.toSkill(id: '');
    final users = cur == null ? 0 : lib.agentsUsing(cur.id).length;
    return [
      if (users > 1)
        Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.sm),
          child: _warning(
            context,
            l10n.workshopUsedByWarning(next.name, users),
          ),
        ),
      for (final k in keys)
        switch (k) {
          ProposalSection.identity => _section(
            k,
            l10n.agentSectionIdentity,
            cur == null
                ? ''
                : '${cur.avatar} ${cur.name}\n${cur.description}'.trim(),
            '${next.avatar} ${next.name}\n${next.description}'.trim(),
            locked: cur == null,
          ),
          ProposalSection.instructions => _section(
            k,
            l10n.skillInstructions,
            cur?.instructions ?? '',
            next.instructions,
          ),
          _ => const SizedBox.shrink(),
        },
    ];
  }

  /// A warning with its sign on the first line, one line tall (20 px; at 24
  /// it would sit 2 px low), at any text size (owner, 2026-11-11, AGT-38.7).
  Widget _warning(BuildContext context, String text) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurface,
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FirstLineIcon(
          AppIcons.statusWarning,
          style: style,
          size: 20,
          color: theme.colorScheme.error,
        ),
        const SizedBox(width: AppSpacing.xs),
        Expanded(child: Text(text, style: style)),
      ],
    );
  }
}

/// A skill as readable text, for diffs.
abstract final class AgentSchemaText {
  /// Known capabilities use UI labels (an MCP server its title, from
  /// [toolServers]); unknown historical IDs stay diagnostic.
  static String tools(
    Iterable<String> ids,
    AppLocalizations l10n, {
    String separator = '\n',
    Map<String, String> toolServers = const {},
  }) => ids
      .map((id) => agentToolLabel(l10n, id, toolServers: toolServers))
      .join(separator);

  static String skill(Skill s, AppLocalizations l10n) => [
    '${s.avatar} ${s.name}'.trim(),
    if (s.description.isNotEmpty) s.description,
    if (s.instructions.trim().isNotEmpty) s.instructions.trim(),
  ].join('\n');
}
