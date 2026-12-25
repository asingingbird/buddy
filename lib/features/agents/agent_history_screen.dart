import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/log.dart';
import '../../data/repos/agent_repo.dart';
import '../../data/repos/repos_provider.dart';
import '../../l10n/app_localizations.dart';
import '../../services/agents/agent_loader.dart';
import '../../services/agents/agent_registry.dart';
import '../../services/agents/agent_schema.dart';
import '../../services/mcp/mcp_providers.dart';
import '../../services/notification/notification_service.dart';
import '../../ui/page_end_padding.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/top_bar.dart';
import '../models/model_display_name.dart';
import '../settings/widgets/settings_section.dart';
import 'agent_diff.dart';
import 'check_issue_text.dart';

/// The titles of the MCP servers set up on this device and the names of
/// those deleted here, by id, as History's settings diffs read them.
typedef _ServerNames = ({
  Map<String, String> titles,
  Map<String, String> deleted,
});

/// Lists an agent's or skill's saved previous versions, newest first, with a
/// diff against the current version and Restore (design §7.4).
class AgentHistoryScreen extends ConsumerStatefulWidget {
  const AgentHistoryScreen.agent({super.key, required Agent this.agent})
    : skill = null;
  const AgentHistoryScreen.skill({super.key, required Skill this.skill})
    : agent = null;

  final Agent? agent;
  final Skill? skill;

  String get targetType => agent != null ? 'agent' : 'skill';
  String get targetId => agent?.id ?? skill!.id;

  @override
  ConsumerState<AgentHistoryScreen> createState() => _AgentHistoryScreenState();
}

