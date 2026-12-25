import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/activity_registry.dart';
import '../../../core/log.dart';
import '../../../core/operation_owner.dart';
import '../../../core/text_cut.dart';
import '../../../data/attachments/attachment_store.dart';
import '../../../data/attachments/attachment_store_provider.dart';
import '../../../data/repos/agent_repo.dart';
import '../../../data/repos/mcp_server_repo.dart' show McpServerConfig;
import '../../../data/repos/repos_provider.dart';
import '../../../data/repos/session_repo.dart';
import '../../../data/repos/settings_repo.dart';
import '../../../data/repos/skill_choice.dart';
import '../../../domain/entities/provider.dart' show ModelCapabilities;
import '../../../domain/llm/llm.dart';
import '../../../domain/search/search.dart';
import '../../../l10n/app_localizations.dart';
import '../../../services/agents/agent_checker.dart';
import '../../../services/agents/agent_composer.dart';
import '../../../services/agents/agent_loader.dart';
import '../../../services/agents/agent_registry.dart';
import '../../../services/agents/agent_schema.dart';
import '../../../services/llm/llm_service.dart';
import '../../../services/llm/llm_service_provider.dart';
import '../../../services/llm/session_title.dart';
import '../../../services/llm/stream_background.dart';
import '../../../services/llm/tools/buddy_tool.dart';
import '../../../services/mcp/buddy_agents_server.dart';
import '../../../services/mcp/mcp_gallery.dart';
import '../../../services/mcp/mcp_providers.dart';
import '../../../services/notification/report.dart';
import '../../../services/settings/app_localizations_provider.dart';
import '../../../services/settings/title_model_provider.dart';
import '../../../ui/widgets/error_presenter.dart';
import '../../chat/chat_attachment_policy.dart';
import '../../chat/chat_controller.dart'
    show DocAttachment, chatEmptyReplyMarker, chatThinkingLimitMarker;
import '../../chat/mcp_chat_tools.dart';
import '../../models/model_display_name.dart';
import '../../providers/providers_controller.dart';
import 'chat_evidence.dart';
import 'helper_skills.dart';
import 'workshop_helper.dart';
import 'workshop_session_removals.dart';

part 'workshop_replies.dart';

/// Resolve persisted control markers and typed failures in the display locale.
/// A too-long session says to start a new session, the Workshop's own New
/// session (owner, 2026-11-18, XC-68.2 A).
String? presentWorkshopError(AppLocalizations l10n, String? error) =>
    switch (error) {
      null => null,
      chatThinkingLimitMarker => l10n.chatThinkingUsedOutputLimit,
      'chat.finish:length' => l10n.chatReplyLimit,
      'chat.finish:contentFilter' => l10n.chatReplySafety,
      chatEmptyReplyMarker => l10n.chatReplyEmpty,
      final error when error.startsWith('chat.attachmentRejected:') =>
        l10n.chatAttachmentRejected,
      final error => presentStoredError(
        l10n,
        error,
        context: ErrorContext.session,
      ),
    };

/// What a Workshop session is working on.
class WorkshopTarget {
  const WorkshopTarget(this.type, this.id);

  /// `agent` or `skill`.
  final String type;
  final String id;

  String encode() => jsonEncode({'type': type, 'id': id});

  static WorkshopTarget? decode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final m = jsonDecode(raw);
      if (m is Map && m['type'] is String && m['id'] is String) {
        return WorkshopTarget(m['type'] as String, m['id'] as String);
      }
    } on FormatException {
      return null;
    }
    return null;
  }
}

/// What an Apply replaces, read just before it saves
/// ([WorkshopController.applyBase]): the saved version as its revision
/// snapshot (null when the Apply creates one), the library's skill ids and
/// the session's target, encoded.
typedef ApplyBase = ({
  Map<String, Object?>? before,
  Set<String> skillIds,
  String? target,
});

/// A compact line for one helper tool call ("Looked at: IELTS tutor").
class WorkshopToolLine {
  const WorkshopToolLine({
    required this.tool,
    required this.ok,
    this.detail = '',
    this.problems = 0,
    this.declined = false,
  });
  final String tool;
  final bool ok;
  final String detail;
  final int problems;

  /// The user declined the call (a page asked for after MCP output): shown
  /// as Declined, grey, not as a failure; [ok] is false (C67-6 A, owner,
  /// 2026-11-15). Saved as its [SearchEntry.declined].
  final bool declined;
}

/// One attempt at a Workshop reply: what Retry keeps of each version it
/// made, as Chat keeps a reply's versions (owner, 2026-11-15). The shown
/// one is on its [WorkshopMessage] itself.
class WorkshopReplyVersion {
  const WorkshopReplyVersion({
    this.text = '',
    this.reasoning = '',
    this.tools = const [],
    this.toolSteps = const [],
    this.proposals = const [],
    this.mcpProposals = const [],
    this.citations = const {},
    this.openAiMessages = const [],
    this.incomplete = false,
    this.error,
    this.modelRef,
  });

  final String text;
  final String reasoning;
  final List<WorkshopToolLine> tools;
  final List<ToolStep> toolSteps;
  final List<ProposalPart> proposals;
  final List<McpServerProposal> mcpProposals;
  final Map<int, Citation> citations;
  final List<Map<String, dynamic>> openAiMessages;
  final bool incomplete;
  final String? error;
  final String? modelRef;

  WorkshopReplyVersion _withProposals(List<ProposalPart> proposals) =>
      WorkshopReplyVersion(
        text: text,
        reasoning: reasoning,
        tools: tools,
        toolSteps: toolSteps,
        proposals: proposals,
        mcpProposals: mcpProposals,
        citations: citations,
        openAiMessages: openAiMessages,
        incomplete: incomplete,
        error: error,
        modelRef: modelRef,
      );
}

class WorkshopMessage {
  const WorkshopMessage({
    required this.id,
    required this.role,
    required this.text,
    this.reasoning = '',
    this.attachedChat,
    this.attachedLabel,
    this.attachedOutside = ChatEvidenceOutside.none,
    this.tools = const [],
    this.toolSteps = const [],
    this.pendingApproval,
    this.proposals = const [],
    this.mcpProposals = const [],
    this.streaming = false,
    this.incomplete = false,
    this.error,
    required this.createdAt,
    this.imageFileIds = const [],
    this.docFiles = const [],
    this.citations = const {},
    this.openAiMessages = const [],
    this.modelRef,
    this.hidden = false,
    this.versions = const [],
    this.selectedVersion = 0,
    this.generatedTitle,
    this.undoData,
  });

  final String id;
  final Role role;

  /// Set on the request Undo makes under a reply whose round applied
  /// something, never on one the user typed: what each Apply of that round
  /// replaced and what changed since, as JSON (owner, 2026-11-20, UNDO-AI
  /// A2). The conversation shows it as a status line, not a bubble ([text]
  /// is empty); the helper is sent the instruction built from it
  /// ([WorkshopHelper.undoRequest]) on this turn and every later one, so
  /// Retry, a reopened session and an answer to its question keep it.
  final String? undoData;

  /// What the user sees.
  final String text;
  final String reasoning;

  /// Images and files the user attached, as in Chat: sent to the helper as
  /// parts of this message and kept with it.
  final List<String> imageFileIds;
  final List<DocAttachment> docFiles;
  final Map<int, Citation> citations;
  final List<Map<String, dynamic>> openAiMessages;

  /// A chat attached by "Improve from this chat": sent to the helper with
  /// this message, shown as one line, never as the full transcript.
  final String? attachedChat;

  /// What the message box called [attachedChat] (its time), so Undo can put
  /// the chat back there as it was.
  final String? attachedLabel;

  /// What [attachedChat]'s replies took in from outside it: every turn that
  /// sends it starts as Chat's would (REG-259).
  final ChatEvidenceOutside attachedOutside;
  final List<WorkshopToolLine> tools;

  /// The MCP calls this reply made (the tool-step card, persisted with it),
  /// and the one it is waiting on the user to allow (never persisted).
  final List<ToolStep> toolSteps;
  final PendingToolApproval? pendingApproval;
  final List<ProposalPart> proposals;

  /// The MCP servers this reply suggests adding (request 35): a card each,
  /// whose Set up opens the add-server page; nothing is added from here.
  final List<McpServerProposal> mcpProposals;
  final bool streaming;

  /// A reply cut off before it finished: stopped by the user, by the OS's
  /// background time running out or Buddy being ended, or by a stream that
  /// ended early (owner, 2026-11-11, AGT-33.8), as a Chat reply is. Saved
  /// with it; every save of a reply still arriving is saved as cut off, and
  /// its last save clears that when it finishes.
  final bool incomplete;
  final String? error;
  final int createdAt;

  /// `providerId/modelId` of the helper model that wrote a reply (saved with
  /// it); null for a request.
  final String? modelRef;

  /// The user hid this reply on this device (Report → Hide): the Workshop
  /// shows a line with Show instead, and later turns and Search leave it out.
  final bool hidden;

  /// Every version Retry made of this reply, the shown one ([selectedVersion])
  /// as it was when another was shown; empty while it has only one. The
  /// fields above are always the shown version's.
  final List<WorkshopReplyVersion> versions;
  final int selectedVersion;

  /// Automatic title written by this round, for Undo after a restart.
  final String? generatedTitle;

  /// Whether Retry gave this reply more than one version: it shows the
  /// ‹ 1/2 › switcher.
  bool get hasVersions => versions.length > 1;

  /// The version shown, as it is now.
  WorkshopReplyVersion get shown => WorkshopReplyVersion(
    text: text,
    reasoning: reasoning,
    tools: tools,
    toolSteps: toolSteps,
    proposals: proposals,
    mcpProposals: mcpProposals,
    citations: citations,
    openAiMessages: openAiMessages,
    incomplete: incomplete,
    error: error,
    modelRef: modelRef,
  );

  /// Every version, the shown one as it is now.
  List<WorkshopReplyVersion> get allVersions => versions.isEmpty
      ? [shown]
      : [
          for (final (i, v) in versions.indexed)
            i == selectedVersion ? shown : v,
        ];

  /// This reply with [change] made to every proposal of every version, the
  /// shown one's and those of versions not shown: an Apply that ends after
  /// the user switched versions (or Retried) is recorded in the version it
  /// was made in (REG-267 line 20).
  WorkshopMessage withEveryProposal(
    ProposalPart Function(ProposalPart) change,
  ) => copyWith(
    proposals: [for (final p in proposals) change(p)],
    versions: [
      for (final v in versions)
        v._withProposals([for (final p in v.proposals) change(p)]),
    ],
  );

  /// This reply showing version [index] of [all], every version of it.
  WorkshopMessage showing(
    List<WorkshopReplyVersion> all,
    int index, {
    bool streaming = false,
  }) {
    final v = all[index];
    return WorkshopMessage(
      id: id,
      role: role,
      text: v.text,
      reasoning: v.reasoning,
      tools: v.tools,
      toolSteps: v.toolSteps,
      proposals: v.proposals,
      mcpProposals: v.mcpProposals,
      citations: v.citations,
      openAiMessages: v.openAiMessages,
      incomplete: v.incomplete,
      error: v.error,
      modelRef: v.modelRef,
      streaming: streaming,
      createdAt: createdAt,
      hidden: hidden,
      versions: all.length > 1 ? List.unmodifiable(all) : const [],
      selectedVersion: all.length > 1 ? index : 0,
      generatedTitle: generatedTitle,
    );
  }

  WorkshopMessage copyWith({
    String? text,
    String? reasoning,
    List<WorkshopToolLine>? tools,
    List<ToolStep>? toolSteps,
    Object? pendingApproval = _unchanged,
    Map<int, Citation>? citations,
    List<Map<String, dynamic>>? openAiMessages,
    List<ProposalPart>? proposals,
    List<McpServerProposal>? mcpProposals,
    bool? streaming,
    bool? incomplete,
    String? error,
    bool? hidden,
    List<WorkshopReplyVersion>? versions,
    int? selectedVersion,
    String? generatedTitle,
  }) => WorkshopMessage(
    id: id,
    role: role,
    text: text ?? this.text,
    reasoning: reasoning ?? this.reasoning,
    attachedChat: attachedChat,
    attachedLabel: attachedLabel,
    attachedOutside: attachedOutside,
    tools: tools ?? this.tools,
    toolSteps: toolSteps ?? this.toolSteps,
    pendingApproval: identical(pendingApproval, _unchanged)
        ? this.pendingApproval
        : pendingApproval as PendingToolApproval?,
    citations: citations ?? this.citations,
    openAiMessages: openAiMessages ?? this.openAiMessages,
    proposals: proposals ?? this.proposals,
    mcpProposals: mcpProposals ?? this.mcpProposals,
    streaming: streaming ?? this.streaming,
    incomplete: incomplete ?? this.incomplete,
    error: error ?? this.error,
    createdAt: createdAt,
    imageFileIds: imageFileIds,
    docFiles: docFiles,
    modelRef: modelRef,
    hidden: hidden ?? this.hidden,
    versions: versions ?? this.versions,
    selectedVersion: selectedVersion ?? this.selectedVersion,
    generatedTitle: generatedTitle ?? this.generatedTitle,
    undoData: undoData,
  );
}

/// [WorkshopMessage.copyWith]'s "leave as is" for a nullable field.
const Object _unchanged = Object();

/// The Workshop's model options, shown in its top bar like Chat's.
///
/// Two of Chat's options are fixed here: the conversation is always kept (the
/// helper edits across many turns) and the agent is always the built-in
/// helper. The rest are the user's, remembered for the Workshop apart from
/// Chat's. A null value means "model default": nothing is sent.
class WorkshopOptions {
  const WorkshopOptions({
    this.temperature,
    this.reasoningEffort,
    this.webEnabled = false,
    this.mcpServerIds = const {},
  });

  final double? temperature;
  final ReasoningEffort? reasoningEffort;
  final bool webEnabled;

  /// The MCP servers the helper may use (the Tools sheet), as in Chat.
  final Set<String> mcpServerIds;

  WorkshopOptions copyWith({
    double? temperature,
    bool clearTemperature = false,
    ReasoningEffort? reasoningEffort,
    bool clearReasoningEffort = false,
    bool? webEnabled,
    Set<String>? mcpServerIds,
  }) => WorkshopOptions(
    temperature: clearTemperature ? null : (temperature ?? this.temperature),
    reasoningEffort: clearReasoningEffort
        ? null
        : (reasoningEffort ?? this.reasoningEffort),
    webEnabled: webEnabled ?? this.webEnabled,
    mcpServerIds: mcpServerIds ?? this.mcpServerIds,
  );
}

class WorkshopState {
  const WorkshopState({
    this.sessionId,
    this.messages = const [],
    this.modelRef,
    this.target,
    this.draftAgent,
    this.draftNewSkills = const {},
    this.draftSkill,
    this.attachedChat,
    this.attachedOutside = ChatEvidenceOutside.none,
    this.attachedLabel,
    this.sending = false,
    this.applyError,
    this.options = const WorkshopOptions(),
    this.skills = SkillChoice.none,
  });

  /// The skills on for the helper in this conversation (the Skills sheet),
  /// and which came from the target agent. Saved with the session.
  final SkillChoice skills;

  /// The model options for the helper's turns (the top bar).
  final WorkshopOptions options;

  /// Null until the first message saves the session.
  final String? sessionId;
  final List<WorkshopMessage> messages;
  final String? modelRef;
  final WorkshopTarget? target;

  /// Unsaved editor values the session was opened with ("Edit with AI").
  final Agent? draftAgent;

  /// [draftAgent]'s skills not saved yet (a proposal's new skills opened in
  /// the editor), by their temporary ids: the helper gets them whole.
  final Map<String, Skill> draftNewSkills;
  final Skill? draftSkill;

  /// A chat waiting to be sent with the next message.
  final String? attachedChat;
  final ChatEvidenceOutside attachedOutside;
  final String? attachedLabel;
  final bool sending;
  final List<CheckIssue>? applyError;

  /// The latest proposal still open, if any.
  ProposalPart? get openProposal => _latestOpenProposal(messages);

  /// The reply the conversation ends with, the one Retry and Undo act on;
  /// null while it ends with a request (owner, 2026-11-15).
  WorkshopMessage? get lastReply =>
      messages.lastOrNull?.role == Role.assistant ? messages.last : null;

  /// Undo's request the conversation ends with, nothing answering it: left
  /// so by Buddy ending before the reply's first save, or by a Stop while
  /// it was saved. Retry sends it again and Cancel takes it away (owner,
  /// 2026-11-24, REG-309 line 8).
  WorkshopMessage? get unansweredUndo => switch (messages.lastOrNull) {
    final m? when !sending && m.role == Role.user && m.undoData != null => m,
    _ => null,
  };

  /// Whether reply [m]'s version is locked: a request was sent after it, so
  /// its switcher is greyed and the version shown stays; the others are kept.
  bool locks(WorkshopMessage m) => messages
      .skip(messages.indexWhere((x) => x.id == m.id) + 1)
      .any((x) => x.role == Role.user);

