import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/log.dart';
import '../../core/text_cut.dart';
import '../../data/repos/agent_repo.dart';
import '../../data/repos/repos_provider.dart';
import '../../domain/entities/provider.dart' as ent;
import '../../l10n/app_localizations.dart';
import '../../services/agents/agent_backup.dart' show SkillConflict;
import '../../services/agents/agent_checker.dart';
import '../../services/agents/agent_loader.dart';
import '../../services/agents/agent_registry.dart';
import '../../services/agents/agent_schema.dart';
import '../../services/agents/skill_markdown.dart';
import '../../services/incoming/incoming_file_service.dart';
import '../../services/notification/notification_service.dart';
import '../../services/notification/report.dart';
import '../../ui/app_icons.dart';
import '../../ui/file_picking.dart';
import '../../ui/file_type_groups.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/save_document_action.dart';
import '../../ui/widgets/settings_paths.dart';
import '../models/model_picker_sheet.dart';
import '../providers/providers_controller.dart';
import '../settings/mcp/mcp_sharing.dart' show importMcpServer;
import '../settings/widgets/settings_section.dart';
import 'agent_avatar.dart';
import 'agent_diff.dart';
import 'buddy_share.dart';
import 'check_issue_text.dart';
import 'library_page.dart';
import 'workshop/changes_pane.dart' show AgentSchemaText;

/// Sharing agents and skills as files (design §8).
///
/// A Buddy share file (`.bs`, [buddyShareExt]) contains a versioned
/// agent document with inline Skills, or a skill's. A skill is also shared
/// as UTF-8 Markdown with optional name/description YAML frontmatter, for
/// other apps: Share asks which (owner, 2026-11-21).
/// Neither ever carries API keys, provider ids, chats or revisions: a pinned
/// model travels as its API name and provider kind, when it still resolves.
const _skillExt = 'md';

const _typeGroup = XTypeGroup(
  extensions: [buddyShareExt, 'json', 'md', 'markdown', 'txt'],
  uniformTypeIdentifiers: ['public.data', 'public.json', 'public.plain-text'],
  mimeTypes: [
    'application/json',
    'application/octet-stream',
    'text/markdown',
    'text/plain',
  ],
);

const _markdownTypeGroup = XTypeGroup(
  extensions: ['md', 'markdown', 'txt'],
  uniformTypeIdentifiers: ['public.plain-text'],
  mimeTypes: ['text/markdown', 'text/plain'],
);

/// Import parsing is separate from UI and writes. Historical Buddy JSON is
/// upgraded only at this boundary; ordinary Markdown is never executable.
class AgentImportDocument {
  const AgentImportDocument(
    this.document, {
    this.unknownKeys = const [],
    this.legacyToolsDropped = false,
  });
  final Map<String, Object?> document;
  final List<String> unknownKeys;
  final bool legacyToolsDropped;

