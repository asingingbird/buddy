import 'dart:convert';

enum Role { system, user, assistant, tool }

/// One web search a turn ran: the query, whether it succeeded (green/red in the
/// UI), and which engine served it. Persisted with the assistant message.
class SearchEntry {
  const SearchEntry({
    required this.query,
    required this.ok,
    required this.engine,
    this.turn = 1,
    this.problems = 0,
    this.declined = false,
  });
  final String query;
  final bool ok;
  final String engine;

  /// 1-based multi-turn search round this query belonged to.
  final int turn;
  final int problems;

  /// A page the user declined to open (C67-6 A): shown as Declined, not as
  /// a page that failed; [ok] is false. Saved as "no", as [ToolStep]'s.
  final bool declined;

  Map<String, dynamic> toJson() => {
    'q': query,
    'ok': ok,
    'e': engine,
    't': turn,
    if (problems != 0) 'problems': problems,
    if (declined) 'no': true,
  };

  factory SearchEntry.fromJson(Map<String, dynamic> j) => SearchEntry(
    query: (j['q'] as String?) ?? '',
    ok: (j['ok'] as bool?) ?? false,
    engine: (j['e'] as String?) ?? '',
    turn: (j['t'] as int?) ?? 1,
    problems: (j['problems'] as int?) ?? 0,
    declined: j['no'] == true,
  );
}

/// An image a tool returned (MCP `image` content): base64 [data], as the
/// server sent it, and its MIME type. Shown in the tool-step card only.
class ToolImage {
  const ToolImage({required this.data, required this.mime});
  final String data;
  final String mime;

  Map<String, dynamic> toJson() => {'d': data, 'm': mime};

  static ToolImage? fromJson(Object? j) {
    if (j is! Map) return null;
    final data = j['d'], mime = j['m'];
    return data is String && mime is String
        ? ToolImage(data: data, mime: mime)
        : null;
  }
}

/// One call a reply made to a tool from an MCP server, for the tool-step card
/// (MCP_PLAN §6.2): which server and tool, whether it ran, the arguments, and
/// what came back (cut to [maxOutputChars]; images up to [maxImageChars]
/// each, [maxImages] in all). Persisted with the reply, like [SearchEntry].
class ToolStep {
  const ToolStep({
    required this.serverId,
    required this.server,
    required this.tool,
    required this.ok,
    this.input = const {},
    this.output = '',
    this.outputCut = false,
    this.outputJson,
    this.images = const [],
    this.imagesLeftOut = 0,
    this.declined = false,
    this.stopped = false,
    this.failure,
  });

  static const maxOutputChars = 4000;
  static const maxImages = 4;
  static const maxImageChars = 1500000;

  /// From what the loop reported, cut to what a step keeps. [fits] is how
  /// the caller rules out an image too large to show (its pixel count, read
  /// from its header); such an image counts in [imagesLeftOut] like one over
  /// [maxImageChars].
  factory ToolStep.of({
    required String serverId,
    required String server,
    required String tool,
    required bool ok,
    Map<String, dynamic> input = const {},
    String output = '',
    List<ToolImage> images = const [],
    bool declined = false,
    bool stopped = false,
    String? failure,
    bool Function(ToolImage image)? fits,
  }) {
    final kept = [
      for (final image in images)
        if (image.data.length <= maxImageChars && (fits?.call(image) ?? true))
          image,
    ].take(maxImages).toList();
    final cut = output.length > maxOutputChars;
    return ToolStep(
      serverId: serverId,
      server: server,
      tool: tool,
      ok: ok,
      input: input,
      output: cut ? output.substring(0, maxOutputChars) : output,
      outputCut: cut,
      outputJson: cut ? _isJson(output) : null,
      images: kept,
      imagesLeftOut: images.length - kept.length,
      declined: declined,
      stopped: stopped,
      failure: failure,
    );
  }

  /// The server's `mcp_servers.id`.
  final String serverId;

  /// The server's name when the call ran ("Context7").
  final String server;

  /// The tool's title, else its MCP name.
  final String tool;
  final bool ok;
  final Map<String, dynamic> input;
  final String output;

