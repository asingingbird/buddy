/// Tools Buddy's maintainers reviewed as read-only, per gallery entry
/// (MCP_PLAN §12, decision 3).
///
/// Code only: never read from the database or a backup, so nothing a user
/// restores or a server sends can mark a tool read-only. A server's own
/// `readOnlyHint` never counts (the spec calls annotations untrusted). A
/// reviewed tool is still pinned by its definition hash: a changed tool is not
/// offered at all until the user reviews it.
///
/// A server's gallery id alone doesn't count either: a backup carries it, so
/// an edited file could name `context7` for any address. The review holds
/// only where the server is the entry's own endpoint
/// ([McpGalleryEntry.servesAt]).
library;

import '../../data/repos/mcp_server_repo.dart';
import '../../domain/llm/tool_approval_policy.dart';
import 'mcp_gallery.dart';
import 'mcp_tool_source.dart';

const Map<String, Set<String>> _reviewedReadOnly = {
  // Checked live on 2026-11-14 (tools/list, Context7 4.7.0): both look up
  // public library documentation and change nothing.
  'context7': {'resolve-library-id', 'query-docs'},
  // From GitHub's documented tool list (github/github-mcp-server README,
  // read 2026-11-14; not checked live, as that needs a token): only the
  // tools whose names and docs are reads (get_*, list_*, search_*). Tools
  // that read under another name (issue_read, pull_request_read,
  // actions_get…) start as Always ask until one is reviewed live.
  'github': {
    'get_code_quality_finding',
    'get_code_scanning_alert',
    'get_commit',
    'get_copilot_space',
    'get_dependabot_alert',
    'get_discussion',
    'get_discussion_comments',
    'get_file_contents',
    'get_gist',
    'get_global_security_advisory',
    'get_job_logs',
    'get_label',
    'get_latest_release',
    'get_me',
    'get_notification_details',
    'get_release_by_tag',
    'get_repository_tree',
    'get_secret_scanning_alert',
    'get_tag',
    'get_team_members',
    'get_teams',
    'list_branches',
    'list_code_scanning_alerts',
    'list_commits',
    'list_copilot_spaces',
    'list_dependabot_alerts',
    'list_discussion_categories',
    'list_discussions',
    'list_gists',
    'list_global_security_advisories',
    'list_issue_fields',
    'list_issue_types',
    'list_issues',
    'list_label',
    'list_notifications',
    'list_org_repository_security_advisories',
    'list_pull_requests',
    'list_releases',
    'list_repository_collaborators',
    'list_repository_security_advisories',
    'list_starred_repositories',
    'list_tags',
    'search_code',
    'search_commits',
    'search_issues',
    'search_orgs',
    'search_pull_requests',
    'search_repositories',
    'search_users',
  },
};

/// Whether [server] is a gallery entry as Buddy's maintainers reviewed it:
/// it came from a gallery entry, is still that entry's endpoint, and sends
/// its secret the entry's way (Context7: no key, or its optional bearer key;
/// nothing else). Custom servers are not; their tool definitions are text
/// nobody reviewed (UNC-285, owner, 2026-11-15).
bool mcpFromGallery(McpServerConfig server) {
  final entry = mcpGalleryEntry(server.galleryId);
  return entry != null &&
      entry.allowsAuth(server.authKind) &&
      entry.servesAt(server.url);
}

/// Whether [toolName] of [server] was reviewed as read-only: the server is
/// [mcpFromGallery] and the tool is on the entry's reviewed list. Custom
/// servers have none.
bool mcpReviewedReadOnly(McpServerConfig server, String toolName) =>
    mcpFromGallery(server) &&
    (_reviewedReadOnly[server.galleryId]?.contains(toolName) ?? false);

/// The choices for [tools], just listed from [server] (setup's Connect, a
/// built-in server's first use): every tool on, Always allow for those
/// reviewed as read-only ([mcpReviewedReadOnly]), Always ask for the rest
/// (MCP_PLAN §12, decision 3; owner, 2026-11-15).
Map<String, McpToolPolicy> mcpDefaultToolPolicy(
  McpServerConfig server,
  List<McpToolInfo> tools,
) => {
  for (final t in tools)
    t.name: t.policy(
      on: true,
      approval: mcpReviewedReadOnly(server, t.name)
          ? ToolApprovalPolicy.alwaysAllow
          : ToolApprovalPolicy.alwaysAsk,
    ),
};
