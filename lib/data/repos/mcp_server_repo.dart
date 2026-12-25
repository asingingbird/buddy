import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart';

import '../../domain/llm/tool_approval_policy.dart';
import '../db/database.dart' as db;
import 'agent_repo.dart';

/// How a server's credential is sent (MCP_PLAN §5.1).
enum McpAuthKind {
  /// No credential.
  none,

  /// `Authorization: Bearer <secret>`.
  bearer,

  /// `<headerName>: <secret>`.
  header,

  /// The secret is the whole URL (a `?token=` or `?apiKey=` in its query); the
  /// row's `url` keeps it without the query.
  url;

  static McpAuthKind parse(String? name) =>
      values.firstWhere((k) => k.name == name, orElse: () => McpAuthKind.none);
}

/// A header name as HTTP allows one (RFC 9110 token): what Settings accepts
/// for [McpAuthKind.header], what a restored backup must carry, and what the
/// client sends.
final mcpHeaderNamePattern = RegExp(r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$");

/// Whether [url] looks like a personal address that may itself be a
/// secret: a path segment (decoded, so `%2B` reads `+`) or a subdomain
/// label (not the registered name or the top-level domain, as
/// `familyofficeknowledgegraph.ai`) that looks like a token
/// ([_looksLikeToken]): ModelScope's Hosted addresses (14 hex digits), a
/// UUID, a base64 or base64url token with or without `=` padding, a JWT, a
/// hex subdomain. Not `/mcp`, `/mcp/2025-06-18/`, `my-mcp-server-01.…`, an
/// internationalized label in punycode (`xn--80aaacgygy1ar5c.…`, read as its
/// Unicode form `подписка.…` is) or
/// the gallery's addresses. A gallery entry's address is the gallery's,
/// never personal: for a server, ask `mcpServerAddressMayHoldSecret`
/// (Share, and a backup without keys). A host or path whose %-escapes
/// aren't UTF-8 can't be decoded, so it counts as personal, never throws
/// (REG-282).
bool mcpAddressMayHoldSecret(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return false;
  try {
    // Uri escapes a non-ASCII host (`工具.…` reads `%E5%B7%A5%E5%85%B7.…`).
    final labels = Uri.decodeComponent(uri.host).split('.');
    return labels
            .take(max(0, labels.length - 2))
            .where((label) => !label.startsWith('xn--'))
            .any(_looksLikeToken) ||
        uri.pathSegments.any(_looksLikeToken);
  } on FormatException {
    return true;
  }
}

/// Whether [s], a path segment or host label, looks like a token: it holds
/// a UUID, or one of its parts (split at `-`, `_`, `.`, `~` and `:`, `=`
/// padding dropped) does ([_looksLikeTokenPart]), or it is 16 or more
/// characters whose parts' letters and digits change class (lowercase,
/// uppercase, digit) at least 7 times in 20, not all of them words (a
/// base64url token, whose `-` and `_` cut it into parts too short alone).
/// Kebab-case words (`server-name`) change at most once a word.
bool _looksLikeToken(String s) {
  if (_uuid.hasMatch(s)) return true;
  final parts = [
    for (final p in s.split(_tokenSeparator)) p.replaceFirst(_padding, ''),
  ];
  if (parts.any(_looksLikeTokenPart)) return true;
  var alnum = 0;
  var changes = 0;
  var words = true;
  for (final p in parts) {
    final m = _TokenShape(p);
    alnum += m.alnum;
    changes += m.changes;
    if (m.alnum > 0 && !m.words(p)) words = false;
  }
  return s.length >= 16 && !words && changes * 20 >= alnum * 7;
}

/// Whether [p], a part with no separator, looks like a token:
/// - with letters and digits, 12 or more characters, hex or switching
///   between letters and digits 4 times (ModelScope's ids:
///   `13782d38101f40`; `video2openpose2` and `50projects50days` switch 3
///   times), or 16 or more with no lowercase, switching twice (base32);
/// - 16 or more whose letters and digits change class 7 times in 20
///   (base64, letters only in mixed case), unless it reads as capitalised
///   words, no lowercase letter standing alone (`PayloadsAllTheThings`,
///   `XMLHttpRequest`);
/// - 24 or more capitals or 20 or more digits (longer than Discord's 17-19
///   digit ids, a phone number or a timestamp);
/// - 20 or more lowercase letters, at most one in 4 a vowel (random; joined
///   words, as `agenticfabricationnetwork`, have about one in 3).
bool _looksLikeTokenPart(String p) {
  final m = _TokenShape(p);
  if (m.letters && m.digits) {
    if (p.length >= 12 && (_hex.hasMatch(p) || m.letterDigitChanges >= 4)) {
      return true;
    }
    if (p.length >= 16 && !m.lower && m.letterDigitChanges >= 2) return true;
  }
  if (p.length >= 16 && m.changes * 20 >= m.alnum * 7 && !m.words(p)) {
    return true;
  }
  if (_longRun.hasMatch(p)) return true;
  return p.length >= 20 &&
      _lowercase.hasMatch(p) &&
      _vowel.allMatches(p).length * 4 <= p.length;
}

/// The ASCII letters and digits in a string: how many, which classes, and
/// how often adjacent ones change class (lowercase, uppercase, digit; and
/// between letter and digit). Other characters (`+`, `/`, `%`) are skipped.
class _TokenShape {
  _TokenShape(String s) {
    var previous = 0;
    for (final c in s.codeUnits) {
      final kind = c >= 0x61 && c <= 0x7a
          ? 1
          : c >= 0x41 && c <= 0x5a
          ? 2
          : c >= 0x30 && c <= 0x39
          ? 3
          : 0;
      if (kind == 0) continue;
      alnum++;
      if (kind == 1) lower = true;
      if (kind == 2) upper = true;
      if (kind == 3) {
        digits = true;
      } else {
        letters = true;
      }
      if (previous != 0 && kind != previous) {
        changes++;
        if ((kind == 3) != (previous == 3)) letterDigitChanges++;
      }
      previous = kind;
    }
  }

  int alnum = 0;
  int changes = 0;
  int letterDigitChanges = 0;
  bool letters = false;
  bool digits = false;
  bool lower = false;
  bool upper = false;

  /// Whether [s], this shape's string, reads as capitalised words: mixed
  /// case with no lowercase letter alone after another character.
  bool words(String s) => lower && upper && !_loneLowercase.hasMatch(s);
}

final _uuid = RegExp(
  '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}',
  caseSensitive: false,
);
final _tokenSeparator = RegExp('[-_.~:]');
final _padding = RegExp(r'=+$');
final _hex = RegExp(r'^[0-9A-Fa-f]+$');
final _longRun = RegExp(r'^(?:[A-Z]{24,}|[0-9]{20,})$');
final _lowercase = RegExp(r'^[a-z]+$');
final _vowel = RegExp('[aeiou]');
final _loneLowercase = RegExp('(?<=[^a-z])[a-z](?![a-z])');

/// The user's choice for one tool: whether it is offered, when it asks before
/// running ([approval]), and the definition they saw when choosing (its hash,
/// and the definition itself for Review's before/after and the agent
/// editor's size).
class McpToolPolicy {
  const McpToolPolicy({
    required this.on,
    this.approval = ToolApprovalPolicy.alwaysAsk,
    required this.hash,
    this.definition,
  });

  /// Null when [json] is not a policy. One saved before the three policies
  /// (only `autoAllow`, the old "Allow automatically") reads as
  /// [ToolApprovalPolicy.askWhenRisky], which behaves as it did; so does a
  /// policy a newer build named that this one doesn't know.
  static McpToolPolicy? fromJson(Object? json) {
    if (json is! Map || json['hash'] is! String) return null;
    final definition = json['definition'];
    return McpToolPolicy(
      on: json['on'] == true,
      approval:
          ToolApprovalPolicy.parse(json['approval']) ??
          (json['autoAllow'] == true
              ? ToolApprovalPolicy.askWhenRisky
              : ToolApprovalPolicy.alwaysAsk),
      hash: json['hash'] as String,
      definition: definition is Map
          ? Map<String, Object?>.from(definition)
          : null,
    );
  }

  final bool on;

  /// When the tool asks; [ToolApprovalPolicy.alwaysAsk] by default.
  final ToolApprovalPolicy approval;

  /// `McpToolInfo.definitionHash` when the user chose this.
  final String hash;

  /// The `tools/list` entry [hash] was taken from (`McpToolInfo.toJson`):
  /// what the model is sent while the server keeps it unchanged. Null for a
  /// policy saved without it.
  final Map<String, Object?>? definition;

  /// Writes `autoAllow` too (true unless [ToolApprovalPolicy.alwaysAsk]) so a
  /// build from before the three policies, reading this database or a backup
  /// of it, still lets the tool run as its "Allow automatically".
  Map<String, Object> toJson() => {
    'on': on,
    'approval': approval.name,
    'autoAllow': approval != ToolApprovalPolicy.alwaysAsk,
    'hash': hash,
    'definition': ?definition,
  };

  McpToolPolicy copyWith({bool? on, ToolApprovalPolicy? approval}) =>
      McpToolPolicy(
        on: on ?? this.on,
        approval: approval ?? this.approval,
        hash: hash,
        definition: definition,
      );

  // The definition is the hash's source: equal hashes, equal definitions.
  @override
  bool operator ==(Object other) =>
      other is McpToolPolicy &&
      other.on == on &&
      other.approval == approval &&
      other.hash == hash;

  @override
  int get hashCode => Object.hash(on, approval, hash);
}

/// What Buddy last learned from a server, kept with it so a page shows it
/// without asking the server again (owner, 2026-11-14).
class McpServerStatus {
  const McpServerStatus({this.checkedAt, this.error, this.listedHashes});

  /// Never asked since it was added (or restored, or saved before v7).
  static const unchecked = McpServerStatus();

  /// When Buddy last asked the server for its tools.
  final DateTime? checkedAt;

  /// Why that ask failed (`mcpErrorCode`); null when it worked.
  final String? error;

  /// Each tool's `McpToolInfo.definitionHash` in the last list that worked;
  /// null until one has.
  final Map<String, String>? listedHashes;

  /// How many of [policy]'s tools the server changed since they were chosen,
  /// by its last list.
  int changedCount(Map<String, McpToolPolicy> policy) {
    final listed = listedHashes;
    if (listed == null) return 0;
    return policy.entries.where((e) {
      final now = listed[e.key];
      return now != null && now != e.value.hash;
    }).length;
  }

  /// Whether the server's last list changed [tool] since it was chosen as
  /// [policy].
  bool changed(String tool, McpToolPolicy policy) {
    final now = listedHashes?[tool];
    return now != null && now != policy.hash;
  }
}

/// A remote MCP server the user added. Its secret is never here: it is in the
/// key store at [keyRef].
class McpServerConfig {
  const McpServerConfig({
    required this.id,
    required this.title,
    required this.url,
    this.authKind = McpAuthKind.none,
    this.headerName,
    this.galleryId,
    this.toolPolicy = const {},
    required this.createdAt,
    this.status = McpServerStatus.unchecked,
    this.builtIn = false,
  });

  final String id;
  final String title;

  /// The endpoint; without its query for [McpAuthKind.url]. Empty for a
  /// custom server restored from a backup made without keys whose address
  /// may itself be a secret ([needsAddress]; DATA-50 A).
  final String url;
  final McpAuthKind authKind;

  /// The header the secret goes in, for [McpAuthKind.header].
  final String? headerName;

  /// The gallery entry it came from; null for a custom server.
  final String? galleryId;

  /// Per tool, by MCP name.
  final Map<String, McpToolPolicy> toolPolicy;
  final DateTime createdAt;

  /// What Buddy last learned from it.
  final McpServerStatus status;

  /// Whether it is one of the servers Buddy comes with (Context7, GitHub):
  /// always listed, never deleted, set up when first used. Never stored: the
  /// list Buddy shows marks it (`mcpWithBuiltIns`).
  final bool builtIn;

  /// Whether nothing has listed its tools yet: no tool chosen, no list
  /// saved. A built-in server is in this state until it is first used.
  bool get neverListed => toolPolicy.isEmpty && status.listedHashes == null;

  /// Whether it is a built-in server that needs a key and was never set up:
  /// GitHub before its token. Known without asking the key store, so a
  /// chat's count leaves it out as its sheet does (owner, 2026-11-21).
  bool get awaitsKey => builtIn && neverListed && hasSecret;

  /// The key-store slot of this server's secret.
  String get keyRef => keyRefFor(id);

  /// `mcp.<serverId>.key`: the secret family for MCP servers.
  static String keyRefFor(String id) => 'mcp.$id.key';

  /// Whether the server needs a secret.
  bool get hasSecret => authKind != McpAuthKind.none;

  /// Whether the user has to enter the server's address again: a backup
  /// made without keys left it out, as it may hold a secret. Until then it
  /// is never connected, and no chat or agent is offered its tools.
  bool get needsAddress => url.trim().isEmpty;

  /// A new random id, e.g. `mcp-3f9a0c1b2d4e`.
  static String newId() {
    final random = Random.secure();
    final hex = [
      for (var i = 0; i < 6; i++)
        random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
    return 'mcp-$hex';
  }

  /// [url] without its query and fragment: what a [McpAuthKind.url] row
  /// keeps, and all Settings shows of it.
  static String withoutQuery(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return url.trim();
    return Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: uri.path,
    ).toString();
  }

  /// Whether [text] is an http or https address with a host, as Connect
  /// takes one: what a [McpAuthKind.url] server's secret must be, as it is
  /// the server's address too. A key typed alone is not, and is never
  /// stored as one (owner, 2026-11-27, SET-52.3 A).
  static bool isServerUrl(String text) {
    final uri = Uri.tryParse(text.trim());
    return uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
  }

  McpServerConfig copyWith({
    String? title,
    String? url,
    McpAuthKind? authKind,
    String? headerName,
    bool clearHeaderName = false,
    Map<String, McpToolPolicy>? toolPolicy,
    McpServerStatus? status,
  }) => McpServerConfig(
    id: id,
    title: title ?? this.title,
    url: url ?? this.url,
    authKind: authKind ?? this.authKind,
    headerName: clearHeaderName ? null : headerName ?? this.headerName,
    galleryId: galleryId,
    toolPolicy: toolPolicy ?? this.toolPolicy,
    createdAt: createdAt,
    status: status ?? this.status,
    builtIn: builtIn,
  );

  /// This server under [id], created at [createdAt]: a built-in server's
  /// setup saves as the built-in server it sets up.
  McpServerConfig withIdentity(String id, DateTime createdAt) =>
      McpServerConfig(
        id: id,
        title: title,
        url: url,
        authKind: authKind,
        headerName: headerName,
        galleryId: galleryId,
        toolPolicy: toolPolicy,
        createdAt: createdAt,
        status: status,
        builtIn: builtIn,
      );
}

/// The `mcp_servers` table.
class McpServerRepo {
  McpServerRepo(this._db);

  final db.AppDatabase _db;

  static Map<String, McpToolPolicy> _decodePolicy(String raw) {
    try {
      final json = jsonDecode(raw);
      if (json is! Map) return const {};
      return {
        for (final MapEntry(:key, :value) in json.entries)
          '$key': ?McpToolPolicy.fromJson(value),
      };
    } on FormatException {
      // A damaged policy offers nothing rather than guessing.
      return const {};
    }
  }

  static String _encodePolicy(Map<String, McpToolPolicy> policy) =>
      jsonEncode({for (final e in policy.entries) e.key: e.value.toJson()});

  static Map<String, String>? _decodeHashes(String? raw) {
    if (raw == null) return null;
    try {
      final json = jsonDecode(raw);
      if (json is! Map) return null;
      return {
        for (final MapEntry(:key, :value) in json.entries)
          if (value is String) '$key': value,
      };
    } on FormatException {
      return null;
    }
  }

  static McpServerConfig _toConfig(db.McpServerRow r) => McpServerConfig(
    id: r.id,
    title: r.title,
    url: r.url,
    authKind: McpAuthKind.parse(r.authKind),
    headerName: r.headerName,
    galleryId: r.galleryId,
    toolPolicy: _decodePolicy(r.toolPolicy),
    createdAt: DateTime.fromMillisecondsSinceEpoch(r.createdAt),
    status: McpServerStatus(
      checkedAt: r.checkedAt == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(r.checkedAt!),
      error: r.lastError,
      listedHashes: _decodeHashes(r.listedHashes),
    ),
  );

  static db.McpServersCompanion _statusColumns(McpServerStatus s) =>
      db.McpServersCompanion(
        checkedAt: Value(s.checkedAt?.millisecondsSinceEpoch),
        lastError: Value(s.error),
        listedHashes: Value(
          s.listedHashes == null ? null : jsonEncode(s.listedHashes),
        ),
      );

  SimpleSelectStatement<db.$McpServersTable, db.McpServerRow> get _ordered =>
      _db.select(_db.mcpServers)
        ..orderBy([(s) => OrderingTerm.asc(s.createdAt)]);

  /// Every server, oldest first.
  Future<List<McpServerConfig>> all() async =>
      (await _ordered.get()).map(_toConfig).toList();

  /// [all], again on every change.
  Stream<List<McpServerConfig>> watchAll() =>
      _ordered.watch().map((rows) => rows.map(_toConfig).toList());

  Future<McpServerConfig?> byId(String id) async {
    final row = await (_db.select(
      _db.mcpServers,
    )..where((s) => s.id.equals(id))).getSingleOrNull();
    return row == null ? null : _toConfig(row);
  }

  static db.McpServersCompanion _row(McpServerConfig c) {
    final status = _statusColumns(c.status);
    return db.McpServersCompanion.insert(
      id: c.id,
      title: c.title,
      url: c.url,
      authKind: Value(c.authKind.name),
      headerName: Value(c.headerName),
      galleryId: Value(c.galleryId),
      toolPolicy: Value(_encodePolicy(c.toolPolicy)),
      createdAt: c.createdAt.millisecondsSinceEpoch,
      checkedAt: status.checkedAt,
      lastError: status.lastError,
      listedHashes: status.listedHashes,
    );
  }

  Future<void> upsert(McpServerConfig c) =>
      _db.into(_db.mcpServers).insertOnConflictUpdate(_row(c));

  /// Stores [c] unless a server with its id is stored already, which it
  /// leaves as it is: a built-in server's failed first use, never written
  /// over the row its setup stored meanwhile (SET-52.2 A).
  Future<void> insertIfAbsent(McpServerConfig c) =>
      _db.into(_db.mcpServers).insert(_row(c), mode: InsertMode.insertOrIgnore);

  Future<void> delete(String id) =>
      (_db.delete(_db.mcpServers)..where((s) => s.id.equals(id))).go();

  /// [switchOffEverywhere] in this repository's database.
  Future<void> switchOff(Set<String> ids) => switchOffEverywhere(_db, ids);

  /// Turns servers [ids] off wherever a conversation or an agent would turn
  /// them on: out of Chat's and the Workshop's remembered servers, and each
  /// agent's `mcp:<id>` on becomes off (kept, so the agent still lists it).
  /// What a server switched off in Settings becomes when that switch went
  /// (owner, 2026-11-16): schema v9 runs it for the rows that were off, and
  /// a restore for a backup's new servers that were (MCP_PLAN §6.1). Plain
  /// SQL over `app_meta` and `agents`, so it runs inside a schema upgrade.
  static Future<void> switchOffEverywhere(
    db.AppDatabase database,
    Set<String> ids,
  ) async {
    if (ids.isEmpty) return;
    for (final key in conversationChoiceKeys) {
      final row = await database
          .customSelect(
            'SELECT value FROM app_meta WHERE key = ?',
            variables: [Variable<String>(key)],
          )
          .getSingleOrNull();
      final raw = row?.read<String>('value');
      if (raw == null) continue;
      final Object? list;
      try {
        list = jsonDecode(raw);
      } on FormatException {
        continue;
      }
      if (list is! List) continue;
      final kept = [
        for (final id in list)
          if (id is String && !ids.contains(id)) id,
      ]..sort();
      if (kept.length == list.length) continue;
      await database.customStatement(
        'UPDATE app_meta SET value = ? WHERE key = ?',
        [jsonEncode(kept), key],
      );
    }
    final agents = await database
        .customSelect('SELECT id, settings FROM agents')
        .get();
    for (final agent in agents) {
      final settings = AgentSettings.decode(agent.read<String>('settings'));
      final off = [
        for (final id in ids)
          if (settings.tools[AgentToolIds.mcp(id)] == true)
            AgentToolIds.mcp(id),
      ];
      if (off.isEmpty) continue;
      final next = AgentSettings(
        temperature: settings.temperature,
        temperatureSet: settings.temperatureSet,
        reasoningEffort: settings.reasoningEffort,
        reasoningEffortSet: settings.reasoningEffortSet,
        tools: {...settings.tools, for (final key in off) key: false},
        draw: settings.draw,
      );
      await database.customStatement(
        'UPDATE agents SET settings = ? WHERE id = ?',
        [next.encode(), agent.read<String>('id')],
      );
    }
  }

  /// The settings that remember which servers a new conversation starts
  /// with: Chat's (`ChatController`) and the Workshop's
  /// (`WorkshopController`), each a JSON list of server ids.
  static const conversationChoiceKeys = {
    'chat.mcpServers',
    'workshop.mcpServers',
  };

  /// The settings that keep the name each server deleted on this device had
  /// (a committed Delete, or a Replace restore that removed it), one per
  /// server, so an agent that still names it reads it by that name (owner,
  /// 2026-11-18, REG-276.2).
  static const deletedNamePrefix = 'mcp.deletedServerName.';

  /// The [deletedNamePrefix] setting for server [id].
  static String deletedNameKey(String id) => '$deletedNamePrefix$id';

  /// Replaces the whole tool policy.
  Future<void> updateToolPolicy(String id, Map<String, McpToolPolicy> policy) =>
      (_db.update(_db.mcpServers)..where((s) => s.id.equals(id))).write(
        db.McpServersCompanion(toolPolicy: Value(_encodePolicy(policy))),
      );

  /// Records what Buddy just learned from server [id], keeping the rest of
  /// its row. No-op for a server that no longer exists.
  Future<void> recordStatus(String id, McpServerStatus status) => (_db.update(
    _db.mcpServers,
  )..where((s) => s.id.equals(id))).write(_statusColumns(status));

  /// Sets one tool's policy, keeping the others (a server page's tool switch
  /// or Approval). No-op for a server that no longer exists.
  Future<void> setToolPolicy(
    String id,
    String toolName,
    McpToolPolicy policy,
  ) => _db.transaction(() async {
    final current = await byId(id);
    if (current == null) return;
    await updateToolPolicy(id, {...current.toolPolicy, toolName: policy});
  });
}