  /// [output] was longer and is cut.
  final bool outputCut;

  /// For an [outputCut] step, whether the whole output was JSON (an object
  /// or an array), decided before the cut: a JSON cut short no longer
  /// parses, and a long Markdown answer that only starts with "[" or "{"
  /// (a "[1]" list, a link) is no JSON (CHAT-54 line 3 A, owner,
  /// 2026-11-25). Null for a step that wasn't cut, which the sheet parses
  /// as it is, and for one saved before it was kept ([cutOutputIsJson]).
  final bool? outputJson;

  /// Whether the sheet shows a cut [output] as JSON: as decided before the
  /// cut, or, for a step saved before that was kept, when the cut text
  /// could be the start of JSON ([couldStartJson]).
  bool get cutOutputIsJson => outputJson ?? couldStartJson(output);
  final List<ToolImage> images;

  /// Images the tool returned that are too large, or past [maxImages], to
  /// keep.
  final int imagesLeftOut;

  /// The user said no (Deny, or Stop while it waited).
  final bool declined;

  /// The user pressed Stop while the call ran: the server already had it
  /// and may have carried it out (C67-1, owner, 2026-11-15). No output.
  final bool stopped;

  /// Why the call failed, as a code (`mcpErrorCode`), when it was one of
  /// Buddy's own reasons: the details say it in the app's language (C67-8).
  final String? failure;

  Map<String, dynamic> toJson() => {
    's': serverId,
    'sn': server,
    'tn': tool,
    'ok': ok,
    if (input.isNotEmpty) 'in': input,
    if (output.isNotEmpty) 'out': output,
    if (outputCut) 'cut': true,
    if (outputJson != null) 'js': outputJson,
    if (images.isNotEmpty) 'img': [for (final i in images) i.toJson()],
    if (imagesLeftOut != 0) 'imgOut': imagesLeftOut,
    if (declined) 'no': true,
    if (stopped) 'stop': true,
    if (failure != null) 'fail': failure,
  };

  /// A saved step keeps at most [maxImages] images, as a new one does; one
  /// from a hand-made backup with more counts the rest as left out, so the
  /// sheet never decodes more at once than a real step holds (UNC-330).
  static ToolStep? fromJson(Object? j) {
    if (j is! Map) return null;
    final input = j['in'];
    final images = [
      for (final raw in j['img'] as List? ?? const []) ?ToolImage.fromJson(raw),
    ];
    final kept = images.take(maxImages).toList();
    return ToolStep(
      serverId: j['s'] as String? ?? '',
      server: j['sn'] as String? ?? '',
      tool: j['tn'] as String? ?? '',
      ok: j['ok'] == true,
      input: input is Map ? input.cast<String, dynamic>() : const {},
      output: j['out'] as String? ?? '',
      outputCut: j['cut'] == true,
      outputJson: j['js'] is bool ? j['js'] as bool : null,
      images: kept,
      imagesLeftOut:
          ((j['imgOut'] as num?)?.toInt() ?? 0) + images.length - kept.length,
      declined: j['no'] == true,
      stopped: j['stop'] == true,
      failure: j['fail'] is String ? j['fail'] as String : null,
    );
  }

  static List<ToolStep> listFromJson(Object? raw) => [
    if (raw is List)
      for (final j in raw) ?ToolStep.fromJson(j),
  ];

  /// Whether [text], spaces aside, is a JSON object or array.
  static bool _isJson(String text) {
    final trimmed = text.trim();
    if (!trimmed.startsWith('{') && !trimmed.startsWith('[')) return false;
    try {
      jsonDecode(trimmed);
      return true;
    } on FormatException {
      return false;
    }
  }

  /// Whether [text], spaces aside, could be the start of a JSON object or
  /// array: nothing in it breaks JSON's grammar before it ends, and a value
  /// it completes is followed by nothing but spaces. `{"items":["entry",`
  /// could; `[1] First`, `[Title](url)` and `{{name}}` couldn't.
  static bool couldStartJson(String text) {
    final reader = _JsonPrefixReader(text);
    try {
      reader.space();
      if (!reader.at('{') && !reader.at('[')) return false;
      reader.value();
      reader.space();
      return reader.done;
    } on _TextEnded {
      return true;
    } on FormatException {
      return false;
    }
  }
}

