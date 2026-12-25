import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart' show AssetBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/log.dart';
import '../../core/public_suffix_list.dart';
import '../../core/remote_endpoint.dart';
import '../../data/repos/mcp_server_repo.dart';
import '../../domain/llm/message.dart';
import 'mcp_gallery.dart';

/// How the Workshop shows an MCP server it suggests (request 35).
enum McpProposalTrust {
  /// A server of Buddy's gallery, at that entry's own endpoint: reviewed for
  /// this release.
  gallery,

  /// Run by the service it connects to, as far as Buddy can check: the
  /// helper says so, and the server and the page it was found on are both
  /// on that publisher's own domain, by the Public Suffix List and Buddy's
  /// own lists.
  official,

  /// Anything else: shown with the third-party security warning.
  thirdParty,
}

/// Hosting domains where anyone can have a subdomain: a server or page on
/// one says nothing about who publishes it, so it is never official. The
/// Public Suffix List's private section names most of them and thousands
/// more ([PublicSuffixList]); these stay for the platforms it lacks, and as
/// the whole check until it is read (REG-272.psl A).
const _sharedHosts = {
  'github.io',
  'githubusercontent.com',
  'gitlab.io',
  'vercel.app',
  'netlify.app',
  'pages.dev',
  'workers.dev',
  'herokuapp.com',
  'onrender.com',
  'fly.dev',
  'railway.app',
  'deno.dev',
  'glitch.me',
  'replit.app',
  'ngrok.io',
  'ngrok-free.app',
  'ngrok.app',
  'trycloudflare.com',
  'run.app',
  'appspot.com',
  'azurewebsites.net',
  'cloudfront.net',
  'amazonaws.com',
  'modelscope.cn',
  'modelscope.net',
  'smithery.ai',
  'run.tools',
  'glama.ai',
  'mcp.so',
  'hf.space',
  'web.app',
  'firebaseapp.com',
  'supabase.co',
  'ondigitalocean.app',
  'azurestaticapps.net',
  'cloudfunctions.net',
  'modal.run',
  'val.run',
  'replit.dev',
  'repl.co',
  'gitee.io',
  'surge.sh',
  'koyeb.app',
  'loca.lt',
  // Tunnels and hosted functions the review found, most of them in the
  // Public Suffix List's private section (REG-272).
  'ts.net',
  'on.aws',
  'azure-api.net',
  'azurecontainerapps.io',
  'fcapp.run',
  'blogspot.com',
  'lhr.life',
  'serveo.net',
  'pinggy.link',
  'ngrok-free.dev',
  'ngrok.dev',
  'ngrok.pizza',
  // Platforms the Public Suffix List lacks, found in the check of round 82:
  // Codespaces' forwarded ports, tunnels, wildcard-DNS names for any IP
  // address, Alibaba Cloud's buckets and functions, blogs (REG-272.psl A).
  'app.github.dev',
  'devtunnels.ms',
  'cfargotunnel.com',
  'loclx.io',
  'zrok.io',
  'sslip.io',
  'nip.io',
  'edgeone.app',
  'aliyuncs.com',
  'wordpress.com',
  'blogspot.co.uk',
};

/// Two-label public suffixes (country registries' second levels): a domain
/// that is one of these is no one publisher's. The Public Suffix List's
/// ICANN section has them all and every other registry's; these are the
/// check until it is read.
const _publicSuffixes = {
  'co.uk', 'org.uk', 'ac.uk', 'gov.uk', 'me.uk', 'ltd.uk', 'plc.uk', //
  'com.cn', 'net.cn', 'org.cn', 'gov.cn', 'edu.cn', 'ac.cn', //
  'com.hk', 'org.hk', 'net.hk', 'com.tw', 'org.tw', 'net.tw', //
  'com.au', 'net.au', 'org.au', 'co.jp', 'ne.jp', 'or.jp', 'ac.jp', //
  'co.kr', 'or.kr', 'com.br', 'net.br', 'co.in', 'net.in', 'org.in', //
  'com.sg', 'com.my', 'co.nz', 'org.nz', 'co.za', 'com.mx', 'com.tr', //
  'co.id', 'com.ph', 'com.vn', 'co.th', 'com.ar', 'co.il', 'com.sa', //
  'gov.au', 'edu.au', 'co.ua', 'com.ua', 'org.ua', 'net.ua', 'com.ru', //
  'net.ru', 'org.ru', 'eu.org',
};

