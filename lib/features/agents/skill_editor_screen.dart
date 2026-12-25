import 'dart:async';
import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/log.dart';
import '../../core/text_cut.dart';
import '../../data/repos/agent_repo.dart';
import '../../data/repos/repos_provider.dart';
import '../../l10n/app_localizations.dart';
import '../../services/agents/agent_checker.dart';
import '../../services/agents/agent_loader.dart';
import '../../services/agents/agent_registry.dart';
import '../../services/agents/agent_schema.dart';
import '../../services/agents/skill_markdown.dart';
import '../../services/notification/notification_service.dart';
import '../../services/notification/report.dart';
import '../../ui/app_icons.dart';
import '../../ui/file_picking.dart';
import '../../ui/page_end_padding.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_markdown.dart';
import '../../ui/widgets/app_text_context_menu.dart';
import '../../ui/widgets/one_line_paste.dart';
import '../../ui/widgets/scroll_column.dart';
import '../../ui/widgets/top_bar.dart';
import '../settings/widgets/settings_section.dart';
import 'agent_avatar.dart';
import 'agent_editor_screen.dart';
import 'agent_history_screen.dart';
import 'check_issue_text.dart';
import 'editor_back.dart';
import 'workshop/workshop_controller.dart' show workshopAppliesSettled;
import 'workshop/workshop_screen.dart';

/// Writes a Markdown skill: identity, one instructions body, and usage metadata.
/// The buttons in the Instructions row of the skill editor (History,
/// Import and Preview) and of the agent editor (History and Test).
final instructionsRowButtonStyle = TextButton.styleFrom(
  minimumSize: const Size(0, 40),
  visualDensity: VisualDensity.standard,
  tapTargetSize: MaterialTapTargetSize.padded,
);

class SkillEditorScreen extends ConsumerStatefulWidget {
  const SkillEditorScreen({super.key, this.skill, this.draft});

  /// The skill being edited, or null to create one.
  final Skill? skill;

  /// Unsaved values to start from (the Workshop's "Open in editor").
  final Skill? draft;

  @override
  ConsumerState<SkillEditorScreen> createState() => _SkillEditorScreenState();
}