  static AgentImportDocument parse(String text, {required String fileName}) {
    final ext = fileName.split('.').last.toLowerCase();
    if (const {'md', 'markdown', 'txt'}.contains(ext)) {
      final markdown = SkillMarkdown.parse(text);
      final leaf = fileName.split(RegExp(r'[/\\]')).last;
      final stem = leaf.contains('.')
          ? leaf.substring(0, leaf.lastIndexOf('.'))
          : leaf;
      // A name taken from the file is only a default, so it is made to pass
      // the checker: one line, each character a name can't hold (a line
      // break, a tab, another control, a text-direction mark) a space, cut
      // to the limit at a whole character (REG-303 line 2; AGT-51.1 A). A
      // name written in the front matter is checked as written.
      final fileTitle = stem
          .replaceAll('\r\n', ' ')
          .replaceAll(AgentChecker.nameControls, ' ')
          .trim()
          .characters
          .take(AgentChecker.maxSkillNameLength)
          .string
          .trim();
      final skill = markdown.applyTo(const Skill(id: '', name: ''));
      return AgentImportDocument(
        AgentSchema.emitSkill(
          skill.name.trim().isEmpty ? skill.copyWith(name: fileTitle) : skill,
          includeId: false,
        )..remove('avatar'),
        unknownKeys: markdown.unknownKeys,
      );
    }
    final Map<String, Object?> doc;
    final bool dropped;
    try {
      final raw = jsonDecode(text);
      if (raw is! Map<String, Object?>) throw const FormatException();
      dropped =
          raw['format'] == 'buddy.skill/1' &&
          raw['tools'] is List &&
          (raw['tools'] as List).isNotEmpty;
      // Agent documents never name the user's MCP servers (MCP_PLAN §7,
      // §12 row 9): one in a file is dropped, quietly, like on export.
      // Fold skill descriptions here, once, where a large file is parsed in
      // the background; toSkill then finds them already one line.
      doc = _foldSkillDescriptions(
        AgentSchema.withoutToolServers(AgentSchema.upgradeLegacy(raw)),
      );
    } on Error {
      // A field of an unexpected type is a malformed file, not a crash.
      throw const FormatException();
    }
    if (!AgentSchema.knownFormats.contains(AgentSchema.formatOf(doc))) {
      throw const FormatException();
    }
    return AgentImportDocument(doc, legacyToolsDropped: dropped);
  }

  /// A skill file's description and an agent file's inline skills' as
  /// one line ([Skill.foldDescription]), as a Markdown file's already are.
  static Map<String, Object?> _foldSkillDescriptions(Map<String, Object?> doc) {
    Map<String, Object?> fold(Map<String, Object?> skill) =>
        switch (skill['description']) {
          final String d => {...skill, 'description': Skill.foldDescription(d)},
          _ => skill,
        };
    if (AgentSchema.formatOf(doc) == AgentSchema.skillFormat) return fold(doc);
    final agent = doc['agent'];
    if (agent is! Map<String, Object?> || agent['skills'] is! List) return doc;
    return {
      ...doc,
      'agent': {
        ...agent,
        'skills': [
          for (final entry in agent['skills']! as List)
            if (entry case {'new': final Map<String, Object?> skill})
              {...entry as Map<String, Object?>, 'new': fold(skill)}
            else
              entry,
        ],
      },
    };
  }

  /// [parse], off the UI isolate when [text] is longer than
  /// [SkillMarkdown.backgroundLength]: a hand-written SKILL.md of megabytes
  /// takes YAML seconds, which would stop the app's frames.
  static Future<AgentImportDocument> parseInBackground(
    String text, {
    required String fileName,
  }) => text.length > SkillMarkdown.backgroundLength
      ? compute(_parseImport, (text, fileName))
      : Future.sync(() => parse(text, fileName: fileName));
}

AgentImportDocument _parseImport((String, String) file) =>
    AgentImportDocument.parse(file.$1, fileName: file.$2);

/// Imports past this size are refused: an agent is text, not a dataset.
const _maxImportBytes = 20 * 1024 * 1024;

/// [name] as a file name with extension [ext], safe on every platform: what
/// a shared agent, skill or MCP server file is suggested as.
String shareFileName(String name, String ext) {
  final safe = name
      .trim()
      .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '')
      .replaceAll(RegExp(r'\s+'), ' ');
  // Reserve extension space within common filesystem component limits in both
  // UTF-8 bytes and UTF-16 units, without splitting a display character.
  final budget = 255 - ext.length - 1;
  final basename = StringBuffer();
  var bytes = 0;
  var units = 0;
  for (final grapheme in safe.characters) {
    final size = utf8.encode(grapheme).length;
    if (bytes + size > budget || units + grapheme.length > budget) break;
    basename.write(grapheme);
    bytes += size;
    units += grapheme.length;
  }
  return '${basename.isEmpty ? 'agent' : basename}.$ext';
}