/// The text ran out before JSON's grammar was broken.
class _TextEnded implements Exception {
  const _TextEnded();
}

/// Reads [text] as JSON as far as it goes, for [ToolStep.couldStartJson]:
/// throws [_TextEnded] where the text ends, [FormatException] where it
/// stops being JSON.
class _JsonPrefixReader {
  _JsonPrefixReader(this.text);

  final String text;
  var _i = 0;

  bool get done => _i >= text.length;

  String _peek() {
    if (done) throw const _TextEnded();
    return text[_i];
  }

  String _next() {
    final c = _peek();
    _i++;
    return c;
  }

  bool at(String c) => !done && text[_i] == c;

  static final _hex = RegExp('[0-9a-fA-F]');

  static bool _digit(String c) =>
      c.compareTo('0') >= 0 && c.compareTo('9') <= 0;

  static Never _broken() => throw const FormatException('Not JSON');

  void _expect(String c) {
    if (_next() != c) _broken();
  }

  void space() {
    while (!done && ' \t\n\r'.contains(text[_i])) {
      _i++;
    }
  }

  void value() {
    space();
    switch (_peek()) {
      case '{':
        _object();
      case '[':
        _array();
      case '"':
        _string();
      case 't':
        _word('true');
      case 'f':
        _word('false');
      case 'n':
        _word('null');
      case final c when c == '-' || _digit(c):
        _number();
      default:
        _broken();
    }
  }

  void _object() {
    _expect('{');
    space();
    if (_peek() == '}') {
      _i++;
      return;
    }
    while (true) {
      space();
      _string();
      space();
      _expect(':');
      value();
      space();
      switch (_next()) {
        case ',':
          continue;
        case '}':
          return;
        default:
          _broken();
      }
    }
  }

  void _array() {
    _expect('[');
    space();
    if (_peek() == ']') {
      _i++;
      return;
    }
    while (true) {
      value();
      space();
      switch (_next()) {
        case ',':
          continue;
        case ']':
          return;
        default:
          _broken();
      }
    }
  }

  void _string() {
    _expect('"');
    while (true) {
      final c = _next();
      if (c == '"') return;
      if (c.codeUnitAt(0) < 0x20) _broken();
      if (c != r'\') continue;
      final escape = _next();
      if (escape == 'u') {
        for (var k = 0; k < 4; k++) {
          if (!_hex.hasMatch(_next())) _broken();
        }
      } else if (!r'"\/bfnrt'.contains(escape)) {
        _broken();
      }
    }
  }

  void _word(String word) {
    for (final c in word.split('')) {
      _expect(c);
    }
  }

  void _number() {
    if (_peek() == '-') _i++;
    final first = _next();
    if (first == '0') {
      // A leading zero stands alone.
    } else if (_digit(first)) {
      while (_digit(_peek())) {
        _i++;
      }
    } else {
      _broken();
    }
    if (_peek() == '.') {
      _i++;
      if (!_digit(_next())) _broken();
      while (_digit(_peek())) {
        _i++;
      }
    }
    if (_peek() == 'e' || _peek() == 'E') {
      _i++;
      var c = _next();
      if (c == '+' || c == '-') c = _next();
      if (!_digit(c)) _broken();
      while (_digit(_peek())) {
        _i++;
      }
    }
  }
}

sealed class ContentPart {
  const ContentPart();
}

class TextPart extends ContentPart {
  const TextPart(this.text, {this.responsesItem});

  factory TextPart.fromResponses(Map<String, dynamic> item) => TextPart(
    (item['content'] as List? ?? const [])
        .map((p) => p['text'] ?? p['refusal'] ?? '')
        .join(),
    responsesItem: item,
  );

