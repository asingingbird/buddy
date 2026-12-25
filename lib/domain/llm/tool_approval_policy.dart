/// When a third-party (MCP) tool asks before it runs: the user's choice per
/// tool in Settings › MCP servers (owner, 2026-11-15; MCP_PLAN §6.3).
enum ToolApprovalPolicy {
  /// Every call shows the approval card. New tools and an accepted changed
  /// tool start here.
  alwaysAsk,

  /// Runs without asking until the conversation has taken in outside content
  /// (a web page, a search result or a tool's output, in this reply or a kept
  /// earlier one); then asks, unless Buddy reviewed the tool as read-only.
  /// What a policy saved as the old "Allow automatically" became.
  askWhenRisky,

  /// Never asks, outside content or not. A gallery tool Buddy reviewed as
  /// read-only starts here.
  alwaysAllow;

  /// The policy named [name] (`ToolApprovalPolicy.name`); null for anything
  /// else, e.g. one a newer build added.
  static ToolApprovalPolicy? parse(Object? name) =>
      values.where((p) => p.name == name).firstOrNull;
}