/// [agent] as a shareable `.bs` document: skills inline, no id, the
/// model only when it still resolves, and no MCP servers (MCP_PLAN §7). A
/// skill [skills] doesn't hold (deleted while its Undo is offered) is left
/// out, as Chat and the Workshop leave it out, never written as a ref to
/// this device's library, which no import where it is gone takes (AGT-53
/// line 2).
Map<String, Object?> agentShareDocument(
  Agent agent, {
  required Map<String, Skill> skills,
  List<ent.Model> models = const [],
  List<ent.Provider> providers = const [],
}) => AgentSchema.withoutToolServers(
  AgentSchema.emitAgent(
    agent.copyWith(
      skillIds: [
        for (final id in agent.skillIds)
          if (skills.containsKey(id)) id,
      ],
    ),
    skills: skills,
    inlineSkills: true,
    includeId: false,
    includeModel:
        agent.modelRef == '' ||
        models.any((m) => '${m.providerId}/${m.id}' == agent.modelRef),
    models: {for (final m in models) '${m.providerId}/${m.id}': m},
    providerKinds: {for (final p in providers) p.id: p.kind},
  ),
);

Future<void> shareAgent(
  BuildContext context,
  WidgetRef ref,
  Agent agent,
) async {
  final lib = ref.read(agentLibraryProvider);
  final data = ref.read(providersControllerProvider).asData?.value;
  final doc = agentShareDocument(
    agent,
    skills: lib.skillsById,
    models: data?.models ?? const [],
    providers: data?.providers ?? const [],
  );
  final result = await saveDocument(
    settings: ref.read(settingsRepoProvider),
    text: AgentSchema.encode(doc),
    suggestedName: shareFileName(agent.name, buddyShareExt),
    mimeType: 'application/json',
    acceptedTypeGroups: [
      FileTypeGroups.labeled(
        _typeGroup,
        AppLocalizations.of(context).fileFilterAgentOrSkill,
      ),
    ],
    shareSubject: agent.name,
  );
  if (context.mounted && result.outcome == SaveDocumentOutcome.failed) {
    Report.errorFrom(ref, 'agents', AppLocalizations.of(context).shareNotSaved);
  }
}

/// The answer of [SkillShareDialog]; null is Cancel.
enum SkillShareFormat { buddy, markdown }

/// Share on a skill's row: asks first whether the file is a Buddy share
/// file, for Buddy, or Markdown, for other apps (owner, 2026-11-21), unless
/// [format] already says.
Future<void> shareSkill(
  BuildContext context,
  WidgetRef ref,
  Skill skill, {
  SkillShareFormat? format,
}) async {
  format ??= await showDialog<SkillShareFormat>(
    context: context,
    builder: (_) => SkillShareDialog(name: skill.name),
  );
  if (format == null || !context.mounted) return;
  final l10n = AppLocalizations.of(context);
  final buddy = format == SkillShareFormat.buddy;
  final result = await saveDocument(
    settings: ref.read(settingsRepoProvider),
    text: buddy
        ? AgentSchema.encode(AgentSchema.emitSkill(skill, includeId: false))
        : SkillMarkdown.encode(skill),
    suggestedName: shareFileName(skill.name, buddy ? buddyShareExt : _skillExt),
    mimeType: buddy ? 'application/json' : 'text/markdown',
    acceptedTypeGroups: [
      buddy
          ? FileTypeGroups.labeled(_typeGroup, l10n.fileFilterAgentOrSkill)
          : FileTypeGroups.labeled(_markdownTypeGroup, l10n.fileFilterMarkdown),
    ],
    shareSubject: skill.name,
  );
  if (context.mounted && result.outcome == SaveDocumentOutcome.failed) {
    Report.errorFrom(ref, 'agents', AppLocalizations.of(context).shareNotSaved);
  }
}

