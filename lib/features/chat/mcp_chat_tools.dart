import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../core/log.dart';
import '../../data/attachments/image_dimensions.dart';
import '../../data/repos/agent_repo.dart';
import '../../data/repos/mcp_server_repo.dart';
import '../../domain/llm/llm.dart';
import '../../domain/search/search.dart' show Citation;
import '../../services/llm/llm_service.dart';
import '../../services/llm/tools/buddy_tool.dart';
import '../../services/mcp/mcp_images.dart';
import '../../services/mcp/mcp_server_service.dart';
import '../../services/mcp/mcp_tool_source.dart' show mcpStoppedCode;

/// The most MCP tools one turn offers (MCP_PLAN §5.0 "Budget"): every tool
/// definition costs tokens on every round, and models choose worse among
/// many. Past it, the rest are left out and the user is told.
const mcpMaxToolsPerTurn = 40;

/// The MCP tools a turn offers, and how many the cap left out.
class McpTurnTools {
  const McpTurnTools(this.tools, {this.leftOut = 0, this.total = 0});

  static const none = McpTurnTools([]);

  final List<ThirdPartyTool> tools;

  /// Tools past [mcpMaxToolsPerTurn], not offered this turn.
  final int leftOut;

  /// Every tool the chat's servers offered before the cap.
  final int total;

  /// Server id → its name, for the tool card of a declined call.
  Map<String, String> get serverTitles => {
    for (final t in tools) t.serverId: t.serverTitle,
  };
}

/// The tools of [serverIds]' servers for one turn, in the servers' order,
/// capped at [mcpMaxToolsPerTurn]. A server that fails to list its tools
/// offers none (the service logs its error type); a failure of the whole
/// lookup offers none rather than failing the turn.
Future<McpTurnTools> mcpTurnTools(
  McpServerService service,
  Iterable<String> serverIds, {
  Set<String> reserved = const {},
}) async {
  final ids = serverIds.toSet();
  if (ids.isEmpty) return McpTurnTools.none;
  final List<ThirdPartyTool> all;
  try {
    all = await service.toolsForTurn(ids, reserved: reserved);
  } on Object catch (e) {
    AppLog.warn('mcp', 'tools for turn failed (${e.runtimeType})');
    return McpTurnTools.none;
  }
  if (all.length <= mcpMaxToolsPerTurn) {
    return McpTurnTools(all, total: all.length);
  }
  return McpTurnTools(
    all.take(mcpMaxToolsPerTurn).toList(),
    leftOut: all.length - mcpMaxToolsPerTurn,
    total: all.length,
  );
}

/// The tool-step card's row for [e], or null for Buddy's own tools. An
/// image whose header gives a size over [mcpMaxImagePixels] isn't kept and
/// counts as left out (the sheet names size and count limits). One whose size can't be
/// read (SVG, TIFF, an .ico, or not an image) isn't kept either, silently:
/// the sheet draws nothing for an unreadable image, so there's nothing to
/// say it was too large. One over [ToolStep.maxImageChars] is left to
/// [ToolStep.of], which counts it.
///
/// [afterStop]: [e] arrived after the user pressed Stop. A call that ended
/// unfinished then is Stopped, with no output: the server already had it
/// (C67-1, owner, 2026-11-15). One Stop declined while its card waited never
/// went out, and leaves no row, as before. A call that failed for one of
/// Buddy's own reasons keeps that reason ([ToolRan.failure]) in place of
/// Buddy's English text, for the details to say in the app's language
/// (C67-8).
ToolStep? mcpStepOf(
  ToolRan e,
  Map<String, String> serverTitles, {
  bool afterStop = false,
}) {
  final serverId = e.serverId;
  if (serverId == null) return null;
  final declined = !e.ok && e.detail == LlmService.toolCallDeclined;
  if (afterStop && declined) return null;
  final stopped =
      !e.ok && !declined && (afterStop || e.failure == mcpStoppedCode);
  final failure = e.ok || stopped ? null : e.failure;
  final sizes = Map<ToolImage, ImageSize>.identity();
  final images = <ToolImage>[];
  for (final image in e.images) {
    if (image.data.length > ToolStep.maxImageChars) {
      images.add(image);
      continue;
    }
    Uint8List bytes;
    try {
      bytes = base64Decode(image.data);
    } on FormatException {
      continue;
    }
    final size = imageDimensions(bytes);
    if (size == null) continue;
    sizes[image] = size;
    images.add(image);
  }
  return ToolStep.of(
    serverId: serverId,
    server: serverTitles[serverId] ?? '',
    tool: e.toolTitle ?? e.name,
    ok: e.ok,
    input: e.input,
    output: declined || stopped || failure != null
        ? ''
        : (e.output ?? e.detail),
    images: images,
    declined: declined,
    stopped: stopped,
    failure: failure,
    fits: (image) => mcpImageSizeFits(sizes[image]),
  );
}

