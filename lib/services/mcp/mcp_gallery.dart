import '../../data/repos/mcp_server_repo.dart';

/// A server Buddy comes with (MCP_PLAN §12 and the owner's later calls:
/// Context7, then GitHub). Each is always listed, as one server, and never
/// added or deleted: Add makes custom servers only (owner, 2026-11-21).
/// Its words (purpose, what leaves the device, setup help) are in the app's
/// strings, by [id].
class McpGalleryEntry {
  const McpGalleryEntry({
    required this.id,
    required this.title,
    required this.url,
    required this.company,
    this.readOnlyUrl,
    this.authKind = McpAuthKind.none,
    this.headerName,
    this.optionalKeyAuth,
    this.helpUrl,
  });

  /// `McpServerConfig.galleryId`, and the key of its reviewed read-only tools
  /// (`mcpReviewedReadOnly`).
  final String id;
  final String title;
  final String url;

  /// Who runs [url], for the data notice.
  final String company;

  /// The vendor's read-only endpoint, where it has one.
  final String? readOnlyUrl;
  final McpAuthKind authKind;
  final String? headerName;

  /// How an optional API key is sent, for an entry that works without one
  /// ([authKind] none) and takes a key for more (Context7's rate limits).
  final McpAuthKind? optionalKeyAuth;

  /// Where the user gets the token or key, or enables the API.
  final Uri? helpUrl;

  String get host => Uri.parse(url).host;

  bool get needsSecret => authKind != McpAuthKind.none;

  /// Whether a server of this entry may send its secret as [kind]: the
  /// entry's own auth, or its optional key's.
  bool allowsAuth(McpAuthKind kind) =>
      kind == authKind || kind == optionalKeyAuth;

  /// Whether [serverUrl] is this entry's endpoint ([url], or [readOnlyUrl]):
  /// the same scheme, host, port and path (a trailing slash aside), with no
  /// query or fragment.
  bool servesAt(String serverUrl) =>
      _at(serverUrl, url) ||
      (readOnlyUrl != null && _at(serverUrl, readOnlyUrl!));

  /// Whether [serverUrl] is this entry's [readOnlyUrl], compared as
  /// [servesAt] compares; false for an entry without one.
  bool readOnlyAt(String serverUrl) =>
      readOnlyUrl != null && _at(serverUrl, readOnlyUrl!);

  static bool _at(String serverUrl, String endpoint) {
    final server = Uri.tryParse(serverUrl.trim());
    if (server == null || server.hasQuery || server.hasFragment) return false;
    final e = Uri.parse(endpoint);
    String path(Uri u) =>
        u.path.endsWith('/') ? u.path.substring(0, u.path.length - 1) : u.path;
    return server.scheme == e.scheme &&
        server.host == e.host &&
        server.port == e.port &&
        server.userInfo.isEmpty &&
        path(server) == path(e);
  }

  /// The built-in server before anything of it is stored: under this
  /// entry's [id], at its read-only address where it has one (as setup
  /// started), with no key and no tool chosen. Listed first, as if created
  /// at the epoch. Stored once it is set up or given a key.
  McpServerConfig unsaved() => McpServerConfig(
    id: id,
    title: title,
    url: readOnlyUrl ?? url,
    authKind: authKind,
    headerName: headerName,
    galleryId: id,
    createdAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    builtIn: true,
  );

  /// A new server from this entry, before its tools are chosen; [withKey] for
  /// an entry whose key is optional, when the user entered one.
  McpServerConfig draft({
    bool readOnly = false,
    bool withKey = false,
    DateTime? now,
  }) => McpServerConfig(
    id: McpServerConfig.newId(),
    title: title,
    url: readOnly ? readOnlyUrl ?? url : url,
    authKind: withKey ? optionalKeyAuth ?? authKind : authKind,
    headerName: headerName,
    galleryId: id,
    createdAt: now ?? DateTime.now(),
  );
}