bool _onDomain(String host, String domain) =>
    host == domain || host.endsWith('.$domain');

/// Buddy's own lists as rules: [_publicSuffixes] as registries', and
/// [_sharedHosts] as platforms'.
final _ownSuffixes = PublicSuffixList.of(
  registries: _publicSuffixes,
  platforms: _sharedHosts,
);

/// [host]'s registrable domain, the part one owner holds, by the Public
/// Suffix List once it is read and Buddy's own lists, whichever names the
/// longer suffix (on a tie, a platform's); and whether that suffix is a
/// platform's, where anyone can have an address. Null when [host] is
/// itself a public suffix.
({String domain, bool shared})? _site(String host) {
  final own = _ownSuffixes.suffixOf(host);
  final listed = PublicSuffixList.loadedOrNull?.suffixOf(host);
  final suffix =
      listed == null ||
          own.labels > listed.labels ||
          (own.labels == listed.labels && own.private)
      ? own
      : listed;
  final labels = host.split('.');
  if (labels.length <= suffix.labels) return null;
  return (
    domain: labels.sublist(labels.length - suffix.labels - 1).join('.'),
    shared: suffix.private,
  );
}

/// Whether [host] is on one owner's site that [domain] names: not a public
/// suffix, nor on a platform's, and [domain] is its registrable domain or a
/// name under it, never a suffix above it (`github.dev` for a Codespace on
/// `app.github.dev`) (REG-272.psl A).
bool _ownSite(String host, String domain) {
  final site = _site(host);
  return site != null && !site.shared && _onDomain(domain, site.domain);
}

/// A label that may imitate another name: punycode (`xn--`), or a name in
/// another script, which [Uri] writes %-escaped. The Public Suffix List
/// writes such names in their own script, so it can't place them either.
bool _lookAlike(String label) =>
    label.startsWith('xn--') || label.contains('%');

/// Whether [host] is an IPv4 address in any form a URL parser reads as one:
/// its last label a number, decimal, octal or `0x` hex, so `0x7f.0.0.1`
/// and `2130706433` are addresses, not names (REG-272).
bool _ipLike(String host) => RegExp(
  r'^(0x[0-9a-f]*|[0-9]+)$',
  caseSensitive: false,
).hasMatch(host.split('.').last);

/// Whether [domain] could name one publisher: a registrable name, not an IP
/// literal (in any form, [_ipLike]), a look-alike label ([_lookAlike]), a
/// public suffix or a shared host.
bool _publisherDomain(String domain) {
  final labels = domain.split('.');
  return labels.length >= 2 &&
      labels.every((l) => l.isNotEmpty && !_lookAlike(l)) &&
      !_ipLike(domain) &&
      !domain.contains(':') &&
      !_publicSuffixes.contains(domain) &&
      !_sharedHosts.any((h) => _onDomain(domain, h));
}

/// The gallery entry [p] is, if its address is one of an entry's own.
McpGalleryEntry? mcpProposalGalleryEntry(McpServerProposal p) =>
    mcpGallery.where((e) => e.servesAt(p.url)).firstOrNull;