  /// Native terminal items can cover only earlier rounds of a stopped tool
  /// turn. Replay the uncovered visible tail as output text, never discard it.
  /// The items must appear in the visible text in order; only whitespace may
  /// separate them, such as the paragraph break LlmService adds after a tool
  /// round, which is not model output.
  static Iterable<TextPart> replayResponses(
    List<Map<String, dynamic>> items,
    String text,
  ) sync* {
    final native = items.map(TextPart.fromResponses).toList();
    var covered = 0;
    for (var i = 0; i < native.length; i++) {
      final item = native[i].text;
      var at = covered;
      while (i > 0 &&
          at < text.length &&
          !text.startsWith(item, at) &&
          text[at].trim().isEmpty) {
        at++;
      }
      if (!text.startsWith(item, at)) {
        if (text.trim().isNotEmpty) yield TextPart(text);
        return;
      }
      covered = at + item.length;
    }
    yield* native;
    final tail = text.substring(covered);
    if (tail.trim().isNotEmpty) yield TextPart(tail);
  }

  final String text;

  /// Completed native Responses message, including refusal content and phase.
  /// Other adapters use [text]; Responses replays the output message verbatim.
  final Map<String, dynamic>? responsesItem;
}

class ImagePart extends ContentPart {
  const ImagePart(this.fileId);
  final String fileId;
}

/// An image with its bytes already resolved, ready for an adapter to encode.
/// Produced by LlmService from an [ImagePart] via the attachment store so the
/// adapters (which must not touch the DB) can send multimodal content.
class InlineImagePart extends ContentPart {
  const InlineImagePart(this.bytes, this.mime);
  final List<int> bytes;
  final String mime;
}

class FilePart extends ContentPart {
  const FilePart(this.fileId, this.mime, [this.name = '']);
  final String fileId;
  final String mime;
  final String name;
}

/// A document (PDF/text/video/...) with bytes resolved, ready for an adapter to
/// encode. Produced by LlmService from a [FilePart] via the attachment store.
class InlineFilePart extends ContentPart {
  const InlineFilePart(this.bytes, this.mime, this.name);
  final List<int> bytes;
  final String mime;
  final String name;
}

/// Recorded audio with its bytes resolved, ready for an adapter to encode.
///
/// Separate from [InlineFilePart] because the wire format is different: OpenAI
/// takes audio as `input_audio` with a bare `format` name ("wav"), not as a
/// data-URL `file` block, and rejects it if sent the document way. Google takes
/// it as inline data. Anthropic rejects audio locally before an HTTP request.
///
/// Used for pronunciation assessment: the learner's recording plus the sentence
/// they were reading, so a model that can actually hear speech can say which
/// word came out wrong.
class InlineAudioPart extends ContentPart {
  const InlineAudioPart(this.bytes, this.mime);
  final List<int> bytes;
  final String mime;

  /// The short format name OpenAI's `input_audio` expects — "wav", not
  /// "audio/wav".
  String get format {
    final slash = mime.indexOf('/');
    final sub = slash < 0 ? mime : mime.substring(slash + 1);
    // x-wav / vnd.wave / wave all mean the same thing to the API.
    if (sub.contains('wav')) return 'wav';
    return sub;
  }
}

class ToolCallPart extends ContentPart {
  const ToolCallPart(
    this.id,
    this.name,
    this.args, {
    this.responseItemId,
    this.extraContent,
  });
  final String id;
  final String name;
  final Map<String, dynamic> args;

  /// Responses output-item identity, distinct from the tool's [id] / call_id.
  final String? responseItemId;