/// Context7 (Upstash): library documentation; keyless (checked live on
/// 2026-11-14, r49 core log), or with an API key for higher rate limits, sent
/// as `Authorization: Bearer <key>` (upstash/context7 README "Installation"
/// and context7.com/docs/resources/all-clients, "pass your API key via the
/// `Authorization: Bearer YOUR_API_KEY` header", read 2026-11-14).
final mcpContext7 = McpGalleryEntry(
  id: 'context7',
  title: 'Context7',
  url: 'https://mcp.context7.com/mcp',
  company: 'Upstash',
  optionalKeyAuth: McpAuthKind.bearer,
  helpUrl: Uri.parse('https://context7.com/dashboard?tab=settings'),
);

/// GitHub's remote server (github/github-mcp-server, docs/remote-server.md):
/// a personal access token as a bearer token; `/readonly` offers only its
/// read tools.
final mcpGitHub = McpGalleryEntry(
  id: 'github',
  title: 'GitHub',
  url: 'https://api.githubcopilot.com/mcp/',
  readOnlyUrl: 'https://api.githubcopilot.com/mcp/readonly',
  company: 'GitHub',
  authKind: McpAuthKind.bearer,
  helpUrl: Uri.parse('https://github.com/settings/personal-access-tokens/new'),
);

/// The built-in servers, in the order they are listed.
final mcpGallery = [mcpContext7, mcpGitHub];

/// The entry [id] names; null for a custom server or an unknown id.
McpGalleryEntry? mcpGalleryEntry(String? id) =>
    mcpGallery.where((e) => e.id == id).firstOrNull;

/// The servers Buddy lists, from [stored] (oldest first): the built-in ones
/// first, in [mcpGallery]'s order, then the others as stored. An entry's
/// built-in server is the oldest stored server of that entry at the entry's
/// own address (one added before they were built in, or set up since);
/// with none, the entry's [McpGalleryEntry.unsaved] row, unless a stored
/// server already has its id. Another stored server of the same entry (an
/// earlier second one, a backup's) is listed as any other.
List<McpServerConfig> mcpWithBuiltIns(List<McpServerConfig> stored) {
  final builtIns = <McpServerConfig>[];
  final taken = <String>{};
  for (final entry in mcpGallery) {
    final own = stored
        .where((s) => s.galleryId == entry.id && entry.servesAt(s.url))
        .firstOrNull;
    if (own != null) {
      taken.add(own.id);
      builtIns.add(
        McpServerConfig(
          id: own.id,
          title: own.title,
          url: own.url,
          authKind: own.authKind,
          headerName: own.headerName,
          galleryId: own.galleryId,
          toolPolicy: own.toolPolicy,
          createdAt: own.createdAt,
          status: own.status,
          builtIn: true,
        ),
      );
    } else if (!stored.any((s) => s.id == entry.id)) {
      builtIns.add(entry.unsaved());
    }
  }
  return [
    ...builtIns,
    for (final s in stored)
      if (!taken.contains(s.id)) s,
  ];
}

/// The servers as Buddy lists them ([mcpWithBuiltIns]): what Settings,
/// a chat's and an agent's lists, the Workshop and a chat turn read. A
/// backup and a restore read the stored ones alone.
extension McpListedServers on McpServerRepo {
  /// Every server listed, the built-in ones first.
  Future<List<McpServerConfig>> listed() async => mcpWithBuiltIns(await all());

  /// [listed], again on every change.
  Stream<List<McpServerConfig>> watchListed() =>
      watchAll().map(mcpWithBuiltIns);

  /// The listed server [id]: a stored one, or a built-in one not stored yet.
  Future<McpServerConfig?> listedById(String id) async =>
      (await listed()).where((s) => s.id == id).firstOrNull;

  /// Entry [entryId]'s built-in server; null for an id that names none.
  Future<McpServerConfig?> builtIn(String entryId) async => (await listed())
      .where((s) => s.builtIn && s.galleryId == entryId)
      .firstOrNull;
}

/// Whether [server]'s address may itself be a secret: a custom server's
/// that [mcpAddressMayHoldSecret] catches, never a gallery entry's, whose
/// address is the gallery's. Share without key leaves such an address out
/// of the file (owner, 2026-11-16, request 29), and so does a backup made
/// without keys (owner, 2026-11-16, DATA-50 A).
bool mcpServerAddressMayHoldSecret(McpServerConfig server) =>
    mcpGalleryEntry(server.galleryId) == null &&
    mcpAddressMayHoldSecret(server.url);