/// How [p]'s card presents it: never more trusted than Buddy can check.
/// Official needs the server's and its page's registrable domains to be
/// the publisher's own, by the Public Suffix List: read it first
/// ([PublicSuffixList.load], [mcpPublicSuffixListProvider]); until then
/// Buddy's own lists decide alone.
McpProposalTrust mcpProposalTrust(McpServerProposal p) {
  if (mcpProposalGalleryEntry(p) != null) return McpProposalTrust.gallery;
  final domain = p.publisherDomain?.trim().toLowerCase();
  final server = Uri.tryParse(p.url)?.host.toLowerCase() ?? '';
  final source = Uri.tryParse(p.sourceUrl)?.host.toLowerCase() ?? '';
  if (!p.official ||
      domain == null ||
      !_publisherDomain(domain) ||
      server.split('.').any(_lookAlike) ||
      !_onDomain(server, domain) ||
      !_onDomain(source, domain) ||
      !_ownSite(server, domain) ||
      !_ownSite(source, domain)) {
    return McpProposalTrust.thirdParty;
  }
  return McpProposalTrust.official;
}

/// Reads the Public Suffix List for [mcpProposalTrust], once: null when the
/// bundled list couldn't be read, and Buddy's own lists then decide alone.
/// [bundle] is a test's, as [PublicSuffixList.load]'s.
Future<PublicSuffixList?> mcpReadPublicSuffixList({
  @visibleForTesting AssetBundle? bundle,
}) async {
  try {
    return await PublicSuffixList.load(bundle: bundle);
  } on Object catch (e) {
    AppLog.warn('mcp', 'public suffix list unread (${e.runtimeType})');
    return null;
  }
}

/// [mcpReadPublicSuffixList] for a server card, which shows its verdict only
/// once the list can decide it.
final mcpPublicSuffixListProvider = FutureProvider<PublicSuffixList?>(
  (ref) => mcpReadPublicSuffixList(),
);

/// Whether [servers] already hold the server [p] suggests: the same gallery
/// entry, or the same address.
bool mcpProposalAdded(McpServerProposal p, List<McpServerConfig> servers) {
  final entry = mcpProposalGalleryEntry(p);
  String norm(String u) {
    final t = u.trim().toLowerCase();
    return t.endsWith('/') ? t.substring(0, t.length - 1) : t;
  }

  return servers.any(
    (s) =>
        (entry != null && s.galleryId == entry.id) ||
        norm(s.url) == norm(p.url),
  );
}

/// Why `mcp_server_propose` refuses [args], or null when they describe a
/// server Buddy can connect to: a remote Streamable HTTP endpoint over
/// HTTPS (HTTP only for this device, and for a local network address with
/// no key), signed in with no key, a bearer token, a named header, or a key
/// in the address.
String? mcpProposalProblem(Map<String, dynamic> args) {
  String? text(String k) {
    final v = args[k];
    return v is String && v.trim().isNotEmpty ? v.trim() : null;
  }

  if (text('name') == null) return 'Give the server a name.';
  if ((text('name')!).length > 60) return 'Keep the name to 60 characters.';
  if (text('summary') == null) {
    return 'Give a one-line summary of why the user wants it.';
  }
  if (text('publisher') == null) {
    return 'Say who runs the server (publisher).';
  }
  final url = text('url');
  final uri = url == null ? null : Uri.tryParse(url);
  if (uri == null ||
      !uri.hasScheme ||
      uri.host.isEmpty ||
      !(uri.scheme == 'https' || uri.scheme == 'http')) {
    return 'url must be the server\'s full https:// address. The app connects '
        'only to remote servers over Streamable HTTP; it cannot run a '
        'command or a package (stdio).';
  }
  try {
    // A server signed in with a key needs HTTPS beyond this device; one
    // with none may use http:// on the local network (LAN-HTTP C).
    requireSafeRemoteEndpoint(
      url!,
      withKey: (text('auth') ?? McpAuthKind.none.name) != McpAuthKind.none.name,
    );
  } on EndpointSecurityException {
    return 'Use an https:// address (http:// works only for localhost, and '
        'for a local network address when auth is "none"), with no username '
        'or password in it.';
  }
  if (uri.hasQuery || uri.hasFragment || _keyPlaceholder(url, uri)) {
    return 'Leave keys, placeholders and the query out of url. For a key '
        'that goes in the address, set auth to "url" and say in keyHelp '
        'which part of the address carries it.';
  }
  final path = uri.path.endsWith('/')
      ? uri.path.substring(0, uri.path.length - 1)
      : uri.path;
  if (path.toLowerCase().endsWith('/sse')) {
    return 'This is the old HTTP+SSE address, which the app cannot use: use '
        'the server\'s Streamable HTTP address (usually ending in /mcp).';
  }
  final auth = text('auth') ?? 'none';
  if (!McpAuthKind.values.any((k) => k.name == auth)) {
    return 'auth must be none, bearer, header or url. The app cannot sign in '
        'with OAuth yet.';
  }
  if (auth == McpAuthKind.header.name) {
    final header = text('headerName');
    if (header == null || !mcpHeaderNamePattern.hasMatch(header)) {
      return 'Give headerName, the HTTP header the key goes in (for '
          'example X-API-Key).';
    }
  }
  final source = Uri.tryParse(text('sourceUrl') ?? '');
  if (source == null || source.scheme != 'https' || source.host.isEmpty) {
    return 'Give sourceUrl, the https:// page where you found this server '
        '(the vendor\'s docs or its registry entry).';
  }
  return null;
}