  WorkshopState copyWith({
    String? sessionId,
    List<WorkshopMessage>? messages,
    String? modelRef,
    WorkshopTarget? target,
    bool clearTarget = false,
    String? attachedChat,
    ChatEvidenceOutside? attachedOutside,
    String? attachedLabel,
    bool clearAttached = false,
    bool? sending,
    List<CheckIssue>? applyError,
    bool clearApplyError = false,
    WorkshopOptions? options,
    bool clearDrafts = false,
    SkillChoice? skills,
  }) => WorkshopState(
    options: options ?? this.options,
    skills: skills ?? this.skills,
    sessionId: sessionId ?? this.sessionId,
    messages: messages ?? this.messages,
    modelRef: modelRef ?? this.modelRef,
    target: clearTarget ? null : (target ?? this.target),
    draftAgent: clearDrafts ? null : draftAgent,
    draftNewSkills: clearDrafts ? const {} : draftNewSkills,
    draftSkill: clearDrafts ? null : draftSkill,
    attachedChat: clearAttached ? null : (attachedChat ?? this.attachedChat),
    attachedOutside: clearAttached
        ? ChatEvidenceOutside.none
        : (attachedOutside ?? this.attachedOutside),
    attachedLabel: clearAttached ? null : (attachedLabel ?? this.attachedLabel),
    sending: sending ?? this.sending,
    applyError: clearApplyError ? null : (applyError ?? this.applyError),
  );
}

/// The proposal Changes shows: of the latest reply with one still open,
/// a Turn on filed last beside the helper's (owner, 2026-11-18, REG-276.1
/// A), else the first the helper made of those still open, the next once
/// that is applied or discarded (owner, 2026-11-20, UNDO-AI.3 A).
ProposalPart? _latestOpenProposal(List<WorkshopMessage> messages) {
  for (final m in messages.reversed) {
    final open = [
      for (final p in m.proposals)
        if (p.state == ProposalState.open) p,
    ];
    if (open.isEmpty) continue;
    return WorkshopController.isTurnOn(open.last) ? open.last : open.first;
  }
  return null;
}

/// The parts of a proposal the user can tick (design §7.2).
abstract final class ProposalSection {
  static const identity = 'identity';
  static const instructions = 'instructions';
  static const settings = 'settings';

  /// An entry of the proposal's skill list, by index.
  static String skill(int i) => 'skill:$i';

  /// A skill the proposal removes from the agent, by id.
  static String removal(String id) => 'remove:$id';

  /// One of the user's MCP servers the proposal turns on or off for the
  /// agent, by id (requests 32, 35).
  static String server(String id) => 'server:$id';

  /// A proposal's deletion of its agent or skill, its only section (owner,
  /// 2026-11-20, UNDO-AI.2 A).
  static const deletion = 'delete';
}

/// The MCP servers proposal [document] turns on or off, server id → on: its
/// agent's `mcpServers`, kept apart from its settings (requests 32, 35).
Map<String, bool> proposedServers(Map<String, Object?> document) {
  final m = (document['agent'] as Map?)?['mcpServers'];
  return {
    if (m is Map)
      for (final e in m.entries)
        if (e.key is String && e.value is bool)
          e.key as String: e.value as bool,
  };
}

/// Agent [settings] with each of [servers] set as its `mcp:<id>` tool.
Object? _withServers(Object? settings, Map<String, bool> servers) {
  if (servers.isEmpty || (settings != null && settings is! Map)) {
    return settings;
  }
  final out = settings == null
      ? <String, Object?>{}
      : Map<String, Object?>.of((settings as Map).cast<String, Object?>());
  final tools = out['tools'];
  out['tools'] = <String, Object?>{
    if (tools is Map) ...tools.cast<String, Object?>(),
    if (tools is List)
      for (final id in tools) '$id': true,
    for (final e in servers.entries) AgentToolIds.mcp(e.key): e.value,
  };
  return out;
}

/// Drives one Workshop session: the built-in helper with its always-on
/// `workshop` tools, the session saved in the chat tables, and the
/// proposals it makes (design §7).
class WorkshopController extends Notifier<WorkshopState> {
  SessionRepo get _sessions => ref.read(sessionRepoProvider);
  AgentLoader get _loader => ref.read(agentLoaderProvider);
  AppLocalizations get _l10n => ref.read(appLocalizationsProvider);

  final _operations = KeyedOperationOwner<String, LlmCancelToken>(
    cancel: (t) => t.cancel(),
  );

  /// Sends until their request is accepted, registered so no backup starts
  /// mid-write; an accepted reply registers on its own ([_WorkshopReply]).
  final _activity = ActivityOwner(Activity.workshop);
  BuddyAgentsServer? _server;

  /// The replies of this session shown here, which follow what the user does
  /// to them on this screen. [_reply] is the one still arriving, which Stop
  /// stops; one stopped before it may still be saving or naming the session.
  final _shown = <_WorkshopReply>{};
  _WorkshopReply? _reply;
  _WorkshopReplies get _replies => ref.read(_workshopRepliesProvider);
  final _checkedSections = <String, Set<String>>{};
  final _seenConflicts = <String, Set<String>>{};
  Map<String, Object?>? _draftBaseSnapshot;
  String? _draftBaseVersion;

  void _resetReads() {
    unawaited(_server?.close());
    _server = null;
    _draftBaseSnapshot = null;
    _draftBaseVersion = null;
  }

  @override
  WorkshopState build() {
    _session = _operations.begin('session');
    final removals = ref.read(workshopSessionRemovalsProvider.notifier);
    removals.owners[this] = _detachForRemoval;
    ref.onDispose(() => removals.owners.remove(this));
    // Told when a deletion shown here is taken back from elsewhere.
    final replies = _replies;
    replies._screens.add(this);
    ref.onDispose(() => replies._screens.remove(this));
    ref.onDispose(() {
      _operations.cancelAll();
      // A reply still on its way goes on in its session (design §7.3).
      _letGoOfReplies();
      unawaited(_server?.close());
      _activity.releaseAll();
    });
    // A shown reply follows every change made to it here, so what it saves
    // after this screen closes keeps a Hide or a proposal's ticks.
    listenSelf((_, next) {
      for (final reply in _shown) {
        reply._follow(next.messages);
      }
    });
    unawaited(_loadOptions());
    // An Apply, the editor or another screen changing the target agent's
    // skills: the conversation's skills follow, as Chat's do (§4.1). Not
    // after a restore wrote the data: these skills are from before it, and
    // the restart loads the restored ones.
    ref.listen(agentLibraryProvider, (_, _) {
      if (!_settings.restored) _followSkillsAgent();
    });
    return const WorkshopState();
  }

  /// This screen stops showing its replies; they go on without it.
  void _letGoOfReplies() {
    for (final reply in _shown) {
      if (identical(reply._host, this)) reply._host = null;
    }
    _shown.clear();
    _reply = null;
  }

  // The Workshop's options are remembered apart from Chat's: a creative
  // temperature for chatting is not what writing an agent document wants.
  static const _kTemp = 'workshop.temperature';
  static const _kEffort = 'workshop.reasoningEffort';
  static const _kWeb = 'workshop.webEnabled';
  static const _kMcpServers = 'workshop.mcpServers';

  SettingsRepo get _settings => ref.read(settingsRepoProvider);

  /// Options the user changed before the stored ones finished loading. The
  /// load must not overwrite them with older values.
  final _touched = <String>{};

  Future<void> _loadOptions() async {
    final settings = _settings;
    try {
      final temp = await settings.getDouble(_kTemp);
      final effortName = await settings.getString(_kEffort);
      final web =
          await settings.getBool(_kWeb) ??
          ((await settings.getBool('workshop.webSearch') ?? false) ||
              (await settings.getBool('workshop.webFetch') ?? false));
      final mcpServers = mcpServerIdsFromJson(
        await settings.getString(_kMcpServers),
      );
      if (!ref.mounted) return;
      final o = state.options;
      state = state.copyWith(
        options: WorkshopOptions(
          temperature: _touched.contains(_kTemp) ? o.temperature : temp,
          reasoningEffort: _touched.contains(_kEffort)
              ? o.reasoningEffort
              : ReasoningEffort.values
                    .where((e) => e.name == effortName)
                    .firstOrNull,
          webEnabled: _touched.contains(_kWeb) ? o.webEnabled : web,
          mcpServerIds: _touched.contains(_kMcpServers)
              ? o.mcpServerIds
              : mcpServers,
        ),
      );
    } catch (error, stack) {
      AppLog.error('workshop', 'options load failed', error, stack);
    }
  }

  void setTemperature(double? value) {
    _touched.add(_kTemp);
    state = state.copyWith(
      options: value == null
          ? state.options.copyWith(clearTemperature: true)
          : state.options.copyWith(temperature: value),
    );
    unawaited(
      value == null
          ? _settings.remove(_kTemp)
          : _settings.setDouble(_kTemp, value),
    );
  }

  void setReasoningEffort(ReasoningEffort? value) {
    _touched.add(_kEffort);
    state = state.copyWith(
      options: value == null
          ? state.options.copyWith(clearReasoningEffort: true)
          : state.options.copyWith(reasoningEffort: value),
    );
    unawaited(
      value == null
          ? _settings.remove(_kEffort)
          : _settings.setString(_kEffort, value.name),
    );
  }

  void setWebEnabled(bool value) {
    _touched.add(_kWeb);
    state = state.copyWith(options: state.options.copyWith(webEnabled: value));
    unawaited(_settings.setBool(_kWeb, value));
  }

  /// Turns MCP server [serverId] on or off for the helper (the Tools sheet),
  /// remembered for the Workshop apart from Chat's.
  void setMcpServer(String serverId, bool on) {
    _touched.add(_kMcpServers);
    final next = {...state.options.mcpServerIds};
    on ? next.add(serverId) : next.remove(serverId);
    state = state.copyWith(options: state.options.copyWith(mcpServerIds: next));
    unawaited(_settings.setString(_kMcpServers, mcpServerIdsToJson(next)));
  }

  /// The agent whose skills the Skills sheet lists first and turns on: the
  /// saved agent the session works on, else an unsaved editor draft.
  Agent? get skillsAgent => _skillsAgentOf(state.target, state.draftAgent);

  Agent? _skillsAgentOf(WorkshopTarget? target, Agent? draft) {
    final lib = ref.read(agentLibraryProvider);
    return lib.agent(target?.type == 'agent' ? target!.id : null) ??
        lib.agent(draft?.id) ??
        draft;
  }

  /// The target agent whose delete's Undo window is open, and the skills
  /// choice the session had before it: shown and sent with the agent's
  /// skills off but not saved so, so Undo brings back exactly that choice.
  String? _goneAgentId;
  SkillChoice? _goneSkills;

  /// The conversation's skills follow its agent's edits since they last did,
  /// and are saved when that changes them. When the agent it works on is
  /// deleted, the skills that came from it turn off, as in Chat; the user's
  /// own stay on. While the delete can still be undone the off choice is not
  /// saved, and Undo restores the choice as it was; once the delete is final
  /// it is saved (owner, 2026-11-15, UNC-286).
  void _followSkillsAgent() {
    final target = state.target;
    if (target?.type == 'agent' && ref.read(agentRegistryProvider).hasValue) {
      final id = target!.id;
      final agent = ref.read(agentLibraryProvider).agent(id);
      if (agent == null) {
        final off = state.skills.withoutAgent();
        if (ref.read(agentRegistryProvider.notifier).isPendingAgent(id)) {
          if (_goneAgentId != id) {
            _goneAgentId = id;
            _goneSkills = state.skills;
          }
          if (off != state.skills) state = state.copyWith(skills: off);
          return;
        }
        final wasPending = _goneAgentId == id;
        _goneAgentId = null;
        _goneSkills = null;
        if (off == state.skills && !wasPending) return;
        state = state.copyWith(skills: off);
        _saveSkills();
        return;
      }
      if (_goneAgentId == id) {
        final before = _goneSkills!;
        _goneAgentId = null;
        _goneSkills = null;
        state = state.copyWith(skills: before.followAgent(agent.skillIds));
        _saveSkills();
        return;
      }
    }
    final agent = skillsAgent;
    if (agent == null) return;
    _setSkills(state.skills.followAgent(agent.skillIds));
  }

  void _setSkills(SkillChoice next) {
    if (next == state.skills) return;
    state = state.copyWith(skills: next);
    _saveSkills();
  }

  /// The helper's own instructions, which lead every turn before the skills:
  /// the same in every app language.
  String get helperInstructions => WorkshopHelper.instructions();

  /// Turns skill [skillId] on or off for the helper in this conversation.
  void setSkill(String skillId, bool on) {
    state = state.copyWith(skills: state.skills.toggled(skillId, on));
    _saveSkills();
  }

  /// Reset to agent: turns the target agent's skills back on.
  void resetSkills() {
    final agent = skillsAgent;
    if (agent == null) return;
    state = state.copyWith(skills: state.skills.withAgent(agent.skillIds));
    _saveSkills();
  }

  void _saveSkills() {
    final id = state.sessionId;
    if (id != null) unawaited(_sessions.updateSkills(id, state.skills));
  }

  /// Models the helper can run on: chat models that can call tools.
  List<String> toolModelRefs() {
    final data = ref.read(providersControllerProvider).asData?.value;
    if (data == null) return const [];
    return [
      for (final m in data.models)
        if (m.caps.tools && isChatModel(m) && !m.isLocal)
          '${m.providerId}/${m.id}',
    ];
  }

  String? _defaultModel(String? preferred) {
    final ok = toolModelRefs();
    if (preferred != null && ok.contains(preferred)) return preferred;
    return ok.firstOrNull;
  }

  /// Starts a new, unsaved session, optionally on a target, with unsaved
  /// editor values, or with a chat attached.
  void start({
    WorkshopTarget? target,
    Agent? draftAgent,
    Map<String, Skill> draftNewSkills = const {},
    Skill? draftSkill,
    String? attachedChat,
    ChatEvidenceOutside attachedOutside = ChatEvidenceOutside.none,
    String? attachedLabel,
    String? preferredModel,
  }) {
    _operations.cancelAll();
    _session = _operations.begin('session');
    _letGoOfReplies();
    _resetReads();
    _goneAgentId = null;
    _goneSkills = null;
    final lib = ref.read(agentLibraryProvider);
    final savedAgent = lib.agent(draftAgent?.id);
    final savedSkill = lib.skill(draftSkill?.id);
    if (savedAgent != null) {
      // The helper never sees tool servers; mergedDocument keeps them.
      _draftBaseSnapshot = AgentSchema.withoutToolServers(
        AgentSchema.emitAgent(
          savedAgent,
          skills: lib.skillsById,
          includeModel: false,
        ),
      );
      _draftBaseVersion = BuddyAgentsServer.versionOf(savedAgent.updatedAt);
    } else if (savedSkill != null) {
      _draftBaseSnapshot = AgentSchema.emitSkill(savedSkill);
      _draftBaseVersion = BuddyAgentsServer.versionOf(savedSkill.updatedAt);
    }
    state = WorkshopState(
      target: target,
      draftAgent: draftAgent,
      draftNewSkills: draftNewSkills,
      draftSkill: draftSkill,
      attachedChat: attachedChat,
      attachedOutside: attachedOutside,
      attachedLabel: attachedLabel,
      modelRef: _defaultModel(preferredModel),
      options: state.options,
      // No preset unless the target agent has skills: then it starts from
      // them (design §7.2).
      skills: SkillChoice.none.withAgent(
        _skillsAgentOf(target, draftAgent)?.skillIds ?? const [],
      ),
    );
  }

  /// Reopens a saved session: conversation, target, model and proposals.
  Future<void> open(String sessionId) async {
    _operations.cancelAll();
    final turn = _session = _operations.begin('session');
    _letGoOfReplies();
    _resetReads();
    _goneAgentId = null;
    _goneSkills = null;
    try {
      // An Apply in this session may still be saving, possibly one started on
      // a screen that has since closed: wait for it, so the reads below see the
      // proposal applied instead of offering it for a second Apply. Saves
      // already queued for it, by a reply or a closed screen, land first too.
      await ref.read(_pendingAppliesProvider).settled(sessionId);
      if (!_owns(turn)) return;
      await _replies.settled(sessionId);
      if (!_owns(turn)) return;
      final row = await _sessions.sessionById(sessionId);
      if (row == null || !_owns(turn)) return;
      final stored = await _sessions.messagesFor(sessionId);
      if (!_owns(turn)) return;
      final messages = [
        for (final s in stored)
          if (s.message.role == Role.user || s.message.role == Role.assistant)
            _shownStored(s),
      ];
      // A reply still on its way in this session, sent from a screen since
      // closed or before New session, shows as it arrives, as in Chat.
      final running = _replies.runningIn(sessionId);
      // A saved model that is gone or lost tool support is NOT replaced
      // silently: the screen asks the user to pick another (design §7.8).
      final saved = row.defaultModelRef;
      final target =
          running.map((r) => r._target).nonNulls.lastOrNull ??
          WorkshopTarget.decode(row.target);
      state = WorkshopState(
        sessionId: sessionId,
        messages: _WorkshopReply._shownWith(messages, running),
        modelRef: saved != null && toolModelRefs().contains(saved)
            ? saved
            : null,
        target: target,
        sending: running.any((r) => r._replying),
        options: state.options,
        // As it was left; a session saved before the choice existed starts
        // from its target agent's skills.
        skills:
            row.skills ??
            SkillChoice.none.withAgent(
              _skillsAgentOf(target, null)?.skillIds ?? const [],
            ),
      );
      // Edits to the target agent's skills made while it was closed apply.
      if (row.skills != null) _followSkillsAgent();
      for (final reply in running) {
        reply._attach(this);
        reply._follow(state.messages);
      }
    } catch (error, stack) {
      if (_owns(turn)) {
        final notice = describeErrorNotice(
          _l10n,
          error,
          context: ErrorContext.session,
        );
        Report.error(
          ref,
          'workshop',
          notice.message,
          summary: notice.summary,
          error: error,
          stack: stack,
        );
      }
    }
  }