class _SkillEditorScreenState extends ConsumerState<SkillEditorScreen>
    with MeasuredTopBarTitle {
  late final TextEditingController _name;
  late final TextEditingController _description;
  late bool _unsafeDescription;
  late final TextEditingController _instructions;
  late String _avatar;
  late Skill _initial;
  Skill? _existing;
  late String _id;
  bool _externalSaved = false;
  String? _nameError;
  bool _saving = false;
  bool _preview = false;
  bool _normalizingMarkdown = false;

  /// The front matter the paste check last rejected. A long invalid header
  /// takes a noticeable time to parse on the UI isolate, so edits that leave
  /// it unchanged don't parse it again on every keystroke.
  String? _rejectedHeader;

  /// Plain Markdown/text files are decoded safely before importing instructions.
  /// JSON is retained only as the legacy Buddy document import boundary.
  static const _textGroup = XTypeGroup(
    extensions: ['txt', 'md', 'markdown', 'json'],
    uniformTypeIdentifiers: ['public.plain-text', 'public.text', 'public.json'],
    mimeTypes: ['text/plain', 'text/markdown', 'application/json'],
  );

  @override
  void initState() {
    super.initState();
    final s = widget.draft ?? widget.skill;
    _existing = widget.skill;
    _id = s?.id ?? ref.read(agentLoaderProvider).newId('sk');
    _name = TextEditingController(text: s?.name ?? '');
    _description = TextEditingController(text: s?.description ?? '');
    _unsafeDescription = hasOversizedCharacter(_description.text);
    _description.addListener(() {
      _unsafeDescription = hasOversizedCharacter(_description.text);
    });
    _instructions = TextEditingController(text: s?.instructions ?? '');
    _avatar = s?.avatar ?? '';
    _initial = _build();
    for (final c in [_name, _description, _instructions]) {
      c.addListener(() => setState(() {}));
    }
    _instructions.addListener(_normalizePastedMarkdown);
    EditorBack.add(this, _leave);
  }

  @override
  void dispose() {
    EditorBack.remove(this);
    _name.dispose();
    _description.dispose();
    _instructions.dispose();
    super.dispose();
  }

  Skill _build() => Skill(
    id: _id,
    name: _name.text.trim(),
    avatar: _avatar,
    description: _description.text.trim(),
    instructions: _instructions.text,
    origin: _existing?.origin ?? AgentOrigin.user,
    createdAt: _existing?.createdAt,
  );

  bool get _dirty {
    final now = _build();
    return !now.sameContentAs(_initial);
  }

  /// Saves, and closes the editor with what it saved: true once it did.
  Future<bool> _save() async {
    if (_unsafeDescription) return false;
    final l10n = AppLocalizations.of(context);
    final skill = _build();
    if (skill.name.isEmpty) {
      setState(() => _nameError = l10n.skillNameRequired);
      return false;
    }
    final library = ref.read(agentLibraryProvider);
    final clash = library.skills.where(
      (s) =>
          s.id != skill.id &&
          s.name.trim().toLowerCase() == skill.name.toLowerCase(),
    );
    if (clash.isNotEmpty) {
      setState(() => _nameError = l10n.skillNameTaken);
      return false;
    }
    // Editing a skill several agents share changes all of them: say which,
    // once more, before saving (design §5.3).
    final users = _existing == null
        ? const <Agent>[]
        : library.agentsUsing(skill.id);
    if (users.length > 1) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(l10n.skillSharedSaveTitle),
          content: Text(
            l10n.skillSharedSaveBody(
              users.map((a) => a.name).join(l10n.listSeparator),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(l10n.actionCancel),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.of(context).pop(true),
              icon: const Icon(AppIcons.statusCheck, size: 18),
              label: Text(l10n.actionSave),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return false;
    }
    setState(() => _saving = true);
    try {
      final saved = await ref.read(agentLoaderProvider).saveSkill(skill);
      await ref.read(agentRegistryProvider.notifier).refresh();
      if (!mounted) return false;
      _initial = saved;
      Navigator.of(context).pop(saved);
      return true;
    } on AgentLoadException catch (e) {
      if (!mounted) return false;
      setState(() => _saving = false);
      Report.errorFrom(
        ref,
        'agents',
        l10n.agentSaveFailed(
          e.issues
              .map((i) => checkIssueText(l10n, i))
              .join(l10n.sentenceSeparator),
        ),
        error: e,
      );
      return false;
    } catch (error, stack) {
      // Anything else (a full disk, a locked database): Save comes back and
      // says so, as for a refusal (AGT-59 line 1).
      if (!mounted) return false;
      setState(() => _saving = false);
      Report.errorFrom(
        ref,
        'agents',
        l10n.agentSaveFailed(l10n.errorGeneral),
        error: error,
        stack: stack,
      );
      return false;
    }
  }

  Future<void> _importFile() async {
    final l10n = AppLocalizations.of(context);
    final notifications = ref.read(notificationServiceProvider.notifier);
    final file = (await pickFiles(
      _textGroup,
      AppLocalizations.of(context).fileFilterText,
      settings: ref.read(settingsRepoProvider),
      multiple: false,
    )).firstOrNull;
    if (file == null) return;
    final bytes = await file.readAsBytes().whenComplete(
      () => deletePickedCopies([file]),
    );
    String text;
    try {
      text = const Utf8Decoder().convert(bytes);
    } on FormatException {
      AppLog.warn('agents', l10n.skillImportNotText);
      notifications.flash(
        l10n.skillImportNotText,
        level: NotificationLevel.warning,
      );
      return;
    }
    // A NUL byte means binary data that happens to decode.
    if (text.contains('\u0000')) {
      AppLog.warn('agents', l10n.skillImportNotText);
      notifications.flash(
        l10n.skillImportNotText,
        level: NotificationLevel.warning,
      );
      return;
    }
    if (!mounted) return;
    await _importMarkdown(text);
  }

  void _normalizePastedMarkdown() {
    if (_normalizingMarkdown) return;
    final raw = _instructions.text;
    if (!raw.startsWith('---\n') && !raw.startsWith('---\r\n')) return;
    final header = SkillMarkdown.frontMatterOf(raw);
    if (header != null && header == _rejectedHeader) return;
    try {
      final parsed = SkillMarkdown.parse(raw);
      if (parsed.body == raw) return;
      _normalizingMarkdown = true;
      _fillMarkdownMetadata(parsed);
      _instructions.value = TextEditingValue(
        text: parsed.body,
        selection: TextSelection.collapsed(offset: parsed.body.length),
      );
      _reportMarkdownKeys(parsed);
    } on FormatException {
      // An incomplete header remains editable source until it is valid.
      _rejectedHeader = header;
    } finally {
      _normalizingMarkdown = false;
    }
  }

  void _fillMarkdownMetadata(SkillMarkdown parsed) {
    if (_name.text.trim().isEmpty && parsed.name != null) {
      _name.text = parsed.name!;
    }
    if (_description.text.trim().isEmpty && parsed.description != null) {
      _description.text = parsed.description!;
    }
  }

  void _reportMarkdownKeys(SkillMarkdown parsed) {
    if (parsed.unknownKeys.isEmpty) return;
    final l10n = AppLocalizations.of(context);
    ref
        .read(notificationServiceProvider.notifier)
        .flash(
          l10n.skillMarkdownUnknownKeys(
            parsed.unknownKeys.join(l10n.listSeparator),
          ),
          level: NotificationLevel.warning,
        );
  }

  Future<void> _importMarkdown(String raw) async {
    final l10n = AppLocalizations.of(context);
    try {
      SkillMarkdown parsed;
      var legacyTools = false;
      Map<String, Object?>? document;
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, Object?>) document = decoded;
      } on FormatException {
        // A normal Markdown file does not need Buddy's JSON envelope.
      }
      // A Buddy skill document, the current format or the old one, is read
      // as AgentSchema reads it, not pasted whole (AGT-44 line 4).
      final format = document?['format'];
      if (format == 'buddy.skill/1' || format == AgentSchema.skillFormat) {
        legacyTools =
            format == 'buddy.skill/1' &&
            document!['tools'] is List &&
            (document['tools'] as List).isNotEmpty;
        final skill = AgentSchema.parseSkill(
          AgentSchema.upgradeLegacy(document!),
        ).toSkill(id: '');
        parsed = SkillMarkdown(
          body: skill.instructions,
          name: skill.name,
          description: skill.description,
        );
      } else {
        // A large file's YAML can take seconds: read it off the UI isolate.
        parsed = await SkillMarkdown.parseInBackground(raw);
        if (!mounted) return;
      }
      _normalizingMarkdown = true;
      _fillMarkdownMetadata(parsed);
      final current = _instructions.text;
      _instructions.text = current.trim().isEmpty
          ? parsed.body
          : '$current\n\n${parsed.body}';
      _preview = false;
      _reportMarkdownKeys(parsed);
      if (legacyTools) {
        ref
            .read(notificationServiceProvider.notifier)
            .flash(
              l10n.skillLegacyToolsNotImported,
              level: NotificationLevel.warning,
            );
      }
    } on FormatException {
      ref
          .read(notificationServiceProvider.notifier)
          .flash(
            l10n.skillMarkdownInvalidHeader,
            level: NotificationLevel.warning,
          );
    } finally {
      _normalizingMarkdown = false;
    }
  }

  /// Back: true once it closed this editor itself, as the agent editor's
  /// Back (REG-270 A).
  Future<bool> _leave() async {
    // What a page closed over this editor saved is read back first, as
    // the agent editor's Back does (REG-270 A).
    if (_reading case final reading?) {
      await reading;
      if (!mounted) return false;
    }
    if (!_dirty) {
      // A save made elsewhere is no save of the proposal Open in editor
      // shows: the Workshop records what this editor closes with as that
      // proposal's, so it gets nothing then (REG-271's follow-up).
      Navigator.of(
        context,
      ).pop(_externalSaved && widget.draft == null ? _existing : null);
      return true;
    }
    final route = ModalRoute.of(context);
    final l10n = AppLocalizations.of(context);
    final choice = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.agentUnsavedTitle),
        content: Text(l10n.agentUnsavedBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.agentDiscard),
          ),
          FilledButton.icon(
            onPressed: _unsafeDescription
                ? null
                : () => Navigator.of(context).pop(true),
            icon: const Icon(AppIcons.statusCheck, size: 18),
            label: Text(l10n.actionSave),
          ),
        ],
      ),
    );
    if (choice == null || !mounted || route?.isActive == false) return false;
    if (!choice) {
      Navigator.of(context).pop();
      return true;
    }
    final saved = await _save();
    return saved && (route == null || !route.isActive);
  }

  Future<void> _editWithAi() async {
    Object? saved;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => WorkshopScreen.forSkill(
          targetId: _existing?.id,
          draft: _build(),
          onSaved: (value) {
            if (value is Skill) saved = value;
          },
        ),
      ),
    );
    if (!mounted) return;
    // An Apply still saving when the Workshop closed lands first, and
    // names what it made (AGT-59 line 6).
    final settled = workshopAppliesSettled(ref);
    await _reloadExternal(() async {
      await settled;
      return _existing?.id ?? (saved is Skill ? (saved as Skill).id : null);
    }());
  }

  Future<void> _openHistory() async {
    final skill = _existing;
    if (skill == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => AgentHistoryScreen.skill(skill: skill)),
    );
    await _reloadExternal(skill.id);
  }

  /// A Used by agent, in its editor; on Back this skill is read again, as
  /// after History, in case it changed meanwhile.
  Future<void> _openAgent(Agent agent) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => AgentEditorScreen(agent: agent)),
    );
    await _reloadExternal(_existing?.id);
  }

  /// [_readExternal] while it runs, which Back waits for ([_leave]).
  Future<void>? _reading;

  Future<void> _reloadExternal(FutureOr<String?> id) async {
    final read = Completer<void>();
    _reading = read.future;
    try {
      await _readExternal(await id);
    } finally {
      read.complete();
      if (_reading == read.future) _reading = null;
    }
  }

  Future<void> _readExternal(String? id) async {
    if (id == null || !mounted) return;
    await ref.read(agentRegistryProvider.notifier).refresh();
    if (!mounted) return;
    final saved = ref.read(agentLibraryProvider).skill(id);
    if (saved == null || saved.updatedAt == _existing?.updatedAt) return;
    _externalSaved = true;
    if (_dirty) {
      final l10n = AppLocalizations.of(context);
      final reload = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(l10n.agtEditorChangedTitle),
          content: Text(l10n.agtEditorChangedBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.agtKeepLocal),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n.agtReload),
            ),
          ],
        ),
      );
      if (!mounted) return;
      if (reload != true) {
        setState(() {
          _existing = saved;
          _id = saved.id;
        });
        return;
      }
    }
    setState(() {
      _existing = saved;
      _id = saved.id;
      _name.text = saved.name;
      _description.text = saved.description;
      _instructions.text = saved.instructions;
      _avatar = saved.avatar;
      _initial = _build();
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final library = ref.watch(agentLibraryProvider);
    final users = _existing == null
        ? const <Agent>[]
        : library.agentsUsing(_id);
    Widget label(String text, [String? tokens]) => Padding(
      padding: const EdgeInsets.only(top: AppSpacing.md, bottom: AppSpacing.xs),
      child: Row(
        children: [
          Expanded(child: SettingsSectionLabel(label: text)),
          if (tokens != null)
            Text(
              tokens,
              style: theme.textTheme.labelSmall?.copyWith(
                color: context.appSecondaryText,
              ),
            ),
        ],
      ),
    );

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leave();
      },
      child: Scaffold(
        appBar: AppBar(
          centerTitle: true,
          leading: TopBarBackButton(onPressed: _leave),
          leadingWidth: topBarLeadingWidth(1),
          // As the agent editor's (AGT-35).
          title: measuredTopBarTitle(
            _existing == null ? l10n.skillNew : l10n.skillEdit,
          ),
          bottom: measuredTopBarTitleRow(
            _existing == null ? l10n.skillNew : l10n.skillEdit,
          ),
          actions: [
            TopBarCluster.actions(
              children: [
                TextButton.icon(
                  onPressed: _editWithAi,
                  icon: const Icon(AppIcons.workshop, size: 18),
                  label: Text(l10n.agentEditWithAi),
                ),
                TextButton.icon(
                  onPressed: _saving || _unsafeDescription ? null : _save,
                  icon: const Icon(AppIcons.statusCheck, size: 18),
                  label: Text(l10n.actionSave),
                ),
              ],
            ),
          ],
        ),
        // Clear of a side system bar or cutout, as the top bar (XC-46), and
        // its end 16 px above the navigation bar (AGT-40.2).
        body: SafeArea(
          top: false,
          bottom: false,
          child: ScrollColumn(
            padding: withSystemBarBelow(
              context,
              const EdgeInsets.all(AppSpacing.md),
            ),
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Tooltip(
                    message: l10n.agentAvatar,
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () async {
                        final picked = await pickAvatar(
                          context,
                          current: _avatar,
                        );
                        if (picked != null && mounted) {
                          setState(() => _avatar = picked);
                        }
                      },
                      child: AgentAvatar(
                        avatar: _avatar,
                        name: _name.text,
                        fallback: AppIcons.skill,
                        size: 52,
                        // The button reads its emoji: the setting's value.
                        excludeFromSemantics: false,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      children: [
                        // One line: a pasted line break is a space, as in
                        // the Description (owner, 2026-11-28, AGT-57.2 A).
                        OneLinePaste(
                          child: TextField(
                            controller: _name,
                            maxLength: AgentChecker.maxSkillNameLength,
                            decoration: InputDecoration(
                              labelText: l10n.skillName,
                              hintText: l10n.skillNameHint,
                              errorText: _nameError,
                              counterText: '',
                            ),
                            onChanged: (_) {
                              if (_nameError != null) {
                                setState(() => _nameError = null);
                              }
                            },
                            contextMenuBuilder: (context, state) =>
                                appTextContextMenu(
                                  context,
                                  state,
                                  buttonItems: OneLinePaste.menuItems(state),
                                ),
                          ),
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        // At most 65,536 characters (owner, 2026-11-15), on
                        // one line: a pasted line break becomes a space, as
                        // Save folds it, where the one-line field would drop
                        // it and join the words around it (AGT-44.2).
                        if (_unsafeDescription) ...[
                          Text(l10n.skillUnsafeDescription),
                          TextButton(
                            onPressed: () => _description.clear(),
                            child: Text(l10n.skillReplaceDescription),
                          ),
                        ] else
                          OneLinePaste(
                            child: TextField(
                              controller: _description,
                              maxLength: AgentChecker.maxSkillDescriptionLength,
                              decoration: InputDecoration(
                                labelText: l10n.agentDescription,
                                hintText: l10n.agentDescriptionHint,
                                counterText: '',
                              ),
                              contextMenuBuilder: (context, state) =>
                                  appTextContextMenu(
                                    context,
                                    state,
                                    buttonItems: OneLinePaste.menuItems(state),
                                  ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(
                  top: AppSpacing.md,
                  bottom: AppSpacing.xs,
                ),
                // History (a saved skill's) and Import beside Preview, in its
                // style (owner, 2026-11-16, request 30); the buttons go below
                // the label where the row can't hold them all, and below
                // one another where one line can't.
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SettingsSectionLabel(label: l10n.skillMarkdownInstructions),
                    Wrap(
                      children: [
                        if (_existing != null)
                          TextButton.icon(
                            onPressed: _openHistory,
                            icon: const Icon(AppIcons.pastItems, size: 18),
                            label: Text(l10n.agentHistory),
                            style: instructionsRowButtonStyle,
                          ),
                        TextButton.icon(
                          onPressed: _importFile,
                          icon: const Icon(AppIcons.importFile, size: 18),
                          label: Text(l10n.skillImportFile),
                          style: instructionsRowButtonStyle,
                        ),
                        TextButton.icon(
                          onPressed: () => setState(() => _preview = !_preview),
                          icon: Icon(
                            _preview
                                ? AppIcons.markdownSource
                                : AppIcons.markdownPreview,
                            size: 18,
                          ),
                          label: Text(
                            _preview ? l10n.skillSource : l10n.skillPreview,
                          ),
                          style: instructionsRowButtonStyle,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (_preview)
                Container(
                  key: const ValueKey('skill-markdown-preview'),
                  padding: const EdgeInsets.all(AppSpacing.md),
                  decoration: BoxDecoration(
                    border: Border.all(color: theme.colorScheme.outline),
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                  ),
                  child: AppMarkdown(
                    data: _instructions.text,
                    fontSize: theme.textTheme.bodyMedium?.fontSize ?? 14,
                  ),
                )
              else
                TextField(
                  key: const ValueKey('skill-markdown-source'),
                  controller: _instructions,
                  maxLines: null,
                  minLines: 9,
                  keyboardType: TextInputType.multiline,
                  decoration: InputDecoration(
                    hintText: l10n.skillInstructionsHint,
                  ),
                  contextMenuBuilder: appTextContextMenu,
                ),
              if (_existing != null) ...[
                label(l10n.skillUsedBy(users.length)),
                // Each agent opens in its editor; Back returns to this skill
                // (owner, 2026-11-16, request 30).
                if (users.isNotEmpty)
                  Wrap(
                    spacing: AppSpacing.xs,
                    runSpacing: AppSpacing.xs,
                    children: [
                      for (final a in users)
                        ActionChip(
                          avatar: AgentAvatar(
                            avatar: a.avatar,
                            name: a.name,
                            fallback: AppIcons.agent,
                            size: 22,
                          ),
                          label: Text(a.name),
                          onPressed: () => _openAgent(a),
                        ),
                    ],
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