/// One approval the loop is waiting for (MCP_PLAN §6.2): the card shows
/// [request] and completes it with the user's answer.
class PendingToolApproval {
  PendingToolApproval(this.request);

  final ToolApprovalRequest request;
  final _answer = Completer<ToolApprovalAnswer>();

  Future<ToolApprovalAnswer> get future => _answer.future;
  bool get answered => _answer.isCompleted;

  /// The first answer wins; later ones (a second tap, Stop) do nothing.
  void answer(ToolApprovalAnswer value) {
    if (!_answer.isCompleted) _answer.complete(value);
  }
}

/// The `approveTool` callback for one turn: each request is handed to [show]
/// (null again once answered), which puts the card in the reply. Stop
/// ([cancel]) answers Deny. "Allow for this reply" lasts the rest of the
/// turn only (the tool loop keeps it) and saves nothing: the next message
/// asks again (owner, 2026-11-15).
Future<ToolApprovalAnswer> Function(ToolApprovalRequest) mcpApprover({
  required LlmCancelToken cancel,
  required void Function(PendingToolApproval? pending) show,
}) => (request) async {
  final pending = PendingToolApproval(request);
  if (cancel.isCancelled) return ToolApprovalAnswer.deny;
  unawaited(
    cancel.dioToken.whenCancel.then(
      (_) => pending.answer(ToolApprovalAnswer.deny),
    ),
  );
  show(pending);
  try {
    return await pending.future;
  } finally {
    show(null);
  }
};

/// Whether a reply kept in a turn's history used web or MCP tools, so the
/// turn starts untrusted (MCP_PLAN §6.3; `ChatTurnRequest.startsUntrusted`):
/// a web search, a source (a result or a fetched page), or MCP output. A
/// page the user declined was never opened, so it counts for nothing
/// (REG-267 line 7).
bool mcpReplyUsedOutsideTools({
  List<SearchEntry> searches = const [],
  required Map<int, Citation> citations,
  required List<ToolStep> toolSteps,
}) =>
    searches.any((s) => !s.declined) ||
    citations.isNotEmpty ||
    mcpReplyHadToolOutput(toolSteps);

/// Whether a kept reply's MCP calls returned output, so `web_fetch` asks
/// from the start of the turn (`ChatTurnRequest.startsWithThirdPartyOutput`).
/// A declined call returned none, nor did one the user stopped: the model
/// got only "Stopped." (REG-267 line 7); nor one that failed in Buddy's own
/// words, which passed none of its server's text on (REG-276 line 6).
bool mcpReplyHadToolOutput(List<ToolStep> toolSteps) => toolSteps.any(
  (s) => !s.declined && !s.stopped && toolFailureQuotesServer(s.failure),
);

/// The chat's servers that a turn would use: those turned on in the chat
/// that are still added and have their address (a backup made without keys
/// may have left it out, DATA-50 A), GitHub before its token aside
/// ([McpServerConfig.awaitsKey]) unless [keySaved] says its key is there
/// (a key saved whose first listing failed, REG-312 line 5), and those in
/// [keyMissing], whose key this device lacks, as the chat's sheet shows
/// them off (REG-309 line 5; [watchMcpActiveServerIds] probes the key
/// store). On and off is the conversation's alone; Settings only lists the
/// servers (owner, 2026-11-16).
Set<String> mcpActiveServerIds(
  Set<String> chosen,
  List<McpServerConfig> servers, {
  Set<String> keyMissing = const {},
  Set<String> keySaved = const {},
}) => {
  for (final s in servers)
    if (chosen.contains(s.id) &&
        !s.needsAddress &&
        (!s.awaitsKey || keySaved.contains(s.id)) &&
        !keyMissing.contains(s.id))
      s.id,
};

/// [current] with each server [agent] sets (`mcp:<id>` true or false)
/// applied; servers it leaves unset keep the chat's choice. Null when the
/// agent sets none.
Set<String>? mcpAgentServers(Agent agent, Set<String> current) {
  var set = false;
  final next = {...current};
  for (final e in agent.settings.tools.entries) {
    final id = AgentToolIds.mcpServerId(e.key);
    if (id == null) continue;
    set = true;
    e.value ? next.add(id) : next.remove(id);
  }
  return set ? next : null;
}

/// The remembered set of servers, as stored in settings.
Set<String> mcpServerIdsFromJson(String? raw) {
  if (raw == null || raw.isEmpty) return const {};
  try {
    final list = jsonDecode(raw);
    return {
      if (list is List)
        for (final id in list)
          if (id is String) id,
    };
  } on FormatException {
    return const {};
  }
}

String mcpServerIdsToJson(Set<String> ids) => jsonEncode(ids.toList()..sort());

/// Readable value of one argument for the approval card and the step card.
String mcpArgumentText(Object? value) => switch (value) {
  null => 'null',
  String s => s,
  num() || bool() => '$value',
  _ => const JsonEncoder.withIndent('  ').convert(value),
};