/// Whether [url] still holds a placeholder for a key (REG-276 line 26):
/// `{KEY}` or `<YOUR_KEY>` (escaped or not), or a part of its path that is
/// one, such as `YOUR_API_KEY`, `your-github-token`, `your-api-key-here`
/// or `API_KEY`. Such a word inside another (`MONKEY`, `KEYS`, `my-hockey`)
/// or an id with KEY in it is a real path.
bool _keyPlaceholder(String url, Uri uri) {
  final marks = RegExp('[{}<>]');
  // "your" or "my", what it is for, then a secret's or an id's name as a
  // word of its own, perhaps "here".
  final yours = RegExp(
    r'^(your|my)([-_][a-z0-9]+)*[-_]((api|access|auth)[-_]?)?'
    r'(key|token|secret|password|id)([-_]here)?$',
    caseSensitive: false,
  );
  // A name in capitals with KEY, TOKEN or SECRET as a word of its own.
  final named = RegExp(r'^([A-Z0-9]+_)*(KEY|TOKEN|SECRET)(_[A-Z0-9]+)*$');
  return marks.hasMatch(url) ||
      uri.path
          .split('/')
          .map(_decodedPart)
          .any(
            (part) =>
                marks.hasMatch(part) ||
                yours.hasMatch(part) ||
                named.hasMatch(part),
          );
}

/// [part] of a path decoded, so `%3C` reads `<`; as it stands when it
/// doesn't decode (an escape that isn't UTF-8), which is no placeholder.
String _decodedPart(String part) {
  try {
    return Uri.decodeComponent(part);
  } on FormatException {
    return part;
  } on ArgumentError {
    return part;
  }
}

/// The proposal [args] describe, once [mcpProposalProblem] found none.
McpServerProposal mcpProposalOf(String id, Map<String, dynamic> args) {
  String? text(String k) {
    final v = args[k];
    return v is String && v.trim().isNotEmpty ? v.trim() : null;
  }

  final auth = text('auth') ?? McpAuthKind.none.name;
  return McpServerProposal(
    id: id,
    title: text('name')!,
    url: text('url')!,
    authKind: auth,
    headerName: auth == McpAuthKind.header.name ? text('headerName') : null,
    publisher: text('publisher')!,
    official: args['official'] == true,
    publisherDomain: text('publisherDomain')?.toLowerCase(),
    sourceUrl: text('sourceUrl')!,
    keyHelp: text('keyHelp') ?? '',
    summary: text('summary')!,
  );
}
