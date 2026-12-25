import '../../../domain/llm/llm.dart';
import '../../../domain/search/search.dart' show Citation;

/// What a tool may reach on the network, for the privacy review every tool
/// gets before it ships (design §6.2).
enum ToolNetwork {
  /// Runs entirely on the device.
  none,

  /// Talks only to a service the user configured (their search engine).
  userConfigured,

  /// Requests pages on the open web, on the model's choice.
  openWeb,

  /// Talks to an external MCP server the user added (MCP_PLAN §5.0).
  thirdParty,
}

/// What a tool knows about the turn it runs in.
class ToolContext {
  const ToolContext({this.round = 1, this.isCancelled});

  /// Whether the user stopped the turn. A tool doing slow I/O polls it (or
  /// registers on it) so Stop interrupts the tool, not just the reply.
  final bool Function()? isCancelled;

  /// 1-based tool round within the turn.
  final int round;
}

/// The result of one tool call: [text] goes to the model; [sources] are pages
/// the user should see the agent read (the chat's sources card).
class ToolResult {
  const ToolResult(
    this.text, {
    this.ok = true,
    this.summary = '',
    this.sources = const [],
    this.display,
    this.images = const [],
  }) : failure = null;

  final String text;
  final bool ok;

  /// A short, human-readable line for the chat ("Read: Example Domain").
  final String summary;
  final List<Citation> sources;

  /// [text] as the user should read it in the tool card, when the model
  /// gets it wrapped (a third-party tool's `<tool_result>`); null: [text].
  final String? display;

  /// Images the tool returned, for the tool card only.
  final List<ToolImage> images;

  /// Why the call failed, as a code (`mcpErrorCode`); null when it ran, or
  /// failed in the tool's own words.
  final String? failure;

  /// The tool could not run; [text] says why, so the model can recover.
  /// [failure] is why, as a code (`mcpErrorCode`), when it was one of
  /// Buddy's own reasons (a refused key, an HTTP error, a timeout…): the
  /// tool card says it in the app's language (C67-8).
  const ToolResult.error(
    this.text, {
    this.summary = '',
    this.display,
    this.images = const [],
    this.failure,
  }) : ok = false,
       sources = const [];
}

/// Whether a call that ended with [failure] (a [ToolResult.failure] code,
/// or null) gave the model text its server wrote: its output, an error
/// result included, or a failure that quotes the server (a JSON-RPC error's
/// message, a protocol complaint, a redirect's origin; `mcpErrorCode`'s
/// `rpc:`, `protocol` and `redirect:`). One in Buddy's own words (an HTTP
/// status, a timeout, no connection, a missing key or address, Stop) gave
/// it none, so it is no outside content (REG-276 line 6). A call the server
/// answered by asking for input (`inputRequired`) counts as its output, as
/// it did before its details named why (REG-263.31 A).
bool toolFailureQuotesServer(String? failure) =>
    failure == null ||
    failure == 'inputRequired' ||
    failure.startsWith('rpc:') ||
    failure == 'protocol' ||
    failure.startsWith('redirect:');

/// A tool a model can call, dispatched by name from the tool loop.
///
/// Catalogue tools only read: none of them changes the user's data. The
/// Workshop's `workshop` tools implement the same interface but are never
/// in the catalogue (design §6, §7.7).
abstract interface class BuddyTool {
  /// The name the model calls it by.
  String get name;
  ToolSpec spec(ToolContext ctx);
  ToolNetwork get network;
  Future<ToolResult> run(Map<String, dynamic> input, ToolContext ctx);
}

/// A tool from an external MCP server: what the approval rules and the chat's
/// tool card need (MCP_PLAN §6.3, §7).
abstract interface class ThirdPartyTool implements BuddyTool {
  /// The server's `mcp_servers.id`.
  String get serverId;

  /// The server's name, e.g. "Context7".
  String get serverTitle;

  /// The tool's name on its server (`tools/list`), the key of its policy in
  /// Settings. With [serverId] it names the tool; [name], the name the model
  /// calls it by, can go to another tool in another turn (REG-264).
  String get mcpName;

  /// The tool's title, else its MCP name.
  String get toolTitle;

  /// The user's per-tool approval policy in Settings.
  ToolApprovalPolicy get approval;

  /// Reviewed read-only by Buddy's maintainers (gallery tools only); never
  /// taken from server annotations, which the spec calls untrusted.
  bool get readOnly;

  /// The server is a gallery entry as reviewed (`mcpFromGallery`): its
  /// definitions are text Buddy's maintainers read. A Custom server's are
  /// not, so while one is offered `web_fetch` asks (UNC-285).
  bool get fromGallery;

  /// The server's own annotation: only the approval card's warning label.
  bool get destructiveHint;
}

/// The user's answer to an approval card. [allowForReply] ("Allow for this
/// reply") runs the call like [allowOnce] and lets the same tool (its server
/// and MCP name) run unasked for the rest of the reply; nothing is saved
/// (the tool loop keeps it).
enum ToolApprovalAnswer { allowOnce, allowForReply, deny }

/// One tool call waiting for the user's answer: a third-party tool's, or
/// Buddy's own `web_fetch` once the conversation holds third-party output
/// (MCP_PLAN §6.3).
class ToolApprovalRequest {
  const ToolApprovalRequest({
    required this.toolName,
    required this.toolTitle,
    required this.input,
    this.serverTitle,
    this.tool,
  });

  /// A third-party tool's call.
  ToolApprovalRequest.thirdParty(ThirdPartyTool this.tool, this.input)
    : toolName = tool.name,
      toolTitle = tool.toolTitle,
      serverTitle = tool.serverTitle;

  /// The name the model called it by (`web_fetch`, `Context7__query-docs`).
  final String toolName;

  /// The tool's title for the card (`web_fetch` for Buddy's own).
  final String toolTitle;

  /// The server's name; null for Buddy's own tools.
  final String? serverTitle;

  /// The third-party tool, for its warning label, its policy's note and
  /// "Allow for this reply"; null for Buddy's own tools.
  final ThirdPartyTool? tool;

  /// The arguments the model called the tool with (web_fetch: `{url: …}`).
  final Map<String, dynamic> input;

  /// The page a `web_fetch` call would open, or null.
  Uri? get fetchUrl {
    if (tool != null) return null;
    final url = input['url'];
    return url is String ? Uri.tryParse(url) : null;
  }
}