/// Share's question for a skill named [name]: a Buddy file (`.bs`), which
/// keeps everything, or Markdown (`.md`), which other apps read and which
/// leaves out the avatar. Pops a [SkillShareFormat]; null is Cancel.
class SkillShareDialog extends StatelessWidget {
  const SkillShareDialog({super.key, required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    Widget choice(SkillShareFormat format, String title, String hint) =>
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(title),
          subtitle: Text(hint),
          onTap: () => Navigator.pop(context, format),
        );
    return AlertDialog(
      title: Text(l10n.skillShareTitle(name)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          choice(
            SkillShareFormat.buddy,
            l10n.skillShareBuddy,
            l10n.skillShareBuddyHint,
          ),
          choice(
            SkillShareFormat.markdown,
            l10n.skillShareMarkdown,
            l10n.skillShareMarkdownHint,
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.actionCancel),
        ),
      ],
    );
  }
}

/// The conflicts an import would raise, given the library.
List<SkillConflict> importConflicts(
  Map<String, Object?> doc,
  AgentLibrary lib,
) {
  final incoming = <SkillDoc>[];
  if (AgentSchema.formatOf(doc) == AgentSchema.skillFormat) {
    incoming.add(AgentSchema.parseSkill(doc));
  } else {
    for (final e in AgentSchema.parseAgent(doc).skills) {
      if (e.inline != null) incoming.add(e.inline!);
    }
  }
  final out = <SkillConflict>[];
  // One conflict per library skill, as a backup Merge asks
  // (`AgentBackup.conflictsWith`): copies sharing a name share its answer,
  // and a file of thousands of them (which the checker refuses) would build
  // a change list for each (AGT-50).
  final seen = <String>{};
  for (final s in incoming) {
    final key = s.nameText.toLowerCase();
    final mine = lib.skills
        .where((x) => x.name.trim().toLowerCase() == key)
        .firstOrNull;
    if (mine == null || !seen.add(key)) continue;
    final theirs = s.toSkill(id: mine.id, base: mine);
    if (!mine.sameContentAs(theirs)) out.add(SkillConflict(mine, theirs));
  }
  return out;
}

/// Settings › Agents' and Settings › Skills' Import: either kind of file, by
/// Import or dropped on the page.
LibraryImport agentOrSkillImport(AppLocalizations l10n) => LibraryImport(
  run: importAgentOrSkill,
  dropHint: l10n.fileDropImportHint,
  refused: l10n.importNotValid,
);

/// Opens a file, previews it, asks about conflicts, and imports it: the one
/// handed over by Open with ([incomingPath], an inbox copy), or [dropped] on
/// Settings › Agents or Skills (the user's original, never deleted), or else
/// one the user picks.
Future<void> importAgentOrSkill(
  BuildContext context,
  WidgetRef ref, {
  String? incomingPath,
  XFile? dropped,
}) async {
  assert(incomingPath == null || dropped == null);
  final l10n = AppLocalizations.of(context);
  final notifications = ref.read(notificationServiceProvider.notifier);
  final file =
      dropped ??
      (incomingPath == null
          ? (await pickFiles(
              _typeGroup,
              AppLocalizations.of(context).fileFilterAgentOrSkill,
              settings: ref.read(settingsRepoProvider),
              multiple: false,
              limit: _maxImportBytes,
            )).firstOrNull
          : XFile(incomingPath));
  if (file == null) return;
  late AgentImportDocument imported;
  try {
    String? text;
    try {
      if (await file.length() > _maxImportBytes) throw const FormatException();
      text = utf8.decode(await file.readAsBytes());
      // A NUL byte means binary data that happens to decode (a UTF-16 file
      // without its mark), refused as the skill editor's Import refuses it
      // (AGT-47 line 3).
      if (text.contains('\u0000')) {
        AppLog.warn('agents', l10n.skillImportNotText);
        notifications.flash(
          l10n.skillImportNotText,
          level: NotificationLevel.warning,
        );
        return;
      }
      // A share file holding an MCP server goes to Settings › MCP servers'
      // import, as if picked there (owner, 2026-11-21); this copy is
      // removed below once it has read it.
      if (isBuddyShareName(file.name) &&
          buddyShareKindOf(text) == BuddyShareKind.mcpServer) {
        if (context.mounted) {
          await importMcpServer(context, ref, dropped: file);
        }
        return;
      }
      imported = await AgentImportDocument.parseInBackground(
        text,
        fileName: file.name,
      );
    } on FormatException {
      // Readable Markdown fails only on its front matter: say so, as the
      // skill editor's import does, rather than "not a Buddy skill".
      final markdown = _markdownTypeGroup.extensions!.contains(
        file.name.split('.').last.toLowerCase(),
      );
      final message = text != null && markdown
          ? l10n.skillMarkdownInvalidHeader
          // A share file may have held any of the three.
          : isBuddyShareName(file.name)
          ? l10n.shareImportNotValid
          : l10n.importNotValid;
      AppLog.warn('agents', message);
      notifications.flash(message, level: NotificationLevel.warning);
      return;
    }
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) => _ImportPreview(imported: imported),
    );
  } finally {
    if (incomingPath != null) {
      await deleteIncomingCopy(incomingPath);
    } else if (dropped == null) {
      await deletePickedCopies([file]);
    }
  }
}