  // Only saved history accepts the explicit /1 decoder. New helper documents
  // are checked against /2 and cannot reintroduce separate skill fields.
  static ProposalPart _storedProposal(ProposalPart p) {
    final document = AgentSchema.upgradeLegacy(p.document);
    final base = p.baseSnapshot == null
        ? null
        : AgentSchema.upgradeLegacy(p.baseSnapshot!);
    if (identical(document, p.document) && identical(base, p.baseSnapshot)) {
      return p;
    }
    return ProposalPart(
      id: p.id,
      document: document,
      summary: p.summary,
      state: p.state,
      baseVersion: p.baseVersion,
      baseSnapshot: base,
      rejectedSections: p.rejectedSections,
      applied: p.applied,
      supersedes: p.supersedes,
    );
  }

  void setModel(String modelRef) {
    state = state.copyWith(modelRef: modelRef);
    final id = state.sessionId;
    if (id != null) unawaited(_sessions.updateDefaultModel(id, modelRef));
  }

  /// Hides the reply [messageId] on this device (Report → Hide) or shows it
  /// again. It stays saved; while hidden, the Workshop shows a line with Show
  /// in its place, and later turns and Search leave it out.
  Future<void> setHidden(String messageId, bool hidden) async {
    _updateReply(messageId, (m) => m.copyWith(hidden: hidden));
    final id = state.sessionId;
    if (id == null) return;
    final sessions = _sessions;
    // After the reply's own save, so the flag lands on its row.
    await _replies.write(
      id,
      () => sessions.setMessageHidden(messageId, hidden),
    );
  }

  /// Attaches a chat or Draw session for the next message, in place of any
  /// attached one, as Improve from this chat does (design §7.3). [label] is
  /// its [AttachedLabel.encoded], shown in the app's language; null for a
  /// chat attached before its name was kept with it.
  void attachChat(
    String transcript,
    String? label, {
    ChatEvidenceOutside outside = ChatEvidenceOutside.none,
  }) => state = state
      .copyWith(clearAttached: true)
      .copyWith(
        attachedChat: transcript,
        attachedOutside: outside,
        attachedLabel: label,
      );

  void detachChat() => state = state.copyWith(clearAttached: true);

  void stop() {
    // A send whose request isn't accepted yet, and the reply arriving.
    _operations.cancel('reply');
    final reply = _reply;
    _reply = null;
    reply?.stop();
    state = state.copyWith(sending: false);
  }

  /// A session deleted while shown leaves a new, unsaved session in its
  /// place, on the same model, as New session does (AGT-46). Returns what
  /// Undo runs: it shows the session again while nothing was done in its
  /// replacement, as Chat's History does (XC-61 line 8).
  Future<void Function()?> _detachForRemoval(String id) async {
    if (state.sessionId != id) return null;
    stop();
    final messages = [...state.messages];
    final model = state.modelRef;
    final replies = _replies;
    start(preferredModel: model);
    final replacement = _session;
    await ref.read(_pendingAppliesProvider).settled(id);
    // Everything shown is kept for Undo, after the saves already queued.
    for (final message in messages) {
      unawaited(replies.save(id, message, modelRef: model, force: true));
    }
    await replies.settled(id);
    return () {
      if (!_owns(replacement)) return;
      final now = state;
      if (now.sessionId == null && now.messages.isEmpty && !now.sending) {
        unawaited(open(id));
      }
    };
  }

  static const _attachMarker = '\u0000buddy-attached-chat\n';
  static const _titleMarker = '\u0000\u0003';

  /// Marks a stored request's [WorkshopMessage.attachedOutside] (not
  /// [ChatEvidenceOutside.none]), as a part of its own: the marker, then a
  /// letter (s: a search or a source, m: MCP output). Only control
  /// characters and one letter, so History's search never matches it.
  static const _outsideMarker = '\u0000\u0001';