  /// The `extra_content` a Chat Completions provider put on this call, sent
  /// back unchanged on it: Gemini 3 and later through Google's
  /// OpenAI-compatible endpoint carry the call's thought signature there
  /// (`extra_content.google.thought_signature`) and refuse the next request
  /// without it (LLM-57).
  final Map<String, dynamic>? extraContent;
}

/// A preserved Anthropic extended-thinking content block, captured from the
/// stream (see [ThinkingBlockDone]) so it can be echoed back VERBATIM in a
/// tool-call continuation.
///
/// Anthropic requires that when extended thinking is enabled and the model
/// makes a tool call, the assistant turn that requested the call is preceded
/// by the exact thinking block(s) that led to it — signature (or, for a
/// `redacted_thinking` block, the opaque `data`) byte-for-byte unmodified.
/// Dropping or altering it is a hard 400 ("Expected `thinking` or
/// `redacted_thinking`, but found `tool_use`").
///
/// Two wire shapes collapse into one part: a normal thinking block carries
/// readable [thinking] text plus a cryptographic [signature]; a
/// `redacted_thinking` block carries only an opaque [redactedData] blob (its
/// content is intentionally not human-readable) and no [thinking]/[signature].
/// [isRedacted] tells the encoder which shape to emit.
class ThinkingPart extends ContentPart {
  const ThinkingPart({this.thinking = '', this.signature, this.redactedData});
  final String thinking;
  final String? signature;
  final String? redactedData;

  bool get isRedacted => redactedData != null;
}

/// A completed Responses reasoning item, replayed without altering its opaque
/// encrypted content, identity, or summary in stateless tool continuations.
class OpenAiReasoningPart extends ContentPart {
  const OpenAiReasoningPart(this.item);
  final Map<String, dynamic> item;
}

/// The state of a Workshop proposal (design §3.6, §7.3).
enum ProposalState {
  open,
  applied,
  discarded,
  superseded;

  static ProposalState parse(String? raw) =>
      ProposalState.values.where((s) => s.name == raw).firstOrNull ??
      ProposalState.superseded;
}

/// A Workshop proposal attached to the helper's reply: the checked document,
/// its one-line summary and its state. Stored with the message so a reopened
/// session shows it again; never sent to a model and never shown in chat.
class ProposalPart extends ContentPart {
  const ProposalPart({
    required this.id,
    required this.document,
    required this.summary,
    this.state = ProposalState.open,
    this.baseVersion,
    this.baseSnapshot,
    this.rejectedSections = const [],
    this.applied,
    this.supersedes,
  });

  final String id;
  final Map<String, Object?> document;
  final String summary;
  final ProposalState state;
  final String? baseVersion;
  final Map<String, Object?>? baseSnapshot;

  /// Explicit unticks, distinct from automatic manual-edit protection.
  final List<String> rejectedSections;

  /// What its Apply changed, once applied: Undo of the round whose reply
  /// made it tells the helper what to put back (owner, 2026-11-20,
  /// UNDO-AI A2). Null until applied, for one applied before Buddy kept it,
  /// and for an applied deletion, which the eight-second Undo takes back.
  final AppliedChange? applied;

  /// The ids of the proposals that were open when it was filed and that it
  /// superseded, so Undo, Retry and switching versions of its reply restate
  /// exactly those (owner, 2026-11-18, REG-276.1 A: a skill and a Turn on
  /// can be open together; owner, 2026-11-20, UNDO-AI.3 A: so can a reply's
  /// proposals for different items). Null for one filed before Buddy kept
  /// them.
  final List<String>? supersedes;

  /// The `format` of a proposal's document that deletes an agent or skill
  /// (owner, 2026-11-20, UNDO-AI.2 A): `{format, type: agent or skill, id,
  /// name}`, the name as it was when proposed.
  static const deletionFormat = 'buddy.delete/1';

  /// The item this proposal deletes, or null for one that edits or creates.
  ({String type, String id})? get deletion {
    if (document['format'] != deletionFormat) return null;
    final type = document['type'], id = document['id'];
    if ((type != 'agent' && type != 'skill') || id is! String) return null;
    return (type: type as String, id: id);
  }

  ProposalPart withState(ProposalState s) => ProposalPart(
    id: id,
    document: document,
    summary: summary,
    state: s,
    baseVersion: baseVersion,
    baseSnapshot: baseSnapshot,
    rejectedSections: rejectedSections,
    applied: applied,
    supersedes: supersedes,
  );

  /// Filed, having superseded the proposals [ids].
  ProposalPart superseding(Iterable<String> ids) => ProposalPart(
    id: id,
    document: document,
    summary: summary,
    state: state,
    baseVersion: baseVersion,
    baseSnapshot: baseSnapshot,
    rejectedSections: rejectedSections,
    applied: applied,
    supersedes: List.unmodifiable(ids),
  );