class _ImportPreview extends ConsumerStatefulWidget {
  const _ImportPreview({required this.imported});
  final AgentImportDocument imported;
  Map<String, Object?> get doc => imported.document;

  @override
  ConsumerState<_ImportPreview> createState() => _ImportPreviewState();
}

class _ImportPreviewState extends ConsumerState<_ImportPreview> {
  final _choices = <String, SkillConflictChoice>{};
  bool _busy = false;
  String? _selectedModel;

  /// The document as checked and imported: its own id never selects what an
  /// import overwrites. Computed once with what the preview shows from it,
  /// not on every build (a large file's text costs real time to walk).
  late final Map<String, Object?> _checked = () {
    final checked = <String, Object?>{...widget.doc};
    if (_isSkill) {
      checked.remove('id');
    } else if (checked['agent'] is Map<String, Object?>) {
      checked['agent'] = <String, Object?>{
        ...(checked['agent']! as Map<String, Object?>),
      }..remove('id');
    }
    return checked;
  }();
  late final AgentDoc? _agent = _isSkill
      ? null
      : AgentSchema.parseAgent(_checked);
  late final String _title = _shown(
    _isSkill
        ? AgentSchema.parseSkill(_checked).nameText
        : '${avatarGlyph(_agent!.avatarText)} ${_agent.nameText}'.trim(),
  );

  /// The instructions shown, trimmed, and [_shown].
  late final String _body = () {
    final raw = _isSkill
        ? AgentSchema.parseSkill(_checked).instructions
        : _agent!.instructionsText;
    return _shown((raw is String ? raw : '').trim());
  }();

  /// The name and instructions of each inline skill among the first
  /// [_maxPreviewRows] skills, the instructions [_shown] as the agent's are
  /// (AGT-47 line 2).
  late final List<String> _inlineSkills = [
    if (!_isSkill)
      for (final entry in _agent!.skills.take(_maxPreviewRows))
        if (entry.inline case final inline?)
          '${_shown(inline.nameText)}\n${_shown(inline.toSkill(id: '').instructions)}',
  ];

  /// A drawable whole-character prefix; the document is imported whole.
  static String _shown(String text) {
    final prefix = drawablePrefix(text, _maxPreviewBody);
    return prefix.length == text.length ? text : '$prefix…';
  }