class _AgentHistoryScreenState extends ConsumerState<AgentHistoryScreen> {
  late Future<List<AgentRevision>> _revisions;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    _revisions = ref
        .read(agentRepoProvider)
        .revisionsFor(widget.targetType, widget.targetId);
  }

  String _source(AppLocalizations l10n, String s) => switch (s) {
    'ai' => l10n.historySourceAi,
    'import' => l10n.historySourceImport,
    'restore' => l10n.historySourceRestore,
    _ => l10n.historySourceManual,
  };

  /// The current version as fields to compare: label → text.
  Map<String, String> _currentFields(AgentLibrary lib, _ServerNames? servers) {
    if (widget.agent != null) {
      final a = lib.agent(widget.targetId) ?? widget.agent!;
      return _agentFields(
        AgentLoader.revisionSnapshot(a, skills: lib.skillsById),
        lib,
        servers,
      );
    }
    final s = lib.skill(widget.targetId) ?? widget.skill!;
    return _skillFields(AgentSchema.emitSkill(s));
  }

  Map<String, String> _fieldsOf(
    String snapshot,
    AgentLibrary lib,
    _ServerNames? servers,
  ) {
    final doc = AgentSchema.decode(snapshot);
    return widget.agent != null
        ? _agentFields(doc, lib, servers)
        : _skillFields(doc);
  }

  /// What an agent's MCP servers read as in its settings diffs: one reading
  /// for the current version and every one of [revs], so two versions never
  /// differ only by what had loaded. Null until the server list has, and
  /// for a server not on this device the names of servers deleted here: the
  /// diffs leave the servers out until then, as the Workshop's Changes does,
  /// rather than name them "MCP server" (REG-276.2).
  _ServerNames? _serverNames(List<AgentRevision> revs, AgentLibrary lib) {
    final agent = widget.agent;
    if (agent == null || !ref.watch(mcpServersProvider).hasValue) return null;
    final titles = ref.watch(agentToolServersProvider);
    final deleted = watchDeletedServerNames(ref, {
      for (final settings in [
        (lib.agent(widget.targetId) ?? agent).settings,
        for (final r in revs)
          AgentSchema.parseAgent(AgentSchema.decode(r.snapshot)).parsedSettings,
      ])
        for (final id in settings.tools.keys) ?AgentToolIds.mcpServerId(id),
    }, titles);
    return deleted == null ? null : (titles: titles, deleted: deleted);
  }

  /// An agent version's MCP server switches (`mcp:<id>` → on or off),
  /// which its settings diff leaves out until their names have loaded.
  static Map<String, bool> _serverSwitches(AgentSettings settings) => {
    for (final MapEntry(:key, :value) in settings.tools.entries)
      if (AgentToolIds.mcpServerId(key) != null) key: value,
  };

  Map<String, String> _agentFields(
    Map<String, Object?> doc,
    AgentLibrary lib,
    _ServerNames? servers,
  ) {
    final l10n = AppLocalizations.of(context);
    final a = AgentSchema.parseAgent(doc);
    // Exact pin when the snapshot has one (newer revisions), else the name.
    final body = doc['agent'];
    final deletedSkill = body is Map ? body['deletedSkill'] : null;
    final deleted = deletedSkill is Map<String, Object?>
        ? AgentSchema.parseSkill(deletedSkill)
        : null;
    final ref = body is Map ? body[kRevisionModelRefKey] : null;
    final surface = widget.agent!.surface;
    final model = ref is String
        // A missing pinned model must not be presented as "Any model".
        ? agentModelPinLabel(
            l10n,
            surface,
            ref,
            this.ref.watch(modelDisplayNameProvider(ref)),
          )
        : (a.modelName ?? l10n.agentModelAny);
    // The effort reads as the tier the pin this revision restores runs it at.
    final pinned = this.ref.watch(
      modelForRefProvider(
        AgentLoader.revisionModelRef(
          ref,
          modelName: a.modelName,
          currentRef: (lib.agent(widget.targetId) ?? widget.agent!).modelRef,
        ),
      ),
    );
    // A Draw agent's instructions are its prompt prefix. A revision saved
    // before prefixes were kept has none, so there is nothing to compare:
    // the field is left out rather than shown as cleared.
    final prefix = body is Map ? body[kRevisionPromptPrefixKey] : null;
    final isDraw = surface == AgentSurface.draw;
    return {
      l10n.agentName: a.nameText,
      l10n.agentSectionModel: model,
      l10n.agentDescription: a.descriptionText,
      l10n.agentAvatar: a.avatarText,
      if (!isDraw) l10n.agentSectionInstructions: a.instructionsText,
      if (isDraw && prefix is String) l10n.agentSectionInstructions: prefix,
      l10n.agentSectionSettings: agentSettingsDiffText(
        l10n,
        a.parsedSettings,
        model: pinned,
        toolServers: servers?.titles,
        deletedNames: servers?.deleted ?? const {},
      ),
      l10n.agentSectionSkills: [
        for (final e in a.skills)
          if (e.refId != null &&
              (lib.skill(e.refId) != null || deleted?.id == e.refId))
            lib.skill(e.refId)?.name ?? deleted!.nameText
          else if (e.inline != null)
            e.inline!.nameText,
      ].join('\n'),
    };
  }

  Map<String, String> _skillFields(Map<String, Object?> doc) {
    final l10n = AppLocalizations.of(context);
    final s = AgentSchema.parseSkill(doc).toSkill(id: '');
    return {
      l10n.skillName: s.name,
      l10n.agentDescription: s.description,
      l10n.agentAvatar: s.avatar,
      l10n.skillInstructions: s.instructions,
    };
  }

  Future<void> _restore(AgentRevision r) async {
    final l10n = AppLocalizations.of(context);
    final notifications = ref.read(notificationServiceProvider.notifier);
    try {
      await ref.read(agentLoaderProvider).restoreRevision(r);
      await ref.read(agentRegistryProvider.notifier).refresh();
    } on AgentLoadException catch (e) {
      final message = l10n.agentSaveFailed(
        e.issues
            .map((i) => checkIssueText(l10n, i))
            .join(l10n.sentenceSeparator),
      );
      AppLog.error('agents', message, e);
      notifications.flash(message, level: NotificationLevel.error);
      return;
    } catch (error, stack) {
      // Anything else (a full disk, a locked database) is said too
      // (AGT-59 line 1).
      final message = l10n.agentSaveFailed(l10n.errorGeneral);
      AppLog.error('agents', message, error, stack);
      notifications.flash(message, level: NotificationLevel.error);
      return;
    }
    AppLog.log('agents', l10n.historyRestored);
    notifications.flash(l10n.historyRestored);
    if (mounted) setState(_load);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final lib = ref.watch(agentLibraryProvider);
    final locale = Localizations.localeOf(context).toLanguageTag();
    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        leading: const TopBarBackButton(),
        leadingWidth: topBarLeadingWidth(1),
        title: Text(l10n.historyTitle),
      ),
      // Clear of a side system bar or cutout, as the top bar (XC-46); the
      // list's end 16 px above the navigation bar (AGT-40.2).
      body: SafeArea(
        top: false,
        bottom: false,
        child: FutureBuilder<List<AgentRevision>>(
          future: _revisions,
          builder: (context, snap) {
            final revs = snap.data;
            if (revs == null) {
              return const Center(child: CircularProgressIndicator());
            }
            if (revs.isEmpty) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(AppSpacing.xl),
                  child: Text(
                    l10n.agentHistoryEmpty,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: context.appSecondaryText),
                  ),
                ),
              );
            }
            final servers = _serverNames(revs, lib);
            final current = _currentFields(lib, servers);
            return ListView.separated(
              padding: withSystemBarBelow(
                context,
                const EdgeInsets.all(AppSpacing.md),
              ),
              itemCount: revs.length,
              separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.sm),
              itemBuilder: (context, i) {
                final r = revs[i];
                final before = _fieldsOf(r.snapshot, lib, servers);
                final document = AgentSchema.decode(r.snapshot);
                final body = document['agent'];
                final deleted = body is Map ? body['deletedSkill'] : null;
                final deletedId = deleted is Map<String, Object?>
                    ? AgentSchema.parseSkill(deleted).id
                    : null;
                final missingSkill =
                    widget.agent != null &&
                    AgentSchema.parseAgent(document).skills.any(
                      (entry) =>
                          entry.refId != null &&
                          lib.skill(entry.refId) == null &&
                          entry.refId != deletedId,
                    );
                // Until their names have loaded the settings diffs leave the
                // servers out: a version whose servers differ still differs
                // there, rather than read "Same as the current version."
                // (AGT-52 line 1).
                final serversDiffer =
                    servers == null &&
                    widget.agent != null &&
                    !mapEquals(
                      _serverSwitches(
                        AgentSchema.parseAgent(document).parsedSettings,
                      ),
                      _serverSwitches(
                        (lib.agent(widget.targetId) ?? widget.agent!).settings,
                      ),
                    );
                // Only fields both versions record: an old revision may lack
                // one that is recorded now.
                final changed = [
                  for (final key in current.keys)
                    if (before.containsKey(key) &&
                        (before[key] != current[key] ||
                            (serversDiffer &&
                                key == l10n.agentSectionSettings)))
                      key,
                ];
                // Opened or shut, the card keeps its hairline all round:
                // no ExpansionTile lines along its top and bottom, as the
                // provider cards (owner, 2026-11-28, AGT-57.3 A).
                return SettingsCard(
                  child: Theme(
                    data: Theme.of(
                      context,
                    ).copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(
                      shape: const RoundedRectangleBorder(),
                      collapsedShape: const RoundedRectangleBorder(),
                      title: Text(_source(l10n, r.source)),
                      subtitle: Text(
                        [
                          MaterialLocalizations.of(
                            context,
                          ).formatMediumDate(r.createdAt),
                          TimeOfDay.fromDateTime(r.createdAt).format(context),
                          // An Apply's note is the request it answered.
                          if (r.note.isNotEmpty) r.note,
                        ].join(' · '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      childrenPadding: const EdgeInsets.fromLTRB(
                        AppSpacing.md,
                        0,
                        AppSpacing.md,
                        AppSpacing.md,
                      ),
                      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                      key: ValueKey('${r.id}$locale'),
                      children: [
                        Text(
                          l10n.historyCompare,
                          style: Theme.of(context).textTheme.labelMedium,
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        if (changed.isEmpty)
                          Text(l10n.historyNoDifference)
                        else
                          for (final key in changed) ...[
                            Padding(
                              padding: const EdgeInsets.only(
                                top: AppSpacing.sm,
                              ),
                              child: SettingsSectionLabel(label: key),
                            ),
                            // Restoring takes the old version back: show it as
                            // the change from what is current now.
                            DiffView(
                              before: current[key]!,
                              after: before[key] ?? '',
                            ),
                          ],
                        const SizedBox(height: AppSpacing.sm),
                        Align(
                          alignment: Alignment.centerRight,
                          child: FilledButton.tonal(
                            onPressed: changed.isEmpty || missingSkill
                                ? null
                                : () => _restore(r),
                            child: Text(l10n.historyRestore),
                          ),
                        ),
                        if (missingSkill) Text(l10n.agtDeletedSkillRestore),
                      ],
                    ),
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}