  /// Applied, with what the Apply changed.
  ProposalPart appliedAs(AppliedChange change) => ProposalPart(
    id: id,
    document: document,
    summary: summary,
    state: ProposalState.applied,
    baseVersion: baseVersion,
    baseSnapshot: baseSnapshot,
    rejectedSections: rejectedSections,
    applied: change,
    supersedes: supersedes,
  );

  ProposalPart withRejectedSections(Iterable<String> sections) => ProposalPart(
    id: id,
    document: document,
    summary: summary,
    state: state,
    baseVersion: baseVersion,
    baseSnapshot: baseSnapshot,
    rejectedSections: List.unmodifiable(sections),
    applied: applied,
    supersedes: supersedes,
  );
}

/// Marks a stored Workshop request's Undo records (its `undoData`), as a
/// text part of its own: the marker, then the JSON. Every hidden part
/// starts with NUL, which History's search leaves out (owner, 2026-11-20,
/// UNDO-AI A2). A backup restore moves its skill ids as a proposal's.
const kWorkshopUndoMarker = '\u0000\u0004';

/// What one Apply of a Workshop proposal changed in the library (Apply, or
/// a save from "Open in editor"), kept with the proposal. Undo under the
/// last reply tells the helper, from these records, what each Apply of the
/// round replaced and what changed since, and the helper proposes the
/// earlier versions for the user to apply (owner, 2026-11-20, UNDO-AI A2);
/// Buddy itself reverts nothing. Records written by builds before then
/// also carried timestamps and which proposal made the replaced version,
/// for Buddy's own revert: those fields are read past and dropped.
class AppliedChange {
  const AppliedChange({
    required this.targetType,
    required this.targetId,
    this.before,
    this.createdSkillIds = const [],
    this.targetBefore,
    required this.at,
    this.skillUsers = const {},
    this.savedContent = const {},
  });

  /// `agent` or `skill`.
  final String targetType;
  final String targetId;

  /// The saved version the Apply replaced, as its revision snapshot; null
  /// when the Apply created [targetId].
  final Map<String, Object?>? before;

  /// Skills the Apply added to the library with the agent.
  final List<String> createdSkillIds;

  /// The session's target before the Apply (`WorkshopTarget.encode`), null
  /// for none: an Apply made with none, from New agent or New skill, made
  /// that page's own item.
  final String? targetBefore;

  /// When it was applied (ms since epoch): the first Apply of a round to an
  /// item holds what the round replaced, its last what the round left.
  final int at;

  /// The agents that linked each skill the Apply touched (its target, or
  /// its agent's skills), by skill id, right after it: another agent
  /// linking one since is a change Undo tells the helper of (owner,
  /// 2026-11-20, UNDO-AI.2 A). Empty on records written before
  /// 2026-11-17 18:54.
  final Map<String, List<String>> skillUsers;

  /// What this Apply saved, by `<type>:<id>` (its target and the skills its
  /// agent links), without write timestamps or row order: compared with the
  /// item now, it says what changed since. Empty on records written before
  /// 2026-11-18 09:18, for which Undo tells the helper it can't tell.
  final Map<String, Map<String, Object?>> savedContent;

  bool get created => before == null;

  Map<String, Object?> toJson() => {
    'type': targetType,
    'id': targetId,
    'before': ?before,
    if (createdSkillIds.isNotEmpty) 'createdSkills': createdSkillIds,
    'targetBefore': ?targetBefore,
    'at': at,
    if (skillUsers.isNotEmpty) 'skillUsers': skillUsers,
    if (savedContent.isNotEmpty) 'savedContent': savedContent,
  };