  /// The preview's line for the checker's warning [w] on [checked]: an
  /// agent's model this device lacks names what happens instead, which a
  /// Draw agent's sentence says in Draw's words, as no chat model is
  /// involved (owner, 2026-11-30, AGT-59.3 A). With it, where the line
  /// names the model.
  static ({String text, TextRange? model}) _warningText(
    AppLocalizations l10n,
    CheckIssue w,
    Map<String, Object?> checked,
  ) {
    final agent = w.path == 'agent.model'
        ? AgentSchema.parseAgent(checked)
        : null;
    final model = agent?.modelName;
    if (agent == null || model == null) {
      return (text: checkIssueText(l10n, w), model: null);
    }
    final body = agent.bodyRaw;
    final sentence = body is Map && body['surface'] == 'draw'
        ? l10n.importModelMissingDraw
        : l10n.importModelMissing;
    // Found by a mark in its place, whatever words are around it.
    final at = sentence('\u0000').indexOf('\u0000');
    return (
      text: sentence(model),
      model: TextRange(start: at, end: at + model.length),
    );
  }

  /// [_warningText]'s line as the preview draws it: the model's name kept
  /// whole where it fits a line, as a Settings path is, never broken at
  /// its hyphen ("gpt-" / "image-2").
  static Widget _warningLine(
    AppLocalizations l10n,
    CheckIssue w,
    Map<String, Object?> checked,
  ) {
    final (:text, :model) = _warningText(l10n, w, checked);
    final shown = _shown(text);
    return SettingsPathText(shown, phrase: shown == text ? model : null);
  }

  static const _maxPreviewBody = 50000;

  /// The preview draws at most this many skills and this many problems, each
  /// list under a line counting the rest; the import still takes every skill
  /// and asks every conflict (AGT-49.1 A).
  static const _maxPreviewRows = 100;

  bool get _isSkill =>
      AgentSchema.formatOf(widget.doc) == AgentSchema.skillFormat;

  List<ent.Model> _modelMatches() {
    if (_isSkill) return const [];
    final data = ref.read(providersControllerProvider).asData?.value;
    if (data == null) return const [];
    final a = AgentSchema.parseAgent(widget.doc);
    if (a.modelName == null) return const [];
    return data.models.where((m) {
      if (a.modelKind == null) return m.id == a.modelName;
      final provider = data.providers
          .where((p) => p.id == m.providerId)
          .firstOrNull;
      return provider?.kind.name == a.modelKind && m.apiName == a.modelName;
    }).toList();
  }

  String? _importModel() {
    if (!_isSkill) {
      final doc = AgentSchema.parseAgent(widget.doc);
      if ((doc.bodyRaw as Map)['surface'] == 'draw' &&
          doc.hasModel &&
          doc.modelName == null) {
        return '';
      }
    }
    final matches = _modelMatches();
    if (matches.length == 1) {
      final m = matches.single;
      return '${m.providerId}/${m.id}';
    }
    return matches.any((m) => '${m.providerId}/${m.id}' == _selectedModel)
        ? _selectedModel
        : null;
  }