  static String _outsidePart(ChatEvidenceOutside outside) =>
      '$_outsideMarker${switch (outside) {
        ChatEvidenceOutside.none => '',
        ChatEvidenceOutside.outsideTools => 's',
        ChatEvidenceOutside.toolOutput => 'm',
      }}';

  static ChatEvidenceOutside _storedOutside(List<ContentPart> parts) {
    for (final p in parts) {
      if (p is TextPart && p.text.startsWith(_outsideMarker)) {
        return p.text == _outsidePart(ChatEvidenceOutside.outsideTools)
            ? ChatEvidenceOutside.outsideTools
            // MCP output, or a mark this build doesn't know: the strictest.
            : ChatEvidenceOutside.toolOutput;
      }
    }
    return ChatEvidenceOutside.none;
  }

  /// Marks a stored request's [WorkshopMessage.attachedLabel], as a part of
  /// its own: the marker, then the label ([AttachedLabel.encoded]; a request
  /// saved before 2026-11-16 has the chat's time alone, which
  /// [AttachedLabel.decode] reads as one). Every hidden part starts with NUL,
  /// which History's search leaves out (AGT-43.1).
  static const _labelMarker = '\u0000\u0002';

  /// The helper's system message: its fixed instructions plus what it is
  /// working on right now, read fresh from the registry every turn, with
  /// [messages], the conversation before the turn. Documents in it name
  /// their format as the helper writes it ([AgentSchema.forModel]): nothing
  /// sent to a model names the app (owner, 2026-11-26).
  String _system(List<WorkshopMessage> messages) {
    final lib = ref.read(agentLibraryProvider);
    // The helper's instructions stay first and unchanged; the skills on for
    // this conversation follow them under "# Skills", each once (§7.2).
    final helper = helperInstructions;
    final buf = StringBuffer(helper);
    final skills = AgentComposer.compose(
      '',
      state.skills.ordered(lib.skills, skillsAgent?.skillIds ?? const []),
    );
    // Ends where the helper's instructions ended, so the sections after keep
    // their spacing.
    if (skills.isNotEmpty) {
      buf
        ..write(helper.endsWith('\n') ? '\n' : '\n\n')
        ..write(skills);
    }
    // A hidden reply's proposal stays in Changes, but neither it nor the
    // values rejected from it steer the helper until Show (Report → Hide).
    final shown = [
      for (final message in messages)
        if (!message.hidden) message,
    ];
    final choices = [
      for (final message in shown)
        for (final proposal in message.proposals)
          if ((proposal.rejectedSections.isNotEmpty ||
                  proposal.state == ProposalState.discarded) &&
              hasDocument(proposal))
            _rejectedChoice(proposal),
    ];
    if (choices.isNotEmpty) {
      buf
        ..writeln('\n# User proposal choices')
        ..writeln(
          'These are the user\'s rejected sections, not locks. Use them to '
          'guide your next proposal; every fresh proposal is reviewed normally.',
        )
        ..writeln(jsonEncode(choices));
    }
    final t = state.target;
    final draftAgent = state.draftAgent;
    final draftSkill = state.draftSkill;
    buf.writeln('\n\n# Working on');
    final proposal = _latestOpenProposal(shown);
    if (proposal != null && hasDocument(proposal)) {
      buf.writeln(
        'The following contains only your latest unapplied proposal\'s own keys. '
        'Build on these changes, not on an old full saved document. '
        'Omitted fields stay as they are now. '
        'For existing items use baseVersion ${proposal.baseVersion}; if stale, read again.',
      );
      buf.writeln(AgentSchema.encodeForModel(_keptContext(proposal)));
      return buf.toString();
    }
    if (_draftBaseVersion != null) {
      buf.writeln(
        'The saved base for this editor draft has version $_draftBaseVersion. '
        'Use it as baseVersion; read again only if stale.',
      );
    }
    if (draftAgent != null) {
      buf
        ..writeln(
          'The agent below as it is in the editor right now (it may have '
          'unsaved changes). Edit this version.',
        )
        ..writeln(
          AgentSchema.encodeForModel(
            AgentSchema.withoutToolServers(
              AgentSchema.emitAgent(
                draftAgent,
                // Library skills by reference; the editor's unsaved ones
                // whole, since no skill has their temporary ids.
                skills: state.draftNewSkills,
                inlineSkills: true,
                includeModel: false,
                includeId: lib.agent(draftAgent.id) != null,
              ),
            ),
          ),
        );
    } else if (draftSkill != null) {
      buf
        ..writeln('The skill below as it is in the editor right now:')
        ..writeln(
          AgentSchema.encodeForModel(
            AgentSchema.emitSkill(
              draftSkill,
              includeId: lib.skill(draftSkill.id) != null,
            ),
          ),
        );
    } else if (t?.type == 'agent' && lib.agent(t!.id) != null) {
      buf.writeln(
        'The agent with id "${t.id}". Read it with agent_get before editing.',
      );
    } else if (t?.type == 'skill' && lib.skill(t!.id) != null) {
      buf.writeln(
        'The skill with id "${t.id}". Read it with skill_get before editing.',
      );
    } else {
      buf.writeln('Nothing yet: help the user create a new agent.');
    }
    return buf.toString();
  }

  /// Session identity stays separate from reply/title keys, so independent
  /// work and committed Apply saves keep their existing concurrency semantics.
  late OperationTicket _session;

  bool _owns(OperationTicket ticket) => ref.mounted && ticket.isCurrent;

  /// Sends a message to the helper, with any images and files attached.
  /// Once the message is accepted its reply belongs to the session: closing
  /// this screen or leaving the session leaves it running (design §7.3).
  Future<void> send(
    String text, {
    List<String> imageFileIds = const [],
    List<DocAttachment> docFiles = const [],
    void Function()? onAccepted,
    String? undoData,
  }) => _activity.run(
    () => _send(
      text,
      imageFileIds: imageFileIds,
      docFiles: docFiles,
      onAccepted: onAccepted,
      undoData: undoData,
    ),
  );

  Future<void> _send(
    String text, {
    required List<String> imageFileIds,
    required List<DocAttachment> docFiles,
    void Function()? onAccepted,
    String? undoData,
  }) async {
    final modelRef = state.modelRef;
    final trimmed = text.trim();
    // An attached chat or Draw session is something to send, as a file is
    // (owner, 2026-11-18, AGT-45.5 A).
    if ((trimmed.isEmpty &&
            imageFileIds.isEmpty &&
            docFiles.isEmpty &&
            state.attachedChat == null &&
            undoData == null) ||
        state.sending ||
        modelRef == null) {
      return;
    }
    // Claim the turn BEFORE the first await, so a second send cannot start
    // while this one is still checking its attachments. Until the message
    // is accepted, Stop, leaving the session or closing the screen stops it.
    final turn = _session;
    final ticket = _operations.begin('reply');
    final cancel = LlmCancelToken();
    _operations.attach('reply', ticket, cancel);
    bool live() => _owns(turn) && ticket.isCurrent && !cancel.isCancelled;
    state = state.copyWith(sending: true);
    final store = ref.read(attachmentStoreProvider);
    final acquired = <String>[];
    Future<void> abandon() async {
      for (final id in acquired) {
        await store.decRef(id);
      }
      acquired.clear();
    }

    _WorkshopReply? reply;
    try {
      final caps = ref.read(modelForRefProvider(modelRef))?.caps;
      final video = caps?.video ?? false;
      for (final id in [...imageFileIds, ...docFiles.map((d) => d.fileId)]) {
        final metadata = await store.metadata(id);
        if (!live()) return;
        if (metadata == null ||
            !chatAttachmentAllowed(
              metadata.mime,
              metadata.bytes,
              video: video,
            )) {
          Report.info(
            'workshop',
            _l10n.chatAttachmentLimit,
            ref: ref,
            warning: true,
          );
          return;
        }
      }
      for (final id in [...imageFileIds, ...docFiles.map((d) => d.fileId)]) {
        await store.incRef(id);
        acquired.add(id);
        if (!live()) {
          await abandon();
          return;
        }
      }

      if (!live()) {
        await abandon();
        return;
      }
      onAccepted?.call();
      reply = _accept(
        trimmed,
        modelRef: modelRef,
        caps: caps,
        imageFileIds: imageFileIds,
        docFiles: docFiles,
        acquired: acquired,
        undoData: undoData,
      );
      await reply.saved;
    } catch (error, stack) {
      if (reply == null) await abandon();
      if (live()) {
        final notice = describeErrorNotice(
          _l10n,
          error,
          context: ErrorContext.session,
        );
        Report.error(
          ref,
          'workshop',
          notice.message,
          summary: notice.summary,
          error: error,
          stack: stack,
        );
      }
    } finally {
      if (reply == null && live()) state = state.copyWith(sending: false);
      _operations.release('reply', ticket);
    }
  }

  /// Hands an accepted request to its reply, which from here belongs to the
  /// session rather than to this screen, and shows it here.
  _WorkshopReply _accept(
    String text, {
    required String modelRef,
    required ModelCapabilities? caps,
    required List<String> imageFileIds,
    required List<DocAttachment> docFiles,
    required List<String> acquired,
    String? undoData,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    // Undo's request takes nothing from the box: its chat stays there.
    final undo = undoData != null;
    final user = WorkshopMessage(
      id: 'u$now',
      role: Role.user,
      text: text,
      attachedChat: undo ? null : state.attachedChat,
      attachedLabel: undo || state.attachedChat == null
          ? null
          : state.attachedLabel,
      attachedOutside: undo ? ChatEvidenceOutside.none : state.attachedOutside,
      createdAt: now,
      undoData: undoData,
      imageFileIds: imageFileIds,
      docFiles: docFiles,
    );
    final sessionId =
        state.sessionId ?? 'w${DateTime.now().microsecondsSinceEpoch}';
    // Undo resets an automatically named empty session to the initial empty
    // title. The next first request names it; a user's rename still wins.
    if (state.sessionId != null &&
        !state.messages.any((m) => m.role == Role.user)) {
      final sessions = _sessions;
      final title = _provisionalTitle(user);
      unawaited(
        _replies.write(
          sessionId,
          () => sessions.replaceTitle(sessionId, from: '', to: title),
        ),
      );
    }
    return _startReply(
      sessionId: sessionId,
      newSession: state.sessionId != null
          ? null
          : SessionRow(
              id: sessionId,
              // Provisional: replaced by a generated title after the first
              // reply.
              title: _provisionalTitle(user),
              defaultModelRef: modelRef,
              createdAt: now,
              updatedAt: now,
              kind: SessionKind.workshop,
              target: state.target?.encode(),
              skills: state.skills,
            ),
      user: user,
      reply: WorkshopMessage(
        id: 'a${now + 1}',
        role: Role.assistant,
        text: '',
        streaming: true,
        createdAt: now + 1,
        modelRef: modelRef,
      ),
      earlier: state.messages,
      modelRef: modelRef,
      caps: caps,
      acquired: acquired,
    );
  }

  /// Starts [reply] to [user], with [earlier], the conversation before
  /// [user], as the helper's context.
  _WorkshopReply _startReply({
    required String sessionId,
    required WorkshopMessage user,
    required WorkshopMessage reply,
    required List<WorkshopMessage> earlier,
    required String modelRef,
    required ModelCapabilities? caps,
    required List<String> acquired,
    SessionRow? newSession,
    bool retry = false,
    String? note,
  }) {
    final replies = _replies;
    // The helper's reads are remembered across this session's turns, and a
    // reply still running after this screen closes keeps its tools.
    final tools = _server ??= BuddyAgentsServer(
      library: replies.library,
      onPropose: _WorkshopReply.propose,
      onProposeServer: _WorkshopReply.proposeServer,
      // Through the replies' ref, as the library is: a reply still running
      // after this screen closed keeps reading them.
      servers: replies.servers,
      builtInSkill: WorkshopHelperSkills.byId,
    );
    if (_draftBaseSnapshot != null && _draftBaseVersion != null) {
      tools.rememberRead(_draftBaseSnapshot!, _draftBaseVersion!);
    }
    for (final message in earlier) {
      for (final p in message.proposals) {
        if (p.state == ProposalState.open &&
            p.baseSnapshot != null &&
            p.baseVersion != null) {
          tools.rememberRead(p.baseSnapshot!, p.baseVersion!);
        }
      }
    }
    final started = _WorkshopReply(
      replies,
      sessionId: sessionId,
      newSession: newSession,
      user: user,
      reply: reply,
      modelRef: modelRef,
      caps: caps,
      options: state.options,
      system: _system(earlier),
      earlier: earlier,
      tools: tools,
      acquired: acquired,
      retry: retry,
      note: note,
    );
    started._attach(this);
    started.start();
    return started;
  }

  /// Retry, on the last reply only (owner, 2026-11-15). A reply cut off
  /// (stopped, or it failed) before it made a proposal or an MCP call starts
  /// again in its place; any other gets a new version beside the ones it
  /// has, shown, with the ‹ 1/2 › switcher, so a call the server may already
  /// have carried out keeps its row (owner, 2026-11-16, REG-267 line 8).
  /// When the proposal it shows no longer applies (Apply refused it, or its
  /// target was deleted), the helper is also told why, with the request, as
  /// nothing the conversation shows or keeps.
  /// Completes once the new attempt has ended and been saved.
  Future<void> retry() {
    final modelRef = state.modelRef;
    final sessionId = state.sessionId;
    final last = state.lastReply;
    final at = state.messages.length - 1;
    final u = state.messages.lastIndexWhere((m) => m.role == Role.user);
    if (state.sending ||
        modelRef == null ||
        sessionId == null ||
        last == null ||
        last.streaming ||
        u < 0) {
      return Future<void>.value();
    }
    final note = _retryNote(last);
    final restart =
        (last.incomplete || last.error != null) &&
        last.proposals.isEmpty &&
        last.toolSteps.isEmpty;
    final all = last.allVersions;
    final fresh = WorkshopReplyVersion(modelRef: modelRef);
    final reply = restart
        ? last.showing(
            [...all]..[last.selectedVersion] = fresh,
            last.selectedVersion,
            streaming: true,
          )
        : last.showing([...all, fresh], all.length, streaming: true);
    final messages = [...state.messages.take(at), reply];
    final restated = _restateSuperseded(messages, at);
    state = state.copyWith(
      messages: messages,
      sending: true,
      clearApplyError: true,
    );
    for (final m in restated) {
      unawaited(_replies.save(sessionId, m, modelRef: modelRef));
    }
    return _startReply(
      sessionId: sessionId,
      user: state.messages[u],
      reply: reply,
      earlier: state.messages.sublist(0, u),
      modelRef: modelRef,
      caps: ref.read(modelForRefProvider(modelRef))?.caps,
      acquired: <String>[],
      retry: true,
      note: note,
    ).saved;
  }

  /// Retry under Undo's request left without an answer
  /// ([WorkshopState.unansweredUndo]; owner, 2026-11-24, REG-309 line 8):
  /// the same request goes to the helper again, as it was sent, and its
  /// reply joins the conversation after it. Completes once the reply has
  /// ended and been saved.
  Future<void> retryUndoRequest() {
    final modelRef = state.modelRef;
    final sessionId = state.sessionId;
    final request = state.unansweredUndo;
    if (modelRef == null || sessionId == null || request == null) {
      return Future<void>.value();
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final reply = WorkshopMessage(
      id: 'a$now',
      role: Role.assistant,
      text: '',
      streaming: true,
      createdAt: now > request.createdAt ? now : request.createdAt + 1,
      modelRef: modelRef,
    );
    final earlier = state.messages.sublist(0, state.messages.length - 1);
    state = state.copyWith(
      messages: [...state.messages, reply],
      sending: true,
      clearApplyError: true,
    );
    return _startReply(
      sessionId: sessionId,
      user: request,
      reply: reply,
      earlier: earlier,
      modelRef: modelRef,
      caps: ref.read(modelForRefProvider(modelRef))?.caps,
      acquired: <String>[],
    ).saved;
  }

  /// Cancel under Undo's request left without an answer (owner, 2026-11-24,
  /// REG-309 line 8): the request leaves the conversation and the session,
  /// and nothing goes back in the box, as the user didn't type it; the
  /// reply above gets its Retry and Undo back. False when the conversation
  /// doesn't end with such a request.
  bool cancelUndoRequest() {
    final sessionId = state.sessionId;
    final request = state.unansweredUndo;
    if (sessionId == null || request == null) return false;
    state = state.copyWith(
      messages: [
        for (final m in state.messages)
          if (m.id != request.id) m,
      ],
      clearApplyError: true,
    );
    final sessions = _sessions;
    unawaited(
      _replies.write(sessionId, () => sessions.deleteMessages({request.id})),
    );
    return true;
  }

  /// What Retry tells the helper when [last] shows the open proposal and it
  /// no longer applies: one Apply refused, or its target was deleted
  /// (AGT-33.3), the reasons as they are (REG-32); null otherwise. A Turn on
  /// the app filed is named in English, by its servers' ids: its summary is
  /// in the app's language, which the helper is never told (owner,
  /// 2026-11-26, DATA-59 "Workshop helper language" A). Naming it so is the
  /// builder's form, kept by the owner (2026-11-27, CH-16 A).
  String? _retryNote(WorkshopMessage last) {
    final open = state.openProposal;
    if (open == null || !last.proposals.any((p) => p.id == open.id)) {
      return null;
    }
    final issues =
        state.applyError ??
        (targetDeleted(open) ? [_targetDeletedIssue(open)] : null);
    if (issues == null) return null;
    final summary = isTurnOn(open)
        ? WorkshopHelper.turnOnSummary([
            for (final e in proposedServers(open.document).entries)
              if (e.value) e.key,
          ])
        : open.summary;
    return WorkshopHelper.redoRequest(summary, issues.join(' '));
  }

  /// Shows version [index] of reply [messageId], and its proposal in
  /// Changes. Not once a request was sent after it ([WorkshopState.locks]).
  void selectVersion(String messageId, int index) {
    final m = state.messages.where((m) => m.id == messageId).firstOrNull;
    if (m == null ||
        m.streaming ||
        !m.hasVersions ||
        index < 0 ||
        index >= m.versions.length ||
        index == m.selectedVersion ||
        state.locks(m)) {
      return;
    }
    final next = m.showing(m.allVersions, index);
    final messages = [
      for (final x in state.messages) x.id == messageId ? next : x,
    ];
    final restated = _restateSuperseded(messages, messages.indexOf(next));
    state = state.copyWith(messages: messages, clearApplyError: true);
    final id = state.sessionId;
    if (id != null) {
      unawaited(_replies.save(id, next, modelRef: state.modelRef));
      for (final m in restated) {
        unawaited(_replies.save(id, m, modelRef: state.modelRef));
      }
    }
  }

  /// What the round of the reply at [at] of [messages] superseded, before
  /// it, as the conversation shown has it: superseded while the reply shows
  /// a proposal, open again while it shows none (REG-267 line 21), as Undo
  /// opens it once the reply, [undone], is gone ([at] past the end). Only
  /// when a version of that reply proposed something: that is what
  /// superseded it. Each of its proposals keeps the ids of those its filing
  /// superseded ([ProposalPart.supersedes]), so exactly those are restated
  /// (owner, 2026-11-18, REG-276.1 A: a skill and a Turn on can be open
  /// together): the version shown supersedes its own and leaves open what
  /// only its other versions superseded. A reply whose proposals were filed
  /// before Buddy kept them restates the latest proposal before it, as
  /// before ([_restateLatest]).
  /// Changes [messages] in place; returns the messages changed.
  static List<WorkshopMessage> _restateSuperseded(
    List<WorkshopMessage> messages,
    int at, {
    WorkshopMessage? undone,
  }) {
    final reply = undone ?? messages.elementAtOrNull(at);
    if (reply == null) return const [];
    final proposed = [for (final v in reply.allVersions) ...v.proposals];
    if (proposed.isEmpty) return const [];
    final covered = undone == null && reply.proposals.isNotEmpty;
    final kept = covered ? reply.proposals : proposed;
    if (kept.any((p) => p.supersedes == null)) {
      return [?_restateLatest(messages, at)];
    }
    final ids = {for (final p in kept) ...?p.supersedes};
    // Shown with a proposal, what only its other versions superseded is
    // open, as coming from a version without one leaves it: the version
    // shown reads the same whichever was shown before.
    final others = covered && proposed.every((p) => p.supersedes != null)
        ? {for (final p in proposed) ...?p.supersedes}.difference(ids)
        : const <String>{};
    ProposalPart restate(ProposalPart p) {
      if (covered && ids.contains(p.id)) {
        return p.state == ProposalState.open
            ? p.withState(ProposalState.superseded)
            : p;
      }
      // Applied, then wiped by the Undo of a build before 2026-11-20 (which
      // reverted by itself): it stays Superseded (REG-273 B).
      if ((covered ? others : ids).contains(p.id) &&
          p.state == ProposalState.superseded &&
          p.applied == null) {
        return p.withState(ProposalState.open);
      }
      return p;
    }

    final changed = <WorkshopMessage>[];
    for (var i = 0; i < at && i < messages.length; i++) {
      final m = messages[i];
      final next = [for (final p in m.proposals) restate(p)];
      if (next.indexed.any((e) => !identical(e.$2, m.proposals[e.$1]))) {
        changed.add(messages[i] = m.copyWith(proposals: next));
      }
    }
    return changed;
  }

  /// The latest proposal before message [at] of [messages], a reply with
  /// versions, as the conversation shown has it: superseded while the reply
  /// shows a proposal, open again while it shows none (REG-267 line 21), as
  /// Undo opens it once the reply is gone ([at] past the end). Only when a
  /// version of that reply proposed something: that is what superseded it.
  /// What [_restateSuperseded] does for a reply whose proposals were filed
  /// before Buddy kept what each superseded. Changes [messages] in place;
  /// returns the message changed, or null.
  static WorkshopMessage? _restateLatest(
    List<WorkshopMessage> messages,
    int at,
  ) {
    final reply = messages.elementAtOrNull(at);
    if (reply != null &&
        !reply.allVersions.any((v) => v.proposals.isNotEmpty)) {
      return null;
    }
    final covered = reply?.proposals.isNotEmpty ?? false;
    final i = messages.lastIndexWhere((m) => m.proposals.isNotEmpty, at - 1);
    if (i < 0) return null;
    final latest = messages[i].proposals.last;
    final ProposalState next;
    if (covered && latest.state == ProposalState.open) {
      next = ProposalState.superseded;
    } else if (!covered &&
        latest.state == ProposalState.superseded &&
        // Applied, then wiped by the Undo of a build before 2026-11-20 (which
        // reverted by itself): it stays Superseded (REG-273 B).
        latest.applied == null) {
      next = ProposalState.open;
    } else {
      return null;
    }
    return messages[i] = messages[i].copyWith(
      proposals: [
        ...messages[i].proposals.take(messages[i].proposals.length - 1),
        latest.withState(next),
      ],
    );
  }

  /// Undo under the last reply, of a round that applied nothing (owner,
  /// 2026-11-15; kept so by owner, 2026-11-20, UNDO-AI A2): the last request
  /// and its reply with every version leave the conversation and the
  /// session, and the request is given back for the message box, with its
  /// files; its attached chat goes back there unless another is attached.
  /// Undo's own request ([WorkshopMessage.undoData]) goes too, and nothing
  /// of it goes back. A proposal the round superseded is open again. Null
  /// when there is no round to undo, while an Apply is still being saved,
  /// and for a round that applied something: [undoByModel] asks the helper
  /// to undo that one; Buddy itself reverts nothing.
  WorkshopMessage? undo() {
    final last = state.lastReply;
    final sessionId = state.sessionId;
    final u = state.messages.lastIndexWhere((m) => m.role == Role.user);
    final pending = ref.read(_pendingAppliesProvider);
    if (state.sending ||
        last == null ||
        last.streaming ||
        sessionId == null ||
        u < 0 ||
        pending.busy(sessionId) ||
        undoAsksHelper) {
      return null;
    }
    final prompt = state.messages[u];
    final removed = state.messages.sublist(u);
    final kept = state.messages.sublist(0, u);
    // What the round superseded is open again.
    final reopened =
        removed.any((m) => m.allVersions.any((v) => v.proposals.isNotEmpty))
        ? _restateSuperseded(kept, kept.length, undone: last)
        : const <WorkshopMessage>[];
    final chatBack =
        prompt.undoData == null &&
        state.attachedChat == null &&
        prompt.attachedChat != null;
    state = state.copyWith(
      messages: kept,
      clearApplyError: true,
      attachedChat: chatBack ? prompt.attachedChat : null,
      attachedOutside: chatBack ? prompt.attachedOutside : null,
      // A chat sent before its label was kept with it has none, and is
      // called as the sent request's line calls it.
      attachedLabel: chatBack ? prompt.attachedLabel : null,
    );
    final ids = {for (final m in removed) m.id};
    final replies = _replies;
    for (final reply in replies.runningIn(sessionId)) {
      if (ids.contains(reply.replyId)) reply._undone();
    }
    final sessions = _sessions;
    final store = ref.read(attachmentStoreProvider);
    final recorded = Completer<void>();
    pending.add(sessionId, recorded.future);
    unawaited(
      replies
          .write(sessionId, () async {
            if (!kept.any((m) => m.role == Role.user)) {
              final row = await sessions.sessionById(sessionId);
              final generated = removed
                  .map((m) => m.generatedTitle)
                  .nonNulls
                  .firstOrNull;
              if (row != null &&
                  (row.title == _provisionalTitle(prompt) ||
                      row.title == generated)) {
                await sessions.replaceTitle(sessionId, from: row.title, to: '');
                if (ref.mounted) {
                  ref.invalidate(workshopSessionsTitleTickProvider);
                }
              }
            }
            await sessions.deleteMessages(ids);
            for (final m in reopened) {
              await sessions.insertMessage(
                _storedMessage(
                  m,
                  sessionId: sessionId,
                  modelRef: state.modelRef,
                ),
              );
            }
            // Back in the message box: staged, as a picked file is, until Send.
            for (final id in [
              ...prompt.imageFileIds,
              for (final d in prompt.docFiles) d.fileId,
            ]) {
              await store.unpin(id);
            }
          })
          .whenComplete(() {
            pending.remove(sessionId, recorded.future);
            recorded.complete();
          }),
    );
    return prompt;
  }

  /// Waits until every Apply of this session has been recorded, so Undo
  /// reads the round as it is once it has (UNC-365).
  Future<void> appliesSettled() async {
    final id = state.sessionId;
    if (id != null) await ref.read(_pendingAppliesProvider).settled(id);
  }

  /// Whether the last round applied something (an Apply, or a save from
  /// Open in editor, of a proposal in its reply) that is still in the
  /// library: Undo then asks the helper to undo it ([undoByModel]), and is
  /// offered only while a model is chosen, as Retry is (owner, 2026-11-20,
  /// UNDO-AI A2). One whose every item was deleted since has nothing left
  /// to undo, and Undo removes it as a round that applied nothing.
  bool get undoAsksHelper {
    final u = state.messages.lastIndexWhere((m) => m.role == Role.user);
    if (u < 0) return false;
    final lib = ref.read(agentLibraryProvider);
    return _appliedIn(state.messages.sublist(u)).any(
      (c) =>
          (c.targetType == 'skill'
                  ? lib.skill(c.targetId)
                  : lib.agent(c.targetId)) !=
              null ||
          c.createdSkillIds.any((id) => lib.skill(id) != null),
    );
  }

  /// Whether the last round's request is Undo's own (its reply applied
  /// nothing): Undo removes it, and nothing goes back in the box.
  bool get undoIsRequest {
    final u = state.messages.lastIndexWhere((m) => m.role == Role.user);
    return u >= 0 && state.messages[u].undoData != null;
  }

  /// Undo of a round that applied something (owner, 2026-11-20, UNDO-AI
  /// A2): a request joins the conversation as a status line, and the
  /// helper is sent, as that request, the instruction
  /// [WorkshopHelper.undoRequest] builds from Buddy's records of the round:
  /// for each agent or skill it changed, the version its first Apply
  /// replaced, the fields changed after its last Apply (or "unknown" for a
  /// record that kept no content), what that Apply left when something
  /// changed since, and for a skill the agents that link it now. Nothing
  /// is reverted here: the helper proposes the earlier versions, or the
  /// deletion of what the round created, which the user applies, or asks
  /// first. A skill an agent the round created brought with it, unchanged
  /// and linked by no other agent, goes with that agent's deletion
  /// ([broughtSkills]) and isn't listed on its own.
  Future<void> undoByModel() async {
    await appliesSettled();
    if (!ref.mounted) return;
    final u = state.messages.lastIndexWhere((m) => m.role == Role.user);
    if (u < 0 ||
        state.sending ||
        state.modelRef == null ||
        state.lastReply == null ||
        state.lastReply!.streaming) {
      return;
    }
    // Oldest first: the first Apply to an item holds what the round
    // replaced; the newest what the round left it as.
    final changes = _appliedIn(state.messages.sublist(u)).reversed.toList();
    if (changes.isEmpty) return;
    final lib = ref.read(agentLibraryProvider);
    final first = <String, AppliedChange>{};
    final last = <String, AppliedChange>{};
    final created = <String>{};
    final brought = <String>{};
    // Who linked each skill once the round was done, by skill id: the
    // round's last record of it.
    final users = <String, List<String>>{};
    for (final c in changes) {
      users.addAll(c.skillUsers);
      final key = '${c.targetType}:${c.targetId}';
      first.putIfAbsent(key, () => c);
      last[key] = c;
      if (c.created) created.add(key);
      for (final id in c.createdSkillIds) {
        first.putIfAbsent('skill:$id', () => c);
        last['skill:$id'] = c;
        created.add('skill:$id');
        // With its agent, while that is still there to go.
        if (c.created &&
            c.targetType == 'agent' &&
            lib.agent(c.targetId) != null &&
            _bringsAlong(id, c.targetId)) {
          brought.add('skill:$id');
        }
      }
    }
    final data = <Map<String, Object?>>[];
    for (final key in first.keys) {
      if (brought.contains(key)) continue;
      final skill = key.startsWith('skill:');
      final id = key.substring(6);
      final Object? item = skill ? lib.skill(id) : lib.agent(id);
      // Deleted since: nothing to undo or ask about.
      if (item == null) continue;
      final name = item is Skill ? item.name : (item as Agent).name;
      final isNew = created.contains(key);
      final c = first[key]!;
      final saved = last[key]!.savedContent[key];
      final now = _undoContent(item);
      // The model pin is the user's and private: neither a change the
      // helper can make nor one to ask about.
      final changed = saved == null
          ? null
          : [
              for (final path in _changedPaths(saved, now))
                if (path != 'agent.$kRevisionModelRefKey')
                  path.startsWith('agent.') ? path.substring(6) : path,
            ];
      // Another agent linking a skill since, or one no longer linking it,
      // is a change the helper asks about (owner, 2026-11-20, UNDO-AI.2 A).
      // A record without its users: a skill a skill Apply made had none,
      // one an agent Apply brought had that agent.
      if (skill && changed != null) {
        final then =
            users[id] ??
            (isNew
                ? [if (first[key]!.targetType == 'agent') first[key]!.targetId]
                : null);
        final current = {for (final a in lib.agentsUsing(id)) a.id};
        if (then != null &&
            (current.length != then.toSet().length ||
                !current.containsAll(then))) {
          changed.add('usedBy');
        }
      }
      final servers = item is Agent
          ? {
              for (final doc in [?c.before, ?saved, now])
                ..._serverChoices(doc).keys,
            }.where(_serverHere).toSet()
          : const <String>{};
      data.add({
        'type': skill ? 'skill' : 'agent',
        'id': id,
        'name': name,
        'action': isNew ? 'created' : 'edited',
        if (!isNew && c.targetId == id && c.before != null)
          'earlier': _earlierDocument(c.before!, servers),
        'changedSince': changed ?? 'unknown',
        if (changed != null && changed.isNotEmpty)
          'afterApply': _earlierDocument(saved!, servers),
        if (skill) 'usedBy': [for (final a in lib.agentsUsing(id)) a.name],
      });
    }
    if (data.isEmpty) return;
    await send('', undoData: jsonEncode(data));
  }

  /// What the status line in the conversation says for Undo's request with
  /// [undoData], in the app's language as it is now: while the helper's
  /// answer arrives ([working]), then once it has (owner, 2026-11-20,
  /// UNDO-AI A2). It never says Buddy, and it is no message to type.
  static String undoNotice(
    AppLocalizations l10n,
    String undoData, {
    bool working = false,
  }) {
    if (working) return l10n.workshopUndoWorking;
    Object? items;
    try {
      items = jsonDecode(undoData);
    } on FormatException {
      items = null;
    }
    final names = [
      if (items is List)
        for (final e in items)
          if (e is Map && e['name'] is String)
            l10n.workshopUndoItem(e['name'] as String),
    ];
    const shown = 3;
    return names.length <= shown
        ? l10n.workshopUndoRequested(names.join(l10n.listSeparator))
        : l10n.workshopUndoRequestedMore(
            names.take(shown - 1).join(l10n.listSeparator),
            names.length - (shown - 1),
          );
  }

  /// An agent version's MCP server choices (`mcp:<id>` in its tools), by id.
  static Map<String, bool> _serverChoices(Map<String, Object?> doc) {
    final tools = ((doc['agent'] as Map?)?['settings'] as Map?)?['tools'];
    return {
      if (tools is Map)
        for (final e in tools.entries)
          if (e.key is String)
            ?AgentToolIds.mcpServerId(e.key as String): e.value == true,
    };
  }

  /// A version snapshot as document_propose takes it: no model pin, Draw
  /// prompt prefix or kept copy of a deleted skill, and each MCP server in
  /// [servers] (those on this device that the round's versions or the
  /// agent now have a choice for) listed on or off as `mcpServers`, so a
  /// server the round turned on is explicitly off.
  static Map<String, Object?> _earlierDocument(
    Map<String, Object?> snapshot,
    Set<String> servers,
  ) {
    if (AgentSchema.formatOf(snapshot) == AgentSchema.skillFormat) {
      return {...snapshot}
        ..remove('updatedAt')
        ..remove('createdAt');
    }
    final choices = _serverChoices(snapshot);
    final body = {...(snapshot['agent']! as Map).cast<String, Object?>()}
      ..remove(kRevisionModelRefKey)
      ..remove(kRevisionPromptPrefixKey)
      ..remove('deletedSkill')
      ..remove('model');
    final stripped = AgentSchema.withoutToolServers({
      ...snapshot,
      'agent': body,
    });
    return {
      ...stripped,
      'agent': {
        ...(stripped['agent']! as Map).cast<String, Object?>(),
        if (servers.isNotEmpty)
          'mcpServers': {for (final id in servers) id: choices[id] ?? false},
      },
    };
  }

  /// What the latest Apply in this conversation saved to `<type>:<id>`
  /// [key], or null when none kept it.
  Map<String, Object?>? _lastSaved(String key) {
    AppliedChange? latest;
    for (final m in state.messages) {
      for (final v in m.allVersions) {
        for (final p in v.proposals) {
          final c = p.applied;
          if (c != null &&
              c.savedContent.containsKey(key) &&
              (latest == null || c.at > latest.at)) {
            latest = c;
          }
        }
      }
    }
    return latest?.savedContent[key];
  }

  /// Whether skill [id], which an Apply creating agent [agentId] brought
  /// with it, goes with that agent's deletion: it is still in the library,
  /// no other agent links it, and it is as that Apply left it.
  bool _bringsAlong(String id, String agentId) {
    final lib = ref.read(agentLibraryProvider);
    final skill = lib.skill(id);
    if (skill == null) return false;
    if (lib.agentsUsing(id).any((a) => a.id != agentId)) return false;
    final saved = _lastSaved('skill:$id');
    return saved != null && _changedPaths(saved, _undoContent(skill)).isEmpty;
  }

  /// The skills a proposal deleting an agent deletes with it (owner,
  /// 2026-11-20, UNDO-AI.2 A): those the Apply that created the agent in
  /// this conversation brought with it, while they go along with it
  /// ([_bringsAlong]). None for any other proposal.
  List<Skill> broughtSkills(ProposalPart p) {
    final d = p.deletion;
    if (d == null || d.type != 'agent') return const [];
    final lib = ref.read(agentLibraryProvider);
    final ids = <String>{};
    for (final m in state.messages) {
      for (final v in m.allVersions) {
        for (final x in v.proposals) {
          final c = x.applied;
          if (c != null &&
              c.created &&
              c.targetType == 'agent' &&
              c.targetId == d.id) {
            ids.addAll(c.createdSkillIds);
          }
        }
      }
    }
    return [
      for (final id in ids)
        if (_bringsAlong(id, d.id)) ?lib.skill(id),
    ];
  }

  /// Buddy's own check of a proposal made after Undo's request (owner,
  /// 2026-11-20, UNDO-AI A2): true when it would not put back exactly the
  /// earlier version Buddy kept. In the request's own reply, a proposal for
  /// an item the request didn't list; in it and in the reply to the user's
  /// next message, a proposal that changes a listed item to anything but
  /// its earlier version, edits one the round created, or deletes one it
  /// didn't list as created, until one for that item was applied. The id,
  /// the version and the model are left out of the comparison, and an MCP
  /// server is compared by on or off, however the document says it. It
  /// marks and never blocks: an edit the user asked for may rightly differ.
  bool undoMismatch(ProposalPart p) {
    final messages = state.messages;
    final at = messages.indexWhere(
      (m) => m.allVersions.any((v) => v.proposals.any((x) => x.id == p.id)),
    );
    if (at < 0) return false;
    final u = messages.lastIndexWhere((m) => m.undoData != null, at);
    if (u < 0) return false;
    final request = messages.lastIndexWhere((m) => m.role == Role.user, at);
    final direct = request == u;
    // Only the request's own reply, and the reply to the user's first
    // message after it (an answer to the helper's question): later ones
    // are ordinary edits, also when the user declined the undo.
    if (!direct && request != u + 2) return false;
    final target = _proposalTarget(p);
    final Object? items;
    try {
      items = jsonDecode(messages[u].undoData!);
    } on FormatException {
      return direct;
    }
    final item = target == null
        ? null
        : [
            if (items is List)
              for (final e in items)
                if (e is Map &&
                    e['type'] == target.type &&
                    e['id'] == target.id)
                  e,
          ].firstOrNull;
    if (item == null) return direct;
    // Once a proposal for the item was applied after the request, later
    // ones are edits of the user's, not the undo.
    if (!direct) {
      final key = proposalItem(p);
      final settled = messages
          .sublist(u + 1, at)
          .any(
            (m) => m.allVersions.any(
              (v) => v.proposals.any(
                (x) =>
                    x.state == ProposalState.applied && proposalItem(x) == key,
              ),
            ),
          );
      if (settled) return false;
    }
    if (p.deletion != null) return item['action'] != 'created';
    final earlier = item['earlier'];
    if (earlier is! Map) return true;
    return jsonEncode(_undoCompared(p.document)) !=
        jsonEncode(_undoCompared(earlier.cast<String, Object?>()));
  }

  /// [doc] as [undoMismatch] compares it: keys sorted, without ids, the
  /// version or a model, empty maps left out, and MCP server choices in one
  /// map whether they came as `mcp:` tools or `mcpServers`.
  static Object? _undoCompared(Object? doc, [String key = '']) {
    if (doc is List) return [for (final e in doc) _undoCompared(e)];
    if (doc is! Map) return doc;
    final map = doc.cast<String, Object?>();
    if (key == 'mcpServers') {
      return {for (final k in map.keys.toList()..sort()) k: map[k] == true};
    }
    final out = <String, Object?>{};
    if (key == 'agent') {
      final servers = <String, Object?>{
        ..._serverChoices({'agent': map}),
        ...?(map['mcpServers'] as Map?)?.cast<String, Object?>(),
      };
      if (servers.isNotEmpty) {
        out['mcpServers'] = _undoCompared(servers, 'mcpServers');
      }
    }
    for (final k in map.keys.toList()..sort()) {
      if (const {
        'id',
        'version',
        'baseVersion',
        'model',
        'mcpServers',
      }.contains(k)) {
        continue;
      }
      var v = map[k];
      if (key == 'settings' && k == 'tools' && v is Map) {
        v = {
          for (final e in v.entries)
            if (e.key is! String ||
                AgentToolIds.mcpServerId(e.key as String) == null)
              e.key: e.value,
        };
      }
      final c = _undoCompared(v, k);
      if (c is Map && c.isEmpty) continue;
      out[k] = c;
    }
    return out;
  }

  /// What the Applies of proposals in [round] changed, newest first. One
  /// applied before Buddy kept what it changed, and an applied deletion,
  /// keep nothing.
  static List<AppliedChange> _appliedIn(Iterable<WorkshopMessage> round) {
    final seen = <String>{};
    return [
      for (final m in round)
        for (final v in m.allVersions)
          for (final p in v.proposals)
            if (p.applied != null && seen.add(p.id)) p.applied!,
    ]..sort((a, b) => b.at.compareTo(a.at));
  }

  /// [reply]'s request and the reply join the conversation shown here.
  void _showSend(_WorkshopReply reply) {
    if (state.messages.any((m) => m.id == reply.replyId)) return;
    state = state.copyWith(
      sessionId: reply.sessionId,
      messages: [...state.messages, reply.user, reply._message],
      // Undo's request leaves the box's attached chat where it is.
      clearAttached: reply.user.undoData == null,
      clearApplyError: true,
    );
  }

  /// [reply] was stopped while its request was being saved: the request
  /// stays, and the reply goes.
  void _dropReply(_WorkshopReply reply) {
    state = state.copyWith(
      messages: [
        for (final m in state.messages)
          if (m.id != reply.replyId) m,
      ],
    );
    _replyDone(reply);
  }

  void _putReply(WorkshopMessage reply) => _updateReply(reply.id, (_) => reply);

  /// [reply] stopped arriving: Send returns, unless a later send owns it.
  void _replyDone(_WorkshopReply reply) {
    if (!identical(_reply, reply)) return;
    _reply = null;
    state = state.copyWith(sending: false);
  }

  void _replyGone(_WorkshopReply reply) {
    _shown.remove(reply);
    _replyDone(reply);
  }

  /// The title a new session gets until its first reply names it.
  static String _provisionalTitle(WorkshopMessage first) {
    final t = first.text.trim();
    if (t.isEmpty) return first.docFiles.firstOrNull?.name ?? '';
    return t.length > 60 ? '${prefixKeepingPairs(t, 60)}…' : t;
  }

  /// Whether [e] is the helper reading one of its built-in skills
  /// (`skill_get` answering `builtIn: true`): no tool line shows it.
  static bool _builtInSkillRead(ToolRan e) {
    if (!e.ok || !e.name.endsWith('skill_get')) return false;
    try {
      final j = jsonDecode(e.detail);
      return j is Map && j['builtIn'] == true;
    } on FormatException {
      return false;
    }
  }

  static WorkshopToolLine _toolLine(ToolRan e) {
    final short = e.name.contains('__') ? e.name.split('__').last : e.name;
    var problems = 0;
    var detail = '';
    try {
      final j = jsonDecode(e.detail);
      if (j is Map) {
        if (j['errors'] is List) problems = (j['errors'] as List).length;
        if (j['name'] is String) detail = j['name'] as String;
        final agent = j['agent'];
        if (agent is Map && agent['identity'] is Map) {
          detail = (agent['identity'] as Map)['name'] as String? ?? '';
        }
        if (j['agents'] is List) detail = '${(j['agents'] as List).length}';
        if (j['skills'] is List) detail = '${(j['skills'] as List).length}';
      }
    } on FormatException {
      // Not JSON: an error message.
    }
    return WorkshopToolLine(
      tool: short,
      ok: e.ok,
      detail: detail,
      problems: problems,
      declined: !e.ok && e.detail == LlmService.toolCallDeclined,
    );
  }

  /// Files [part], a checked proposal from [reply]'s `document_propose`, in
  /// the conversation shown here: earlier open ones for the same item are
  /// superseded, and the new one is attached to [reply]. A proposal naming
  /// an existing agent or skill ([target]) makes it the target.
  void _fileProposal(
    _WorkshopReply reply,
    ProposalPart part,
    WorkshopTarget? target,
  ) {
    // It keeps what it supersedes, for Undo, Retry and switching versions
    // of its reply (REG-276.1 A). One for another item stays open beside
    // it, of its own reply (owner, 2026-11-20, UNDO-AI.3 A) or an earlier
    // one (owner, 2026-11-24, REG-307 A).
    bool goes(WorkshopMessage m, ProposalPart p) =>
        p.state == ProposalState.open && !besideEachOther(p, part);
    final filed = part.superseding([
      for (final m in state.messages)
        for (final p in m.proposals)
          if (goes(m, p)) p.id,
    ]);
    final messages = [
      for (final m in state.messages)
        m.copyWith(
          proposals: [
            for (final p in m.proposals)
              goes(m, p) ? p.withState(ProposalState.superseded) : p,
            if (m.id == reply.replyId) filed,
          ],
        ),
    ];
    state = state.copyWith(messages: messages, clearApplyError: true);
    if (target != null) _setTarget(target);
    unawaited(_persistAll());
  }

  void _setTarget(WorkshopTarget t) {
    final prev = state.target;
    // An editor draft belongs to the target it was opened on; moving to
    // another target leaves it behind.
    final switched = prev == null || prev.type != t.type || prev.id != t.id;
    state = state.copyWith(target: t, clearDrafts: switched && prev != null);
    if (switched) {
      // As when Chat switches agents: skills that came from the previous
      // target turn off, the new target agent's turn on, the user's stay.
      state = state.copyWith(
        skills: state.skills.withoutAgent().withAgent(
          _skillsAgentOf(t, null)?.skillIds ?? const [],
        ),
      );
    }
    final id = state.sessionId;
    if (id != null) {
      unawaited(_sessions.updateTarget(id, t.encode()));
      if (switched) _saveSkills();
    }
  }

  void _updateReply(String id, WorkshopMessage Function(WorkshopMessage) f) {
    state = state.copyWith(
      messages: [for (final m in state.messages) m.id == id ? f(m) : m],
    );
  }

  /// [m] as stored in [sessionId] — passed by whoever captured it, so a
  /// message never lands in a session that replaced its own. A reply keeps
  /// its own model; [modelRef] stands in for one that has none.
  static StoredMessage _storedMessage(
    WorkshopMessage m, {
    required String sessionId,
    String? modelRef,
  }) {
    // A reply saved while still arriving is saved as cut off: if Buddy is
    // ended before its last save, it reopens marked Stopped (AGT-33.8).
    final incomplete = m.incomplete || m.streaming;
    final all = m.allVersions;
    return StoredMessage(
      id: m.id,
      sessionId: sessionId,
      createdAt: m.createdAt,
      hidden: m.hidden,
      incomplete: incomplete,
      reasoning: m.reasoning,
      citations: m.citations,
      versions: [
        for (final (i, v) in all.indexed)
          StoredMessageVersion(
            text: v.text,
            reasoning: v.reasoning,
            modelRef: v.modelRef,
            incomplete: i == m.selectedVersion ? incomplete : v.incomplete,
            error: v.error,
            citations: v.citations,
            openAiMessages: v.openAiMessages,
            toolSteps: v.toolSteps,
            // The shown version's are its message's parts, below.
            proposals: all.length > 1 ? v.proposals : const [],
            mcpProposals: v.mcpProposals,
            searches: [
              for (final line in v.tools)
                SearchEntry(
                  query: line.detail,
                  engine: line.tool,
                  ok: line.ok,
                  problems: line.problems,
                  declined: line.declined,
                ),
            ],
          ),
      ],
      selectedVersion: m.selectedVersion,
      message: Message(
        role: m.role,
        parts: [
          if (m.attachedChat != null)
            TextPart('$_attachMarker${m.attachedChat}'),
          if (m.attachedChat != null &&
              m.attachedOutside != ChatEvidenceOutside.none)
            TextPart(_outsidePart(m.attachedOutside)),
          if (m.attachedChat != null && m.attachedLabel != null)
            TextPart('$_labelMarker${m.attachedLabel}'),
          TextPart(m.text),
          if (m.undoData != null) TextPart('$kWorkshopUndoMarker${m.undoData}'),
          if (m.generatedTitle != null)
            TextPart('$_titleMarker${m.generatedTitle}'),
          if (m.reasoning.isNotEmpty) ThinkingPart(thinking: m.reasoning),
          for (final id in m.imageFileIds) ImagePart(id),
          for (final d in m.docFiles) FilePart(d.fileId, d.mime, d.name),
          ...m.proposals,
        ],
        modelRef: m.role == Role.assistant ? (m.modelRef ?? modelRef) : null,
      ),
    );
  }

  /// [s] as the Workshop shows it. Its shown version's proposals are read
  /// from its parts, where Apply records its outcome.
  static WorkshopMessage _shownStored(StoredMessage s) {
    final stored = s.versions ?? const <StoredMessageVersion>[];
    final selected = stored.isEmpty
        ? 0
        : s.selectedVersion.clamp(0, stored.length - 1);
    final version = stored.elementAtOrNull(selected);
    final texts = s.message.parts.whereType<TextPart>();
    final m = WorkshopMessage(
      id: s.id,
      role: s.message.role,
      generatedTitle: texts
          .where((p) => p.text.startsWith(_titleMarker))
          .map((p) => p.text.substring(_titleMarker.length))
          .firstOrNull,
      // Every hidden part starts with NUL: an attached chat, its marks and
      // label, or a part this build no longer writes (a redo request), whose
      // request then reads as the plain prompt it carries.
      text: texts
          .where((p) => !p.text.startsWith('\u0000'))
          .map((p) => p.text)
          .join(),
      attachedChat: texts
          .where((p) => p.text.startsWith(_attachMarker))
          .map((p) => p.text.substring(_attachMarker.length))
          .firstOrNull,
      attachedLabel: texts
          .where((p) => p.text.startsWith(_labelMarker))
          .map((p) => p.text.substring(_labelMarker.length))
          .firstOrNull,
      attachedOutside: _storedOutside(s.message.parts),
      undoData: s.message.role == Role.user
          ? texts
                .where((p) => p.text.startsWith(kWorkshopUndoMarker))
                .map((p) => p.text.substring(kWorkshopUndoMarker.length))
                .firstOrNull
          : null,
      proposals: [
        for (final p in s.message.parts.whereType<ProposalPart>())
          _storedProposal(p),
      ],
      mcpProposals: version?.mcpProposals ?? const [],
      reasoning: s.reasoning,
      citations: s.citations,
      openAiMessages: version?.openAiMessages ?? const [],
      error: version?.error,
      // Cut off: stopped, or saved while still arriving and never saved
      // again (Buddy was ended); requests are never cut off.
      incomplete: s.message.role == Role.assistant && s.incomplete,
      tools: _toolLines(version?.searches ?? const []),
      toolSteps: version?.toolSteps ?? const [],
      createdAt: s.createdAt,
      modelRef: s.message.modelRef,
      hidden: s.hidden,
      imageFileIds: [
        for (final p in s.message.parts.whereType<ImagePart>()) p.fileId,
      ],
      docFiles: [
        for (final p in s.message.parts.whereType<FilePart>())
          DocAttachment(p.fileId, p.mime, p.name),
      ],
    );
    if (stored.length < 2 || s.message.role != Role.assistant) return m;
    return m.copyWith(
      versions: [
        for (final (i, v) in stored.indexed)
          i == selected
              ? m.shown
              : WorkshopReplyVersion(
                  text: v.text,
                  reasoning: v.reasoning,
                  tools: _toolLines(v.searches),
                  toolSteps: v.toolSteps,
                  proposals: [for (final p in v.proposals) _storedProposal(p)],
                  mcpProposals: v.mcpProposals,
                  citations: v.citations,
                  openAiMessages: v.openAiMessages,
                  incomplete: v.incomplete,
                  error: v.error,
                  modelRef: v.modelRef,
                ),
      ],
      selectedVersion: selected,
    );
  }

  static List<WorkshopToolLine> _toolLines(List<SearchEntry> searches) => [
    for (final line in searches)
      WorkshopToolLine(
        tool: line.engine,
        ok: line.ok,
        detail: line.query,
        problems: line.problems,
        declined: line.declined,
      ),
  ];

  /// Saves every message carrying a proposal, in any of its versions. The
  /// session, model and messages are taken before the first write: an
  /// upsert keyed by message id would otherwise MOVE the rest into a session
  /// opened meanwhile.
  Future<void> _persistAll() async {
    final sessionId = state.sessionId;
    if (sessionId == null) return;
    final modelRef = state.modelRef;
    final replies = _replies;
    await Future.wait([
      for (final m in state.messages)
        if (m.allVersions.any((v) => v.proposals.isNotEmpty))
          replies.save(sessionId, m, modelRef: modelRef),
    ]);
  }

  /// Proposal [id] is now in state [s], in whichever version of its reply
  /// it is, shown or not; once [applied], with what its Apply changed.
  void _setProposalState(String id, ProposalState s, {AppliedChange? applied}) {
    ProposalPart next(ProposalPart p) =>
        applied == null ? p.withState(s) : p.appliedAs(applied);
    state = state.copyWith(
      messages: [
        for (final m in state.messages)
          m.withEveryProposal((p) => p.id == id ? next(p) : p),
      ],
    );
    unawaited(_persistAll());
  }

  void discard(ProposalPart p) =>
      _setProposalState(p.id, ProposalState.discarded);

  /// Proposal [proposalId] of [sessionId] opens again here if this screen
  /// shows it: a deletion taken back by its toast's Undo, applied from this
  /// screen or another (REG-309 line 9).
  void _reopenShown(String sessionId, String proposalId) {
    if (!ref.mounted || state.sessionId != sessionId) return;
    final shown = state.messages.any(
      (m) =>
          m.allVersions.any((v) => v.proposals.any((p) => p.id == proposalId)),
    );
    if (shown) _setProposalState(proposalId, ProposalState.open);
  }

  /// The user saved [serverId] from a server card of reply [replyId] while
  /// working on an agent (requests 32, 35): it goes into the latest open
  /// proposal for that agent turned on, or into a new one filed on that
  /// reply, for the user to review in Changes and apply. Nothing is stored
  /// here, and nothing is superseded: a skill or new-agent proposal stays
  /// ready to apply beside it (owner, 2026-11-18, REG-276.1 A).
  void addServerToProposal(String replyId, String serverId, String title) {
    final t = state.target;
    final lib = ref.read(agentLibraryProvider);
    final agent = t?.type == 'agent' ? lib.agent(t!.id) : null;
    if (agent == null || agent.surface != AgentSurface.chat) return;
    // The latest open proposal for this agent, though a skill or a new
    // agent may have been proposed after it.
    final open = [
      for (final m in state.messages.reversed)
        for (final p in m.proposals.reversed)
          if (p.state == ProposalState.open && _currentAgent(p)?.id == agent.id)
            p,
    ].firstOrNull;
    if (open != null) {
      final body = open.document['agent']! as Map<String, Object?>;
      final next = ProposalPart(
        id: open.id,
        document: {
          ...open.document,
          'agent': {
            ...body,
            'mcpServers': {...proposedServers(open.document), serverId: true},
          },
        },
        summary: open.summary,
        state: open.state,
        baseVersion: open.baseVersion,
        baseSnapshot: open.baseSnapshot,
        rejectedSections: open.rejectedSections,
        supersedes: open.supersedes,
      );
      _checkedSections.remove(open.id);
      state = state.copyWith(
        messages: [
          for (final m in state.messages)
            m.withEveryProposal((p) => p.id == open.id ? next : p),
        ],
      );
    } else {
      final part = ProposalPart(
        id: 'p${DateTime.now().microsecondsSinceEpoch}$_turnOnSuffix',
        document: {
          'format': AgentSchema.agentFormat,
          'agent': {
            'id': agent.id,
            'mcpServers': {serverId: true},
          },
        },
        summary: _l10n.workshopMcpProposalTurnOn(title),
        baseVersion: BuddyAgentsServer.versionOf(agent.updatedAt),
        baseSnapshot: AgentSchema.withoutToolServers(
          AgentSchema.emitAgent(
            agent,
            skills: lib.skillsById,
            includeModel: false,
          ),
        ),
        supersedes: const [],
      );
      // Beside any other open proposal, which stays ready to apply: Changes
      // shows the latest in the conversation, then the other once that one
      // is applied or discarded.
      state = state.copyWith(
        messages: [
          for (final m in state.messages)
            m.id == replyId ? m.copyWith(proposals: [...m.proposals, part]) : m,
        ],
        clearApplyError: true,
      );
    }
    unawaited(_persistAll());
  }

  // ---- Applying -----------------------------------------------------------------

  /// The proposal's sections, and which are on by default (all of them).
  List<String> sectionsOf(ProposalPart p) {
    // A deletion is one thing to apply (owner, 2026-11-20, UNDO-AI.2 A).
    if (p.deletion != null) return const [ProposalSection.deletion];
    if (!hasDocument(p)) return const [];
    final document = editDocument(p);
    final lib = ref.read(agentLibraryProvider);
    if (AgentSchema.formatOf(p.document) == AgentSchema.skillFormat) {
      final s = AgentSchema.parseSkill(document);
      final cur = p.baseSnapshot != null
          ? AgentSchema.parseSkill(p.baseSnapshot!).toSkill(id: s.id ?? '')
          : s.id == null
          ? null
          : lib.skill(s.id);
      final next = s.toSkill(id: '');
      return [
        if (cur == null ||
            cur.name != next.name ||
            cur.avatar != next.avatar ||
            cur.description != next.description)
          ProposalSection.identity,
        if (cur == null || cur.instructions != next.instructions)
          ProposalSection.instructions,
      ];
    }
    final a = AgentSchema.parseAgent(document);
    final cur = _baseAgent(p);
    final refs = [for (final e in a.skills) ?e.refId];
    return [
      if (cur == null ||
          cur.name != a.nameText ||
          cur.avatar != a.avatarText ||
          cur.description != a.descriptionText)
        ProposalSection.identity,
      if (cur == null || cur.instruction != a.instructionsText)
        ProposalSection.instructions,
      if (cur == null || cur.settings != a.parsedSettings)
        ProposalSection.settings,
      for (var i = 0; i < a.skills.length; i++)
        if (a.skills[i].inline != null ||
            !(cur?.skillIds.contains(a.skills[i].refId) ?? false))
          ProposalSection.skill(i),
      if (cur != null)
        for (final id in cur.skillIds)
          if (!refs.contains(id)) ProposalSection.removal(id),
      for (final e in proposedServers(p.document).entries)
        if (_serverHere(e.key) &&
            (_currentAgent(p)?.settings.tools[AgentToolIds.mcp(e.key)] ??
                    false) !=
                e.value)
          ProposalSection.server(e.key),
    ];
  }

  /// Whether MCP server [id] is set up on this device. A proposal leaves out
  /// one deleted since it was made: no row in Changes, and Apply doesn't
  /// turn it on (owner, 2026-11-18, REG-276.23 A). True while the list
  /// loads, so the rows don't come and go.
  bool _serverHere(String id) {
    final servers = ref.read(mcpServersProvider).value;
    return servers == null || servers.any((s) => s.id == id);
  }

  /// The agent a proposal EDITS: the one its document names by id, and only
  /// that. A document with no id creates a new agent, even while the session
  /// is working on another one — inferring an overwrite from the header would
  /// replace agent A with a new agent B the user asked for alongside it.
  Agent? _currentAgent(ProposalPart p) {
    final lib = ref.read(agentLibraryProvider);
    final id = (p.document['agent'] as Map?)?['id'] as String?;
    return id == null ? null : lib.agent(id);
  }

  Agent? _baseAgent(ProposalPart p) {
    final base = p.baseSnapshot;
    if (base == null) return _currentAgent(p);
    final parsed = AgentSchema.parseAgent(base);
    return parsed.toAgent(
      id: parsed.id ?? '',
      skillIds: [for (final e in parsed.skills) ?e.refId],
      base: _currentAgent(p),
    );
  }

  Set<String> conflictsOf(ProposalPart p) {
    // A deletion has nothing changed on both sides to weigh.
    if (p.deletion != null) return {};
    final base = p.baseSnapshot;
    if (base == null) {
      final id = AgentSchema.formatOf(p.document) == AgentSchema.skillFormat
          ? AgentSchema.parseSkill(p.document).id
          : AgentSchema.parseAgent(p.document).id;
      return id == null ? {} : sectionsOf(p).toSet();
    }
    final isSkill = AgentSchema.formatOf(p.document) == AgentSchema.skillFormat;
    final lib = ref.read(agentLibraryProvider);
    final current = isSkill
        ? lib.skill(AgentSchema.parseSkill(base).id)
        : _currentAgent(p);
    if (current == null) return sectionsOf(p).toSet();
    final currentDoc = current is Skill
        ? AgentSchema.emitSkill(current)
        : AgentSchema.withoutToolServers(
            AgentSchema.emitAgent(
              current as Agent,
              skills: lib.skillsById,
              includeModel: false,
            ),
          );
    final before = isSkill ? base : base['agent']! as Map<String, Object?>;
    final now = isSkill
        ? currentDoc
        : currentDoc['agent']! as Map<String, Object?>;
    final document = editDocument(p);
    final proposed = isSkill
        ? document
        : document['agent']! as Map<String, Object?>;
    return {
      ...manualChangesOf(p).keys,
      for (final section in sectionsOf(p))
        if (section == ProposalSection.identity && isSkill
            ? [
                'name',
                'avatar',
                'description',
              ].any((key) => _hasConflict(before[key], proposed[key], now[key]))
            : _hasConflict(
                before[_sectionKey(section, isSkill)],
                proposed[_sectionKey(section, isSkill)],
                now[_sectionKey(section, isSkill)],
              ))
          section,
    };
  }

  WorkshopTarget? _proposalTarget(ProposalPart p) {
    if (p.deletion case final d?) return WorkshopTarget(d.type, d.id);
    final isSkill = AgentSchema.formatOf(p.document) == AgentSchema.skillFormat;
    final id = isSkill
        ? AgentSchema.parseSkill(p.document).id
        : AgentSchema.parseAgent(p.document).id;
    return id == null ? null : WorkshopTarget(isSkill ? 'skill' : 'agent', id);
  }

  /// Whether the agent or skill [p] edits was deleted: its document names an
  /// id the library no longer has, so Apply can only refuse it.
  bool targetDeleted(ProposalPart p) {
    final target = _proposalTarget(p);
    if (target == null) return false;
    final lib = ref.read(agentLibraryProvider);
    return target.type == 'skill'
        ? lib.skill(target.id) == null
        : lib.agent(target.id) == null;
  }

  /// Keep the target address plus the proposal's own changes. Helpers often
  /// include unchanged required identity fields to pass document_check; those
  /// must not become stale context that a fresh read can resurrect.
  Map<String, Object?> _proposalContext(ProposalPart p) {
    final base = p.baseSnapshot;
    if (base == null) return p.document;
    if (AgentSchema.formatOf(p.document) == AgentSchema.skillFormat) {
      return {
        ..._contextChanges(base, p.document),
        'format': p.document['format'],
        'id': p.document['id'],
      };
    }
    final proposed = p.document['agent']! as Map<String, Object?>;
    return {
      'format': p.document['format'],
      'agent': {
        ..._contextChanges(base['agent']! as Map<String, Object?>, proposed),
        'id': proposed['id'],
      },
    };
  }

  /// A proposal's rejected sections and the values they proposed, by section.
  /// Applied and still-ticked sections stay out: telling the helper that the
  /// user rejected a change they just applied would steer it to undo it.
  Map<String, Object?> _rejectedChoice(ProposalPart p) {
    final sections = p.state == ProposalState.discarded
        ? sectionsOf(p)
        : p.rejectedSections;
    final isSkill = AgentSchema.formatOf(p.document) == AgentSchema.skillFormat;
    final context = _proposalContext(p);
    final changed = isSkill
        ? context
        : context['agent']! as Map<String, Object?>;
    final skills = isSkill
        ? null
        : (editDocument(p)['agent']! as Map<String, Object?>)['skills'];
    Object? valueOf(String section) => switch (section) {
      ProposalSection.identity when isSkill => {
        for (final key in const ['name', 'avatar', 'description'])
          if (changed.containsKey(key)) key: changed[key],
      },
      _ when section.startsWith('skill:') =>
        skills is List
            ? skills.elementAtOrNull(int.parse(section.substring(6)))
            : null,
      _ when section.startsWith('remove:') => section.substring(7),
      _ when section.startsWith('server:') => proposedServers(
        p.document,
      )[section.substring(7)],
      _ => changed[section],
    };
    return {
      'proposalId': p.id,
      'target': _proposalTarget(p)?.encode(),
      'proposed': {for (final section in sections) section: ?valueOf(section)},
      'rejectedSections': sections,
    };
  }

  /// What Working on gives the helper to build on: the proposal's own keys
  /// without the sections the user unticked, which reach it once, as
  /// rejected, in the choices note. Skills are listed as Apply would leave
  /// them: linked ones it keeps or whose removal was unticked, then the
  /// still-ticked additions.
  Map<String, Object?> _keptContext(ProposalPart p) {
    final context = _proposalContext(p);
    final rejected = p.rejectedSections.toSet();
    if (rejected.isEmpty) return context;
    bool kept(String section) => !rejected.contains(section);
    if (AgentSchema.formatOf(p.document) == AgentSchema.skillFormat) {
      return {
        for (final MapEntry(:key, :value) in context.entries)
          if (switch (key) {
            'name' ||
            'avatar' ||
            'description' => kept(ProposalSection.identity),
            ProposalSection.instructions => kept(key),
            _ => true,
          })
            key: value,
      };
    }
    final agent = {
      for (final MapEntry(:key, :value)
          in (context['agent']! as Map<String, Object?>).entries)
        if (switch (key) {
          ProposalSection.identity ||
          ProposalSection.instructions ||
          ProposalSection.settings => kept(key),
          _ => true,
        })
          key: value,
    };
    final proposed = agent['skills'];
    if (proposed is List &&
        rejected.any(
          (s) => s.startsWith('skill:') || s.startsWith('remove:'),
        )) {
      String? refOf(Object? entry) => entry is Map && entry['ref'] is String
          ? entry['ref'] as String
          : null;
      final before = p.baseSnapshot?['agent'] as Map<String, Object?>?;
      final linked = [
        if (before?['skills'] case final List<Object?> skills)
          for (final entry in skills) ?refOf(entry),
      ];
      final refs = {for (final entry in proposed) ?refOf(entry)};
      final stays = [
        for (final id in linked)
          if (refs.contains(id) || !kept(ProposalSection.removal(id))) id,
      ];
      final skills = [
        for (final id in stays) {'ref': id},
        for (var i = 0; i < proposed.length; i++)
          if (!stays.contains(refOf(proposed[i])) &&
              kept(ProposalSection.skill(i)))
            proposed[i],
      ];
      if (before != null &&
          jsonEncode(skills) == jsonEncode(before['skills'])) {
        agent.remove('skills');
      } else {
        agent['skills'] = skills;
      }
    }
    return {...context, 'agent': agent};
  }

  Map<String, Object?> _contextChanges(
    Map<String, Object?> base,
    Map<String, Object?> proposed,
  ) {
    final changes = <String, Object?>{};
    for (final entry in proposed.entries) {
      final before = base[entry.key];
      final after = entry.value;
      if (before is Map<String, Object?> &&
          after is Map<String, Object?> &&
          after.isNotEmpty) {
        final nested = _contextChanges(before, after);
        if (nested.isNotEmpty) changes[entry.key] = nested;
      } else if (!base.containsKey(entry.key) ||
          jsonEncode(before) != jsonEncode(after)) {
        changes[entry.key] = after;
      }
    }
    return changes;
  }

  /// Retains manual-field protection across a helper's fresh read. Superseded
  /// and discarded proposals still establish when editing began; Apply ends
  /// that review chain. Only fields this proposal actually changes are flagged.
  Map<String, Set<String>> manualChangesOf(ProposalPart p) {
    final target = _proposalTarget(p);
    final base = p.baseSnapshot;
    if (target == null || base == null) return {};
    final lib = ref.read(agentLibraryProvider);
    final isSkill = target.type == 'skill';
    final current = isSkill ? lib.skill(target.id) : lib.agent(target.id);
    if (current == null) return {};
    final currentDoc = current is Skill
        ? AgentSchema.emitSkill(current)
        : AgentSchema.withoutToolServers(
            AgentSchema.emitAgent(
              current as Agent,
              skills: lib.skillsById,
              includeModel: false,
            ),
          );
    Map<String, Object?> body(Map<String, Object?> doc) =>
        isSkill ? doc : doc['agent']! as Map<String, Object?>;
    final now = body(currentDoc);
    final baselines = <Map<String, Object?>>[];
    for (final proposal in state.messages.expand((m) => m.proposals)) {
      if (_proposalTarget(proposal)?.encode() != target.encode()) continue;
      if (proposal.state == ProposalState.applied) {
        baselines.clear();
      } else if (proposal.baseSnapshot != null) {
        baselines.add(body(proposal.baseSnapshot!));
      }
      if (proposal.id == p.id) break;
    }
    baselines.add(body(base));
    final manual = <String>{
      for (final before in baselines) ..._changedPaths(before, now),
    };
    final proposed = body(editDocument(p));
    final edits = _changedPaths(body(base), proposed);
    final different = _changedPaths(now, proposed);
    final affected = manual.where(
      (path) =>
          edits.any((edit) => _pathsOverlap(path, edit)) &&
          different.any((edit) => _pathsOverlap(path, edit)),
    );
    return {
      for (final section in sectionsOf(p))
        if (affected.any((path) => _fieldInSection(path, section, isSkill)))
          section: {
            for (final path in affected)
              if (_fieldInSection(path, section, isSkill))
                isSkill ? path : 'agent.$path',
          },
    };
  }

  bool _fieldInSection(String path, String section, bool isSkill) =>
      section == ProposalSection.identity && isSkill
      ? const {'name', 'avatar', 'description'}.contains(path)
      : _pathsOverlap(path, _sectionKey(section, isSkill));

  bool _pathsOverlap(String a, String b) =>
      a == b || a.startsWith('$b.') || b.startsWith('$a.');

  Set<String> _changedPaths(Object? before, Object? after, [String path = '']) {
    if (jsonEncode(before) == jsonEncode(after)) return {};
    if (before is Map<String, Object?> && after is Map<String, Object?>) {
      return {
        for (final key in {...before.keys, ...after.keys})
          if (before.containsKey(key) != after.containsKey(key))
            path.isEmpty ? key : '$path.$key'
          else
            ..._changedPaths(
              before[key],
              after[key],
              path.isEmpty ? key : '$path.$key',
            ),
      };
    }
    return {path};
  }

  String _sectionKey(String section, bool isSkill) => switch (section) {
    ProposalSection.identity => isSkill ? 'name' : 'identity',
    _ when section.startsWith('skill:') || section.startsWith('remove:') =>
      'skills',
    _ => section,
  };

  // Only competing changes to the same field need the user's choice.
  bool _hasConflict(
    Object? base,
    Object? proposed,
    Object? current, {
    bool basePresent = true,
    bool proposedPresent = true,
    bool currentPresent = true,
  }) {
    // An explicit null means model default; an absent key means deletion.
    if ((basePresent == proposedPresent &&
            jsonEncode(base) == jsonEncode(proposed)) ||
        (basePresent == currentPresent &&
            jsonEncode(base) == jsonEncode(current)) ||
        (proposedPresent == currentPresent &&
            jsonEncode(proposed) == jsonEncode(current))) {
      return false;
    }
    if (base is Map<String, Object?> &&
        proposed is Map<String, Object?> &&
        current is Map<String, Object?>) {
      return {...base.keys, ...proposed.keys, ...current.keys}.any(
        (key) => _hasConflict(
          base[key],
          proposed[key],
          current[key],
          basePresent: base.containsKey(key),
          proposedPresent: proposed.containsKey(key),
          currentPresent: current.containsKey(key),
        ),
      );
    }
    return true;
  }

  Set<String> checkedSections(ProposalPart p) {
    final conflicts = conflictsOf(p);
    final checked = _checkedSections.putIfAbsent(
      p.id,
      () => sectionsOf(p).toSet()
        ..removeAll(conflicts)
        ..removeAll(p.rejectedSections),
    );
    checked.removeAll(conflicts.difference(_seenConflicts[p.id] ?? const {}));
    _seenConflicts[p.id] = conflicts;
    // Not a server deleted from this device since: its row is gone
    // (REG-276.23 A). Its tick is kept for an Undo of the delete.
    return {
      for (final section in checked)
        if (!section.startsWith('server:') || _serverHere(section.substring(7)))
          section,
    };
  }

  void setSectionChecked(ProposalPart p, String key, bool checked) {
    checkedSections(p);
    final selected = _checkedSections[p.id]!;
    checked ? selected.add(key) : selected.remove(key);
    final latest = state.messages
        .expand((m) => m.proposals)
        .where((proposal) => proposal.id == p.id)
        .firstOrNull;
    if (latest == null) return;
    final rejected = latest.rejectedSections.toSet();
    checked ? rejected.remove(key) : rejected.add(key);
    state = state.copyWith(
      messages: [
        for (final message in state.messages)
          message.copyWith(
            proposals: [
              for (final proposal in message.proposals)
                proposal.id == p.id
                    ? proposal.withRejectedSections(rejected)
                    : proposal,
            ],
          ),
      ],
    );
    unawaited(_persistAll());
  }

  Object? _changedFields(Object? base, Object? proposed, Object? current) {
    if (jsonEncode(base) == jsonEncode(proposed)) return current;
    if (base is Map<String, Object?> &&
        proposed is Map<String, Object?> &&
        current is Map<String, Object?>) {
      final out = Map<String, Object?>.of(current);
      for (final key in base.keys) {
        if (!proposed.containsKey(key)) out.remove(key);
      }
      for (final entry in proposed.entries) {
        out[entry.key] = _changedFields(
          base[entry.key],
          entry.value,
          current[entry.key],
        );
      }
      return out;
    }
    return proposed;
  }

  /// The agent or skill a proposal is for, as `<type>:<id>`: what it
  /// deletes, or what its document names; null for one that creates.
  static String? proposalItem(ProposalPart p) {
    if (p.deletion case final d?) return '${d.type}:${d.id}';
    if (AgentSchema.formatOf(p.document) == AgentSchema.skillFormat) {
      final id = p.document['id'];
      return id is String ? 'skill:$id' : null;
    }
    final id = (p.document['agent'] as Map?)?['id'];
    return id is String ? 'agent:$id' : null;
  }

  /// Whether proposals [a] and [b] both stay open: they are for different
  /// items, made in one reply (owner, 2026-11-20, UNDO-AI.3 A) or in two
  /// (owner, 2026-11-24, REG-307 A), one that creates an item beside one
  /// for an existing item included. Two for one item supersede as before.
  /// Two that create supersede only when they create the same kind, two new
  /// agents or two new skills, as one item proposed again; a new skill and
  /// a new agent stay open beside each other (owner, 2026-11-25, AGT-54.1
  /// A).
  static bool besideEachOther(ProposalPart a, ProposalPart b) {
    final x = proposalItem(a) ?? _createdKind(a);
    final y = proposalItem(b) ?? _createdKind(b);
    return x != y;
  }

  /// What a proposal that creates an item creates, as `new:<type>`: a key
  /// no existing item's `<type>:<id>` can take.
  static String _createdKind(ProposalPart p) =>
      AgentSchema.formatOf(p.document) == AgentSchema.skillFormat
      ? 'new:skill'
      : 'new:agent';

  /// Whether [p] is a Turn on Buddy filed for an MCP server the user set
  /// up from a server card ([addServerToProposal]), not the helper's.
  static bool isTurnOn(ProposalPart p) => p.id.endsWith(_turnOnSuffix);
  static const _turnOnSuffix = 's';

  /// Whether [p] holds a document to review: a skill's, or an agent's with
  /// its `agent` map. One whose document a damaged store read as none holds
  /// neither, and has nothing to show, merge or tell the helper.
  bool hasDocument(ProposalPart p) =>
      AgentSchema.formatOf(p.document) == AgentSchema.skillFormat ||
      p.document['agent'] is Map;

  /// The document with only [checked] sections taken from the proposal; the
  /// rest stay as the target has them now — or, when CREATING, stay empty.
  /// The model is never applied.
  ///
  /// Identity is required to create anything (a name is mandatory), so it is
  /// always taken for a new agent or skill.
  Map<String, Object?> mergedDocument(ProposalPart p, Set<String> checked) {
    if (!hasDocument(p)) return const {};
    final document = editDocument(p);
    final lib = ref.read(agentLibraryProvider);
    if (AgentSchema.formatOf(p.document) == AgentSchema.skillFormat) {
      final next = AgentSchema.parseSkill(document);
      final cur = next.id == null ? null : lib.skill(next.id);
      final proposed = next.toSkill(id: cur?.id ?? '');
      // Creating starts from an empty skill, not from the proposal: an
      // unticked section must stay out.
      final base = cur ?? Skill(id: '', name: proposed.name);
      bool on(String s) =>
          checked.contains(s) || (cur == null && s == ProposalSection.identity);
      final merged = AgentSchema.emitSkill(
        base.copyWith(
          name: on(ProposalSection.identity) ? proposed.name : null,
          avatar: on(ProposalSection.identity) ? proposed.avatar : null,
          description: on(ProposalSection.identity)
              ? proposed.description
              : null,
          instructions: on(ProposalSection.instructions)
              ? proposed.instructions
              : null,
        ),
        includeId: cur != null,
      );
      return p.baseSnapshot == null || cur == null
          ? merged
          : _changedFields(p.baseSnapshot, merged, AgentSchema.emitSkill(cur))!
                as Map<String, Object?>;
    }
    final a = AgentSchema.parseAgent(document);
    final body = Map<String, Object?>.of(
      document['agent']! as Map<String, Object?>,
    )..remove('model');
    final cur = _currentAgent(p);
    // Edit with AI from the editor: the helper read the editor's draft
    // without its tool servers, so the draft's `mcp:` choices, saved or not,
    // are the ones put back (REG-263 line 2). A new agent made in that
    // session is the editor's draft saved for the first time.
    final draft = state.draftAgent;
    if (cur == null) {
      // A new agent: identity always; every other section only if ticked,
      // and skill entries one by one.
      final rawSkills = body['skills'] is List
          ? body['skills']! as List
          : const <Object?>[];
      final ticked = checked.contains(ProposalSection.settings)
          ? body['settings']
          : null;
      final chosen = {
        for (final e in proposedServers(p.document).entries)
          if (checked.contains(ProposalSection.server(e.key)) &&
              _serverHere(e.key))
            e.key: e.value,
      };
      final settings = _withServers(
        draft == null || lib.agent(draft.id) != null
            ? ticked
            : AgentSchema.keepToolServers(ticked, draft.settings),
        chosen,
      );
      return {
        'format': AgentSchema.agentFormat,
        'agent': {
          'identity': body['identity'],
          if (body.containsKey('surface')) 'surface': body['surface'],
          if (checked.contains(ProposalSection.instructions))
            'instructions': body['instructions'],
          if (checked.contains(ProposalSection.settings) || settings != null)
            'settings': settings,
          'skills': [
            for (var i = 0; i < a.skills.length && i < rawSkills.length; i++)
              if (checked.contains(ProposalSection.skill(i))) rawSkills[i],
          ],
        },
      };
    }
    // Compared without tool servers, as the helper read it; the agent's
    // own `mcp:` ids (the editor draft's, when it is this agent) are put
    // back below, whatever the proposal says.
    final curDoc =
        AgentSchema.withoutToolServers(
              AgentSchema.emitAgent(
                cur,
                skills: lib.skillsById,
                includeModel: false,
              ),
            )['agent']!
            as Map<String, Object?>;
    final original = p.baseSnapshot?['agent'] as Map<String, Object?>?;
    Object? selectedField(String section, String key) =>
        checked.contains(section)
        ? original == null
              ? body[key]
              : _changedFields(original[key], body[key], curDoc[key])
        : curDoc[key];
    final out = <String, Object?>{
      'id': cur.id,
      'surface': cur.surface.name,
      'identity': selectedField(ProposalSection.identity, 'identity'),
      'instructions': selectedField(
        ProposalSection.instructions,
        'instructions',
      ),
      'settings': _withServers(
        AgentSchema.keepToolServers(
          selectedField(ProposalSection.settings, 'settings'),
          draft != null && draft.id == cur.id ? draft.settings : cur.settings,
        ),
        {
          for (final e in proposedServers(p.document).entries)
            if (checked.contains(ProposalSection.server(e.key)) &&
                _serverHere(e.key))
              e.key: e.value,
        },
      ),
    };
    final rawSkills = body['skills'] is List
        ? body['skills']! as List
        : const <Object?>[];
    final skills = <Object?>[];
    final kept = <String>{};
    // Existing skills the proposal keeps, or removes but the user unticked.
    for (final id in cur.skillIds) {
      final stays = a.skills.any((e) => e.refId == id);
      if (stays || !checked.contains(ProposalSection.removal(id))) {
        skills.add({'ref': id});
        kept.add(id);
      }
    }
    // Additions the user ticked, in the proposal's order.
    for (var i = 0; i < a.skills.length; i++) {
      final e = a.skills[i];
      if (e.refId != null && kept.contains(e.refId)) continue;
      if (checked.contains(ProposalSection.skill(i))) skills.add(rawSkills[i]);
    }
    out['skills'] = skills;
    return {'format': AgentSchema.agentFormat, 'agent': out};
  }

  /// Fills omitted edit keys from the library for both the diff and Apply.
  Map<String, Object?> editDocument(ProposalPart proposal) {
    final document = proposal.document;
    if (!hasDocument(proposal)) return document;
    final library = ref.read(agentLibraryProvider);
    if (AgentSchema.formatOf(document) == AgentSchema.skillFormat) {
      final current = library.skill(AgentSchema.parseSkill(document).id);
      return proposal.baseSnapshot != null
          ? {...proposal.baseSnapshot!, ...document}
          : current == null
          ? document
          : {...AgentSchema.emitSkill(current), ...document};
    }
    final current = _currentAgent(proposal);
    if (current == null && proposal.baseSnapshot == null) return document;
    final base =
        (proposal.baseSnapshot ??
                AgentSchema.withoutToolServers(
                  AgentSchema.emitAgent(current!, skills: library.skillsById),
                ))['agent']!
            as Map<String, Object?>;
    final body = document['agent']! as Map<String, Object?>;
    return {
      ...document,
      'agent': {
        ...base,
        ...body,
        for (final key in ['identity', 'settings'])
          if (body[key] is Map<String, Object?>)
            key: _mergeEditMap(
              base[key]! as Map<String, Object?>,
              body[key]! as Map<String, Object?>,
            ),
      },
    };
  }

  Map<String, Object?> _mergeEditMap(
    Map<String, Object?> current,
    Map<String, Object?> proposed,
  ) {
    if (proposed.isEmpty) return proposed;
    return {
      ...current,
      for (final entry in proposed.entries)
        entry.key:
            entry.value is Map<String, Object?> &&
                current[entry.key] is Map<String, Object?>
            ? _mergeEditMap(
                current[entry.key]! as Map<String, Object?>,
                entry.value! as Map<String, Object?>,
              )
            : entry.value,
    };
  }

  /// Saves the checked parts through the loader in one transaction, with an
  /// `ai` revision; the agent is usable in chat at once (design §7.2).
  /// [onSaved] gets the saved agent or skill as soon as it is saved, before
  /// the outcome is recorded, whether or not the screen is still open: the
  /// editor that opened the Workshop learns what it made (AGT-59 line 6).
  Future<bool> apply(
    ProposalPart p,
    Set<String> checked, {
    void Function(Object saved)? onSaved,
  }) async {
    if (p.state != ProposalState.open) return false;
    if (targetDeleted(p)) {
      state = state.copyWith(applyError: [_targetDeletedIssue(p)]);
      return false;
    }
    if (p.deletion case final d?) return _applyDeletion(p, d);
    // Versions shows it as the request the proposal answered (AGT-47 line
    // 5): the one just before the reply that holds it, not a later one.
    final messages = state.messages;
    final at = messages.indexWhere(
      (m) => m.allVersions.any((v) => v.proposals.any((x) => x.id == p.id)),
    );
    final u = messages.lastIndexWhere(
      (m) => m.role == Role.user,
      at < 0 ? messages.length - 1 : at,
    );
    final note = u < 0 ? '' : messages[u].text;
    final doc = mergedDocument(p, checked);
    // The save always completes once started; what follows it belongs to
    // the session it was started in, which the user may leave meanwhile.
    final turn = _session;
    final sessionId = state.sessionId;
    // Read now: the screen may close (disposing this controller) while the
    // save runs, and the outcome must still be recorded.
    final sessions = _sessions;
    final replies = _replies;
    final registry = ref.read(agentRegistryProvider.notifier);
    final loader = _loader;
    final repo = ref.read(agentRepoProvider);
    // Until it is recorded, a reopen of this session waits for it.
    final pending = ref.read(_pendingAppliesProvider);
    final recorded = Completer<void>();
    if (sessionId != null) pending.add(sessionId, recorded.future);
    final WorkshopTarget target;
    final AppliedChange change;
    try {
      try {
        if (AgentSchema.formatOf(doc) == AgentSchema.skillFormat) {
          final id = doc['id'] as String?;
          final base = await applyBase('skill', id);
          final saved = await loader.applySkillDocument(
            doc,
            source: RevisionSource.ai,
            targetId: id,
            note: note,
            mode: CheckMode.editor,
            origin: AgentOrigin.ai,
          );
          target = WorkshopTarget('skill', saved.id);
          onSaved?.call(saved);
          change = await _changeOf(base, saved, repo);
        } else {
          final id = (doc['agent']! as Map)['id'] as String?;
          final base = await applyBase('agent', id);
          final saved = await loader.applyAgentDocument(
            doc,
            source: RevisionSource.ai,
            targetId: id,
            note: note,
            mode: CheckMode.editor,
            origin: AgentOrigin.ai,
          );
          target = WorkshopTarget('agent', saved.id);
          onSaved?.call(saved);
          change = await _changeOf(base, saved, repo);
        }
      } on AgentLoadException catch (e) {
        if (_owns(turn)) {
          state = state.copyWith(applyError: e.issues);
        }
        return false;
      } catch (error, stack) {
        // Anything else (a full disk, a locked database): Apply comes back
        // and says so, as the editors do (AGT-59 line 1).
        if (_owns(turn)) {
          Report.error(
            ref,
            'workshop',
            _l10n.agentSaveFailed(_l10n.errorGeneral),
            error: error,
            stack: stack,
          );
        } else {
          AppLog.error('workshop', 'apply failed', error, stack);
        }
        return false;
      }
      // Into the stored session at once, wherever the user is by now: a
      // reopen reads it from there, and an ID-less proposal must not be
      // offered for a second Apply. Waiting for the registry first left a
      // window in which leaving the session lost the outcome.
      if (sessionId != null) {
        await sessions.updateTarget(sessionId, target.encode());
        await replies.markApplied(sessions, sessionId, p.id, change);
      }
      await registry.refresh();
    } finally {
      if (sessionId != null) pending.remove(sessionId, recorded.future);
      recorded.complete();
    }
    // Left the session or closed the screen: the stored session already
    // says so, and reopening it waits for that.
    if (!_owns(turn)) return true;
    _setTarget(target);
    _setProposalState(p.id, ProposalState.applied, applied: change);
    // The saved version is now the truth: later turns read it, not the
    // editor draft the session was opened with.
    state = state.copyWith(clearApplyError: true, clearDrafts: true);
    _draftBaseSnapshot = null;
    _draftBaseVersion = null;
    return true;
  }

  /// Applies [p], which deletes [d] (owner, 2026-11-20, UNDO-AI.2 A): the
  /// agent or skill goes as Settings' Delete takes it, hidden at once and
  /// deleted when its eight-second Undo closes; an agent takes along the
  /// skills it brought ([broughtSkills]), under the same Undo. The proposal
  /// reads Applied, and open again when that Undo brings the item back. It
  /// keeps no record: that Undo is how a deletion is taken back, so Undo
  /// under its reply finds nothing the round applied to ask about.
  Future<bool> _applyDeletion(
    ProposalPart p,
    ({String type, String id}) d,
  ) async {
    final sessionId = state.sessionId;
    final turn = _session;
    final registry = ref.read(agentRegistryProvider.notifier);
    // The replies and the sessions outlive this screen, as the toast's Undo
    // may.
    final replies = _replies;
    final sessions = _sessions;
    void reopen() {
      if (sessionId == null) {
        if (_owns(turn)) _setProposalState(p.id, ProposalState.open);
        return;
      }
      // It opens again wherever the session is: on this screen, on another
      // that shows it now (the Workshop closed and opened again), and where
      // it is stored, as the user may have left it (REG-309 line 9).
      unawaited(replies.markReopened(sessions, sessionId, p.id));
    }

    if (d.type == 'skill') {
      registry.removeSkill(d.id, onRestore: reopen);
    } else {
      registry.removeAgent(
        d.id,
        skills: [for (final s in broughtSkills(p)) s.id],
        onRestore: reopen,
      );
    }
    _setProposalState(p.id, ProposalState.applied);
    state = state.copyWith(clearApplyError: true);
    if (sessionId != null) {
      await _replies.markApplied(_sessions, sessionId, p.id, null);
    }
    return true;
  }

  /// Why a proposal whose target was deleted can't be applied, as the helper
  /// is told it.
  static CheckIssue _targetDeletedIssue(ProposalPart p) => CheckIssue(
    AgentSchema.formatOf(p.document) == AgentSchema.skillFormat
        ? 'id'
        : 'agent.id',
    'The target was deleted. Propose a new item or choose an existing id.',
  );

  /// Whether the proposal tried to set the model (dropped, with a note).
  bool proposedModel(ProposalPart p) =>
      (p.document['agent'] as Map?)?.containsKey('model') ?? false;

  /// Selected inline skills for the editor, still unsaved. The temporary ids
  /// match [editorDraft]'s links; Save replaces them with library ids in the
  /// loader's agent-and-skills transaction.
  List<Skill> editorNewSkills(ProposalPart p, Set<String> checked) {
    final doc = _editorDocument(p, checked);
    if (AgentSchema.formatOf(doc) == AgentSchema.skillFormat) return const [];
    final parsed = AgentSchema.parseAgent(doc);
    return [
      for (var i = 0; i < parsed.skills.length; i++)
        if (parsed.skills[i].inline != null)
          parsed.skills[i].inline!.toSkill(id: _editorSkillId(p, i)),
    ];
  }

  String _editorSkillId(ProposalPart p, int index) => '${p.id}:new:$index';

  Map<String, Object?> _editorDocument(ProposalPart p, Set<String> checked) {
    if (!targetDeleted(p)) return mergedDocument(p, checked);
    // A deleted target is rebuilt from the whole proposal, not just the diff's
    // visible sections: unchanged instructions/settings and kept skills matter
    // too. Drop the old identity and the helper's model as for any new draft.
    final doc = editDocument(p);
    if (AgentSchema.formatOf(doc) == AgentSchema.skillFormat) {
      return Map<String, Object?>.of(doc)..remove('id');
    }
    return {
      ...doc,
      'agent': Map<String, Object?>.of(doc['agent']! as Map<String, Object?>)
        ..remove('id')
        ..remove('model'),
    };
  }

  /// The agent or skill the proposal would produce, unsaved, for "Open in
  /// editor".
  Object editorDraft(ProposalPart p, Set<String> checked) {
    final doc = _editorDocument(p, checked);
    final lib = ref.read(agentLibraryProvider);
    if (AgentSchema.formatOf(doc) == AgentSchema.skillFormat) {
      final id = doc['id'] as String?;
      return AgentSchema.parseSkill(doc).toSkill(
        id: id ?? 'sk${DateTime.now().microsecondsSinceEpoch}',
        base: id == null ? null : lib.skill(id),
      );
    }
    final parsed = AgentSchema.parseAgent(doc);
    final id = parsed.id;
    final base = id == null ? null : lib.agent(id);
    return parsed.toAgent(
      id: id ?? 'ag${DateTime.now().microsecondsSinceEpoch}',
      skillIds: [
        for (var i = 0; i < parsed.skills.length; i++)
          parsed.skills[i].refId ?? _editorSkillId(p, i),
      ],
      base: base,
    );
  }

  /// [saved] is what the editor opened from [proposal] saved; [base] what
  /// [applyBase] read when it opened, so Undo of the round takes the save
  /// back as it does an Apply (REG-267 line 18).
  Future<void> editorSaved(
    ProposalPart proposal,
    Object saved, {
    String? sessionId,
    ApplyBase? base,
  }) async {
    final target = saved is Skill
        ? WorkshopTarget('skill', saved.id)
        : WorkshopTarget('agent', (saved as Agent).id);
    final change = base == null
        ? null
        : await _changeOf(base, saved, ref.read(agentRepoProvider));
    sessionId ??= state.sessionId;
    if (sessionId != null) {
      final sessions = _sessions;
      final replies = _replies;
      await sessions.updateTarget(sessionId, target.encode());
      await replies.markApplied(sessions, sessionId, proposal.id, change);
    }
    if (state.sessionId == sessionId) {
      _setTarget(target);
      _setProposalState(proposal.id, ProposalState.applied, applied: change);
      state = state.copyWith(clearDrafts: true);
      _draftBaseSnapshot = null;
      _draftBaseVersion = null;
    }
  }

  /// What an Apply to [id] of [type] (`agent` or `skill`; a null or unknown
  /// [id] creates one) replaces, read just before it saves: the saved
  /// version as its revision snapshot, the library's skills and the
  /// session's target (REG-267 line 18).
  Future<ApplyBase> applyBase(String type, String? id) async {
    final repo = ref.read(agentRepoProvider);
    final target = state.target?.encode();
    final skills = {for (final s in await repo.allSkills()) s.id: s};
    final Map<String, Object?>? before;
    if (type == 'skill') {
      final skill = skills[id];
      before = skill == null ? null : AgentSchema.emitSkill(skill);
    } else {
      final agent = id == null ? null : await repo.byId(id);
      before = agent == null
          ? null
          : AgentLoader.revisionSnapshot(agent, skills: skills);
    }
    return (before: before, skillIds: skills.keys.toSet(), target: target);
  }

  /// Revision content already excludes row order; skill dates are metadata,
  /// not hand edits. Retain exact model pins and skill identities.
  static Map<String, Object?> _undoContent(Object item) {
    if (item is Agent) return AgentLoader.revisionSnapshot(item);
    final doc = AgentSchema.emitSkill(item as Skill);
    doc.remove('updatedAt');
    doc.remove('createdAt');
    return doc;
  }

  /// What saving [saved] over [base] changed, for Undo of the round: the
  /// version it replaced, the skills its agent brought, what it saved to
  /// the item and to the skills it links, and which agents linked those
  /// skills (owner, 2026-11-20, UNDO-AI A2, UNDO-AI.2 A); and the session's
  /// target before it, for the page's own item.
  static Future<AppliedChange> _changeOf(
    ApplyBase base,
    Object saved,
    AgentRepo repo,
  ) async {
    final skills = await repo.allSkills();
    final agents = await repo.all();
    // The editor returns its draft, not the row carrying the saved timestamp.
    final id = saved is Skill ? saved.id : (saved as Agent).id;
    saved = saved is Skill
        ? skills.firstWhere((s) => s.id == id)
        : agents.firstWhere((a) => a.id == id);
    final created = saved is Agent
        ? [
            for (final id in saved.skillIds)
              if (!base.skillIds.contains(id)) id,
          ]
        : <String>[];
    final tracked = {
      if (saved is Skill) saved.id,
      if (saved is Agent) ...saved.skillIds,
    };
    return AppliedChange(
      targetType: saved is Skill ? 'skill' : 'agent',
      targetId: saved is Skill ? saved.id : (saved as Agent).id,
      before: base.before,
      createdSkillIds: created,
      targetBefore: base.target,
      at: DateTime.now().millisecondsSinceEpoch,
      skillUsers: {
        for (final id in tracked)
          id: [
            for (final a in agents)
              if (a.skillIds.contains(id)) a.id,
          ],
      },
      savedContent: {
        '${saved is Skill ? 'skill' : 'agent'}:$id': _undoContent(saved),
        for (final s in skills)
          if (tracked.contains(s.id)) 'skill:${s.id}': _undoContent(s),
      },
    );
  }
}

/// The server remembers reads across turns, but its tool handles belong to the
/// reply that exposed them: a late dispatch from a stopped reply does nothing,
/// and a proposal is filed with the reply whose call made it, never a newer one.
class _WorkshopTurnTool implements BuddyTool {
  _WorkshopTurnTool(this._tool, this._reply);
  final BuddyTool _tool;
  final _WorkshopReply _reply;

  @override
  String get name => _tool.name;
  @override
  ToolNetwork get network => _tool.network;
  @override
  ToolSpec spec(ToolContext context) => _tool.spec(context);
  @override
  Future<ToolResult> run(Map<String, dynamic> input, ToolContext context) {
    return runZoned(
      () => _tool.run(
        input,
        ToolContext(
          round: context.round,
          isCancelled: () =>
              !_reply.live || (context.isCancelled?.call() ?? false),
        ),
      ),
      zoneValues: {_WorkshopReply._zone: _reply},
    );
  }
}

final workshopControllerProvider =
    NotifierProvider.autoDispose<WorkshopController, WorkshopState>(
      WorkshopController.new,
    );

/// The Workshop's replies still on their way, by session ([_WorkshopReplies]).
/// Kept alive apart from the controllers, which are disposed with their
/// screens, so a reply outlives the screen it was sent from.
final _workshopRepliesProvider = Provider<_WorkshopReplies>((ref) {
  final replies = _WorkshopReplies(ref);
  // Deleting a session stops its replies, wherever they are shown.
  final removals = ref.read(workshopSessionRemovalsProvider.notifier);
  removals.owners[replies] = replies._stopForRemoval;
  // On a phone, replies keep Buddy running in the background as Chat's do
  // (owner, 2026-11-10, AGT-33.2): saved as they stand when Buddy goes to
  // the background, and saved and stopped when the OS's time runs out.
  final background = ref.read(streamBackgroundCoordinatorProvider);
  final paused = background.backgrounded.listen((_) => replies._checkpoint());
  final expired = background.expired.listen(
    (_) => replies._checkpoint(interrupt: true),
  );
  ref.onDispose(() {
    removals.owners.remove(replies);
    unawaited(paused.cancel());
    unawaited(expired.cancel());
    replies._dispose();
  });
  return replies;
});

/// Apply/Undo writes whose outcome is not yet recorded in their session.
///
/// Kept alive apart from the controller, which is disposed with the screen:
/// an Apply or Undo started before the screen closed still records its outcome.
/// [WorkshopController.open] waits rather than reading an earlier session,
/// and Undo waits so it reads the round as recorded (UNC-365).
final _pendingAppliesProvider = Provider<_PendingApplies>(
  (ref) => _PendingApplies(),
);

class _PendingApplies {
  final _bySession = <String, Set<Future<void>>>{};

  void add(String sessionId, Future<void> recorded) =>
      (_bySession[sessionId] ??= {}).add(recorded);

  void remove(String sessionId, Future<void> recorded) {
    final pending = _bySession[sessionId];
    if (pending == null) return;
    pending.remove(recorded);
    if (pending.isEmpty) _bySession.remove(sessionId);
  }

  /// Whether an Apply or Undo in [sessionId] is still being recorded.
  bool busy(String sessionId) => _bySession.containsKey(sessionId);

  /// Waits for this session's Applies and Undos to be recorded.
  Future<void> settled(String sessionId) =>
      Future.wait({...?_bySession[sessionId]});

  /// Waits for every session's.
  Future<void> settledAll() =>
      Future.wait({for (final s in _bySession.values) ...s});
}

/// Waits until every Workshop Apply or Undo still saving has been recorded,
/// in whichever session: an editor whose Edit with AI was closed while its
/// Apply saved reads the library after that save, not before (AGT-59
/// line 6).
Future<void> workshopAppliesSettled(WidgetRef ref) =>
    ref.read(_pendingAppliesProvider).settledAll();

/// Bumped (by invalidation) when a session's title is generated, so the
/// Workshop session list re-reads it.
final workshopSessionsTitleTickProvider = Provider<int>((ref) => 0);