  /// A field of the wrong type (only a hand-made or damaged backup has one)
  /// is dropped where a missing one means an older record (REG-303 line 4).
  /// A `before` that isn't a map refuses the whole record, as a wrong type,
  /// id or at does: dropped, it would read as an Apply that created the
  /// item. So does an agent's `before` whose `agent` isn't a map (`{}`),
  /// which holds no earlier version to tell the helper (AGT-52 line 2).
  /// Fields older builds wrote for Buddy's own revert are ignored.
  static AppliedChange? fromJson(Object? j) {
    if (j is! Map) return null;
    final type = j['type'], id = j['id'], at = j['at'];
    if (type is! String || id is! String || at is! int) return null;
    final before = j['before'];
    if (j.containsKey('before') && before is! Map) return null;
    if (type != 'skill' && before is Map && before['agent'] is! Map) {
      return null;
    }
    final created = j['createdSkills'];
    final target = j['targetBefore'];
    final skillUsers = j['skillUsers'];
    final savedContent = j['savedContent'];
    return AppliedChange(
      targetType: type,
      targetId: id,
      before: before is Map ? before.cast<String, Object?>() : null,
      createdSkillIds: created is List
          ? created.whereType<String>().toList()
          : const [],
      targetBefore: target is String ? target : null,
      at: at,
      skillUsers: {
        if (skillUsers is Map)
          for (final e in skillUsers.entries)
            if (e.key is String && e.value is List)
              e.key as String: (e.value as List).whereType<String>().toList(),
      },
      savedContent: {
        if (savedContent is Map)
          for (final e in savedContent.entries)
            if (e.key is String && e.value is Map)
              e.key as String: (e.value as Map).cast<String, Object?>(),
      },
    );
  }
}

/// An MCP server the Workshop helper suggests adding (owner, 2026-11-16,
/// request 35): what its card in the reply shows, and what Set up fills in
/// the add-server page. It has no state of its own and saves nothing:
/// whether the server was added is read from the user's servers. Kept with
/// its reply version, never sent to a model.
class McpServerProposal {
  const McpServerProposal({
    required this.id,
    required this.title,
    required this.url,
    this.authKind = 'none',
    this.headerName,
    required this.publisher,
    this.official = false,
    this.publisherDomain,
    required this.sourceUrl,
    this.keyHelp = '',
    required this.summary,
  });

  final String id;
  final String title;

  /// The Streamable HTTP endpoint, without a key in it.
  final String url;

  /// `McpAuthKind`'s name: none, bearer, header or url.
  final String authKind;
  final String? headerName;

  /// Who the helper says runs the server.
  final String publisher;

  /// The helper's claim that [publisher] is the service the server connects
  /// to, on its own [publisherDomain]; Buddy shows it only when [url] and
  /// [sourceUrl] are both on that domain.
  final bool official;
  final String? publisherDomain;

  /// Where the helper found the server (vendor docs, a registry entry).
  final String sourceUrl;

  /// What key the user needs and where to get it, in their language.
  final String keyHelp;

  /// Why, in one line.
  final String summary;

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'url': url,
    'auth': authKind,
    'header': ?headerName,
    'publisher': publisher,
    if (official) 'official': true,
    'domain': ?publisherDomain,
    'source': sourceUrl,
    if (keyHelp.isNotEmpty) 'key': keyHelp,
    'summary': summary,
  };

  static McpServerProposal? fromJson(Object? j) {
    if (j is! Map) return null;
    String? s(String k) => j[k] is String ? j[k] as String : null;
    final id = s('id'), title = s('title'), url = s('url');
    if (id == null || title == null || url == null) return null;
    return McpServerProposal(
      id: id,
      title: title,
      url: url,
      authKind: s('auth') ?? 'none',
      headerName: s('header'),
      publisher: s('publisher') ?? '',
      official: j['official'] == true,
      publisherDomain: s('domain'),
      sourceUrl: s('source') ?? '',
      keyHelp: s('key') ?? '',
      summary: s('summary') ?? '',
    );
  }

  static List<McpServerProposal> listFromJson(Object? j) => [
    if (j is List)
      for (final raw in j) ?fromJson(raw),
  ];
}

class ToolResultPart extends ContentPart {
  const ToolResultPart(this.callId, this.result);
  final String callId;
  final String result;
}

class Message {
  const Message({required this.role, required this.parts, this.modelRef});

  final Role role;
  final List<ContentPart> parts;
  final String? modelRef;

  String get text => parts.whereType<TextPart>().map((p) => p.text).join();
}