  Future<void> _import(List<SkillConflict> conflicts) async {
    final l10n = AppLocalizations.of(context);
    final notifications = ref.read(notificationServiceProvider.notifier);
    final navigator = Navigator.of(context);
    final loader = ref.read(agentLoaderProvider);
    setState(() => _busy = true);
    try {
      String name;
      if (_isSkill) {
        // A same-named library skill is never duplicated: identical content
        // reuses it, a clash keeps the user's unless they chose the import.
        final key = AgentSchema.parseSkill(widget.doc).nameText.toLowerCase();
        final same = ref
            .read(agentLibraryProvider)
            .skills
            .where((s) => s.name.trim().toLowerCase() == key)
            .firstOrNull;
        final conflict = conflicts.firstOrNull;
        final choice = conflict == null ? null : _choices[conflict.key];
        if (same != null && conflict == null) {
          name = same.name;
        } else if (conflict != null &&
            choice != SkillConflictChoice.useImported) {
          name = conflict.mine.name;
        } else {
          final saved = await loader.applySkillDocument(
            widget.doc,
            source: RevisionSource.import,
            targetId: conflict?.mine.id,
            mode: CheckMode.import,
            origin: AgentOrigin.imported,
          );
          name = saved.name;
        }
      } else {
        final saved = await loader.applyAgentDocument(
          widget.doc,
          source: RevisionSource.import,
          modelRef: _importModel(),
          keepModelRef: false,
          mode: CheckMode.import,
          conflicts: Map.of(_choices),
          origin: AgentOrigin.imported,
        );
        name = saved.name;
      }
      await ref.read(agentRegistryProvider.notifier).refresh();
      navigator.pop();
      final notices = [
        if (widget.imported.unknownKeys.isNotEmpty)
          l10n.skillMarkdownUnknownKeys(
            widget.imported.unknownKeys.join(l10n.listSeparator),
          ),
        if (widget.imported.legacyToolsDropped)
          l10n.skillLegacyToolsNotImported,
      ];
      final message = [l10n.importDone(name), ...notices].join('\n');
      AppLog.log('agents', message);
      notifications.flash(message);
    } on AgentLoadException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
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
    } catch (error, stack) {
      // Anything else (a full disk, a locked database): Import comes back
      // and says so, as for a refusal (AGT-59 line 1).
      if (!mounted) return;
      setState(() => _busy = false);
      Report.errorFrom(
        ref,
        'agents',
        l10n.agentSaveFailed(l10n.errorGeneral),
        error: error,
        stack: stack,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final lib = ref.watch(agentLibraryProvider);
    final providers = ref.watch(providersControllerProvider).asData?.value;
    final matches = _modelMatches();
    final chosenModel = matches
        .where((m) => '${m.providerId}/${m.id}' == _importModel())
        .firstOrNull;
    final chosenProvider = providers?.providers
        .where((p) => p.id == chosenModel?.providerId)
        .firstOrNull;
    final needsModel = matches.length > 1 && _importModel() == null;
    final ctx = CheckContext(
      agents: {for (final a in lib.agents) a.id: a},
      skills: lib.skillsById,
      modelNames: {
        if (matches.isNotEmpty) AgentSchema.parseAgent(widget.doc).modelName!,
      },
      toolServers: ref.watch(agentToolServersProvider),
    );
    final checked = _checked;
    final result = const AgentChecker().check(checked, ctx, CheckMode.import);
    final conflicts = importConflicts(checked, lib);
    final unanswered = conflicts.any((c) => _choices[c.key] == null);

    final title = _title;
    final body = _body;
    final agent = _agent;
    final skillEntries = agent?.skills ?? const <SkillEntry>[];
    final hiddenSkills = skillEntries.length - _maxPreviewRows;
    final skillNames = [
      for (final e in skillEntries.take(_maxPreviewRows))
        e.inline?.nameText ?? lib.skill(e.refId)?.name ?? '?',
    ];
    final shownErrors = result.errors.take(_maxPreviewRows).toList();
    final shownWarnings = result.warnings
        .take(_maxPreviewRows - shownErrors.length)
        .toList();
    final hiddenProblems =
        result.errors.length +
        result.warnings.length -
        shownErrors.length -
        shownWarnings.length;
    // What the import would let a model do or read: shown before accepting.
    final tools = <String>{...?agent?.parsedSettings.enabledTools};

    return AlertDialog(
      title: Text(l10n.importPreviewTitle),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(title, style: theme.textTheme.titleMedium),
              if (widget.imported.legacyToolsDropped)
                Text(l10n.skillLegacyToolsNotImported),
              if (widget.imported.unknownKeys.isNotEmpty)
                Text(
                  _shown(
                    l10n.skillMarkdownUnknownKeys(
                      widget.imported.unknownKeys.join(l10n.listSeparator),
                    ),
                  ),
                ),
              if (body.trim().isNotEmpty) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(body.trim(), style: theme.textTheme.bodySmall),
              ],
              if (skillNames.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.sm),
                SettingsSectionLabel(label: l10n.agentSectionSkills),
                if (hiddenSkills > 0)
                  Text(l10n.importMoreSkillsNotShown(hiddenSkills)),
                Text(_shown(skillNames.join(l10n.listSeparator))),
                for (final skill in _inlineSkills)
                  Text(skill, style: theme.textTheme.bodySmall),
              ],
              if (matches.length > 1) ...[
                const SizedBox(height: AppSpacing.sm),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(l10n.importModelChoose),
                  subtitle: Text(
                    chosenModel == null
                        ? l10n.importModelNotChosen
                        : '${chosenModel.displayName} · ${chosenProvider?.name ?? chosenModel.providerId}',
                  ),
                  trailing: const Icon(AppIcons.chevron),
                  onTap: _busy
                      ? null
                      : () => showAppPickerSheet<void>(
                          context: context,
                          builder: (_) => ModelPickerSheet(
                            title: l10n.importModelChoose,
                            currentRef: _importModel() ?? '',
                            modelFilter: (model) => matches.any(
                              (match) =>
                                  match.providerId == model.providerId &&
                                  match.id == model.id,
                            ),
                            onSelected: (value) =>
                                setState(() => _selectedModel = value),
                          ),
                        ),
                ),
              ],
              if (tools.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.sm),
                SettingsSectionLabel(label: l10n.agentTools),
                Text(
                  _shown(
                    AgentSchemaText.tools(
                      tools.toList()..sort(),
                      l10n,
                      separator: l10n.listSeparator,
                    ),
                  ),
                ),
              ],
              if (result.errors.isNotEmpty || result.warnings.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.sm),
                SettingsSectionLabel(label: l10n.importProblems),
                if (hiddenProblems > 0)
                  Text(l10n.importMoreProblemsNotShown(hiddenProblems)),
                for (final e in shownErrors)
                  Text(
                    _shown(checkIssueText(l10n, e)),
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                for (final w in shownWarnings) _warningLine(l10n, w, checked),
              ],
              for (final c in conflicts) ...[
                const SizedBox(height: AppSpacing.md),
                Text(
                  _shown(l10n.importConflictTitle(c.mine.name)),
                  style: theme.textTheme.titleSmall,
                ),
                const SizedBox(height: AppSpacing.xs),
                DiffView(
                  before: AgentSchemaText.skill(c.mine, l10n),
                  after: AgentSchemaText.skill(c.theirs, l10n),
                ),
                if (lib.agentsUsing(c.mine.id).length > 1)
                  Text(
                    l10n.skillSharedSaveBody(
                      lib
                          .agentsUsing(c.mine.id)
                          .map((a) => a.name)
                          .join(l10n.listSeparator),
                    ),
                    style: theme.textTheme.bodySmall,
                  ),
                SegmentedButton<SkillConflictChoice>(
                  emptySelectionAllowed: true,
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(
                      value: SkillConflictChoice.keepMine,
                      label: Text(l10n.importKeepMine),
                    ),
                    ButtonSegment(
                      value: SkillConflictChoice.useImported,
                      label: Text(l10n.importUseImported),
                    ),
                  ],
                  selected: {?_choices[c.key]},
                  onSelectionChanged: (s) => setState(() {
                    if (s.isEmpty) {
                      _choices.remove(c.key);
                    } else {
                      _choices[c.key] = s.first;
                    }
                  }),
                ),
              ],
              if (unanswered) ...[
                const SizedBox(height: AppSpacing.sm),
                Text(
                  l10n.importAnswerAll,
                  style: TextStyle(color: context.appSecondaryText),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.actionCancel),
        ),
        FilledButton(
          onPressed: _busy || !result.ok || unanswered || needsModel
              ? null
              : () => _import(conflicts),
          child: Text(l10n.importAction),
        ),
      ],
    );
  }
}
