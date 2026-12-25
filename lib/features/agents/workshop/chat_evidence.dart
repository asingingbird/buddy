import 'dart:convert';
import 'dart:ui' show Locale;

import '../../../data/repos/session_repo.dart';
import '../../../domain/llm/message.dart';
import '../../../domain/search/search.dart' show Citation;
import '../../../l10n/app_localizations.dart';
import '../../chat/mcp_chat_tools.dart';

/// A conversation as the Workshop's evidence (design §7.3): every turn, as
/// "User:" or "Agent:" lines. Nothing is shortened; a reply the user hid
/// (Report → Hide) is left out, as later turns leave it out. The user can
/// detach the chat before sending.
String chatEvidenceTranscript(
  Iterable<({Role role, String text, bool hidden})> turns,
) => _chatBlocks(turns).join('\n\n');

/// How many paragraphs each turn of [chatEvidenceTranscript] takes, kept
/// with the attached chat ([AttachedLabel.spans]) so its preview tells the
/// turns apart whatever their text holds (REG-276 line 19).
List<int> chatEvidenceSpans(
  Iterable<({Role role, String text, bool hidden})> turns,
) => _spans(_chatBlocks(turns));

List<String> _chatBlocks(
  Iterable<({Role role, String text, bool hidden})> turns,
) => [
  for (final t in turns)
    if (!t.hidden && t.text.trim().isNotEmpty)
      '${t.role == Role.user ? 'User' : 'Agent'}: ${t.text.trim()}',
];

List<int> _spans(List<String> blocks) => [
  for (final b in blocks) b.split('\n\n').length,
];

/// [chatEvidenceTranscript] of a saved chat (the Workshop's attached chat or
/// Draw session): each reply as the version the user left shown, as Chat
/// reopens it. [firstId] is the id of the chat's first message, which may be
/// a summary seed ([chatTextForModels]).
String storedChatEvidenceTranscript(
  List<StoredMessage> stored, {
  String? firstId,
}) => chatEvidenceTranscript(_storedTurns(stored, firstId));

/// [chatEvidenceSpans] of [storedChatEvidenceTranscript].
List<int> storedChatEvidenceSpans(
  List<StoredMessage> stored, {
  String? firstId,
}) => chatEvidenceSpans(_storedTurns(stored, firstId));

List<({Role role, String text, bool hidden})> _storedTurns(
  List<StoredMessage> stored,
  String? firstId,
) => [
  for (final s in stored)
    (
      role: s.message.role,
      text: chatTextForModels(
        shownStoredVersion(s)?.text ?? s.message.text,
        role: s.message.role,
        first: s.id == firstId,
      ),
      hidden: s.hidden,
    ),
];

/// The heading Continue in a new chat with a summary starts the new chat's
/// first message with, as models read it (Chat's later turns, a later
/// summary, the Workshop's attached chat and Improve from this chat):
/// English whatever the app's language, as Lookup's headings are (DATA-62;
/// owner, 2026-11-26: nothing implicit about the user goes to a model). The
/// chat shows it in the app's language (`chatSummarySeed`).
final summarySeedHeading = _english.chatSummarySeed;

/// The summary heading in each of the app's languages, as a summary chat
/// was written with it.
final _summarySeedHeadings = {
  for (final locale in AppLocalizations.supportedLocales)
    lookupAppLocalizations(locale).chatSummarySeed,
};

/// The heading [text], a message from [role], starts with when it is a
/// summary seed (the assistant's, starting with the summary heading in one
/// of the app's languages and a blank line); else null.
String? _seedHeading(Role role, String text) => role == Role.assistant
    ? _summarySeedHeadings.where((h) => text.startsWith('$h\n\n')).firstOrNull
    : null;

/// [text], a chat message from [role], as models read it: the chat's
/// [first] message, when it is a summary seed, starts with
/// [summarySeedHeading]; any other text is unchanged.
String chatTextForModels(
  String text, {
  required Role role,
  required bool first,
}) => switch (first ? _seedHeading(role, text) : null) {
  final heading? => '$summarySeedHeading${text.substring(heading.length)}',
  null => text,
};

/// Whether [stored], a chat's messages, start with a summary seed.
bool startsWithSummarySeed(List<StoredMessage> stored) => switch (stored) {
  [final first, ...] =>
    _seedHeading(
          first.message.role,
          shownStoredVersion(first)?.text ?? first.message.text,
        ) !=
        null,
  _ => false,
};

/// [title], the title of a chat that a summary [seeded], as models read it:
/// the provisional title Buddy gives it (the summary heading in the app's
/// language, until the first message) as [summarySeedHeading].
String chatTitleForModels(String title, {required bool seeded}) =>
    seeded && _summarySeedHeadings.contains(title) ? summarySeedHeading : title;

/// [text], an attached chat's turn as the helper reads it, as its preview
/// shows it: the summary heading the helper reads in English
/// ([summarySeedHeading]) in the app's language ([l10n]), as the chat shows
/// it.
String summarySeedForDisplay(String text, AppLocalizations l10n) =>
    text.startsWith('$summarySeedHeading\n\n')
    ? '${l10n.chatSummarySeed}${text.substring(summarySeedHeading.length)}'
    : text;

/// One saved Draw card as [drawEvidenceTranscript] reads it: its prompt, the
/// model's display name (null when [modelRemoved]: the app no longer has
/// it), the settings it was asked with (a stored `Drawing.request`), how
/// many pictures it made, the words the model sent with them, and whether
/// the user hid it (Report → Hide).
typedef DrawEvidenceCard = ({
  String prompt,
  String? model,
  bool modelRemoved,
  Map<String, dynamic> request,
  int pictures,
  List<String> notes,
  bool hidden,
});

/// An attached Draw session's [title] as the helper reads it: an untitled
/// one as the sheet lists it, in English, whatever the app's language
/// (AGT-56; the helper reads its Draw lines in English too).
String attachedDrawTitle(String title) =>
    title.isEmpty ? _english.commonUntitled : title;

/// A Draw session as the Workshop's evidence: each card's prompt as a
/// "User:" line, then what Draw made of it as a "Draw:" line (the pictures'
/// count, the model, the settings asked for, and any words the model sent
/// with them). The pictures themselves aren't sent. A card the user hid
/// gives its prompt only, as Share shares it.
String drawEvidenceTranscript(Iterable<DrawEvidenceCard> cards) =>
    _drawBlocks(cards).join('\n\n');

/// [chatEvidenceSpans] of [drawEvidenceTranscript].
List<int> drawEvidenceSpans(Iterable<DrawEvidenceCard> cards) =>
    _spans(_drawBlocks(cards));

/// The parts of each "Draw:" line of [drawEvidenceTranscript], in order,
/// kept with the attached session ([AttachedLabel.draws]) so its preview
/// words them in the app's language (owner, 2026-11-18, REG-276.21 A).
List<AttachedDrawLine> drawEvidenceLines(Iterable<DrawEvidenceCard> cards) => [
  for (final c in cards)
    if (!c.hidden) AttachedDrawLine.of(c),
];

List<String> _drawBlocks(Iterable<DrawEvidenceCard> cards) => [
  for (final c in cards) ...[
    if (c.prompt.trim().isNotEmpty) 'User: ${c.prompt.trim()}',
    if (!c.hidden) 'Draw: ${AttachedDrawLine.of(c).words(_english)}',
  ],
];

/// The helper always reads a Draw line in English.
final _english = lookupAppLocalizations(const Locale('en'));

/// What one attached Draw card made, as its "Draw:" line's parts: how many
/// pictures, the model's name, the settings it was asked with, and each
/// different text the model sent with them. The helper reads it in English
/// ([drawEvidenceTranscript]); the attached session's preview words it in
/// the app's language from the same parts ([words]; owner, 2026-11-18,
/// REG-276.21 A).
class AttachedDrawLine {
  const AttachedDrawLine({
    required this.pictures,
    this.model,
    this.modelRemoved = false,
    this.aspectRatio,
    this.imageSize,
    this.size,
    this.quality,
    this.asked,
    this.references = 0,
    this.mask = false,
    this.notes = const [],
  });

  /// Card [c]'s line: the settings its stored request was asked with
  /// (`Drawing.request`), and its notes.
  factory AttachedDrawLine.of(DrawEvidenceCard c) {
    final r = c.request;
    String? text(Object? v) => v is String && v.isNotEmpty ? v : null;
    return AttachedDrawLine(
      pictures: c.pictures,
      model: c.modelRemoved ? null : c.model,
      modelRemoved: c.modelRemoved,
      aspectRatio: text(r['aspectRatio']),
      imageSize: text(r['imageSize']),
      size: text(r['size']),
      quality: switch (r['quality']) {
        final String v when v.isNotEmpty && v != 'auto' => v,
        _ => null,
      },
      asked: switch (r['n']) {
        final num n => n.toInt(),
        _ => null,
      },
      // Pictures Draw could not store were still part of the request
      // (DRAW-41 line 1): counted here, as the reopened card counts them.
      references:
          switch (r['referenceIds']) {
            final List<Object?> ids => ids.whereType<String>().length,
            _ => 0,
          } +
          switch (r['unstoredReferences']) {
            final List<Object?> places => places.whereType<num>().length,
            _ => 0,
          },
      mask: r['maskId'] is String || r['maskUnstored'] == true,
      // Each different note once: some backends give every picture of a
      // response the same words (REG-276 line 20).
      notes: {
        for (final n in c.notes)
          if (n.trim().isNotEmpty) n.trim(),
      }.toList(),
    );
  }

  final int pictures;

  /// The model's name as Buddy shows it; null when not known.
  final String? model;

  /// The app no longer has the model: it is named "Removed model" in the
  /// line's language ([words]), so the helper reads it in English and the
  /// preview in the app's language (AGT-56). A line saved before keeps the
  /// name it was saved with ([model]).
  final bool modelRemoved;

  /// The settings asked for, as Draw stores them; null when not set.
  final String? aspectRatio;
  final String? imageSize;
  final String? size;

  /// `low`, `medium` or `high`; null for `auto`.
  final String? quality;

  /// How many pictures were asked for.
  final int? asked;
  final int references;

  /// Whether it edited the area a mask marks.
  final bool mask;

  /// The model's own words, each different one once, never translated.
  final List<String> notes;

  /// The line in [l10n]'s language: "2 pictures by Gemini 2.5 Flash Image
  /// (aspect ratio 1:1, 2 asked for). The model said: …", or "Gemini 2.5
  /// Flash Image 生成了 2 张图片（宽高比 1:1，要求 2 张）。模型说：…".
  String words(AppLocalizations l10n) {
    final pictures = l10n.workshopAttachedDrawPictures(this.pictures);
    final made = switch (modelRemoved ? l10n.removedModel : model) {
      final model? => l10n.workshopAttachedDrawBy(pictures, model),
      null => l10n.workshopAttachedDrawMade(pictures),
    };
    final settings = [
      if (aspectRatio case final v?) l10n.workshopAttachedDrawAspectRatio(v),
      if (imageSize case final v?) l10n.workshopAttachedDrawImageSize(v),
      if (size case final v?) l10n.workshopAttachedDrawSize(v),
      if (quality case final v?) l10n.workshopAttachedDrawQuality(v),
      if (asked case final n?) l10n.workshopAttachedDrawAsked(n),
      if (references > 0) l10n.workshopAttachedDrawReferences(references),
      if (mask) l10n.workshopAttachedDrawMask,
    ];
    return [
      if (settings.isEmpty)
        l10n.workshopAttachedDrawLineBare(made)
      else
        l10n.workshopAttachedDrawLine(
          made,
          settings.join(l10n.workshopAttachedDrawSettingSeparator),
        ),
      for (final n in notes) l10n.workshopAttachedDrawNote(n),
    ].join(l10n.sentenceSeparator);
  }

  Map<String, Object?> toJson() => {
    'pictures': pictures,
    'model': ?model,
    if (modelRemoved) 'modelRemoved': true,
    'aspectRatio': ?aspectRatio,
    'imageSize': ?imageSize,
    'size': ?size,
    'quality': ?quality,
    'asked': ?asked,
    if (references > 0) 'references': references,
    if (mask) 'mask': true,
    if (notes.isNotEmpty) 'notes': notes,
  };

  /// [json] read back ([toJson]), or null when it isn't one.
  static AttachedDrawLine? fromJson(Object? json) {
    if (json is! Map || json['pictures'] is! int) return null;
    String? text(String key) => switch (json[key]) {
      final String v => v,
      _ => null,
    };
    final notes = json['notes'];
    if (notes != null && (notes is! List || notes.any((n) => n is! String))) {
      return null;
    }
    return AttachedDrawLine(
      pictures: json['pictures'] as int,
      model: text('model'),
      modelRemoved: json['modelRemoved'] == true,
      aspectRatio: text('aspectRatio'),
      imageSize: text('imageSize'),
      size: text('size'),
      quality: text('quality'),
      asked: switch (json['asked']) {
        final int n => n,
        _ => null,
      },
      references: switch (json['references']) {
        final int n => n,
        _ => 0,
      },
      mask: json['mask'] == true,
      notes: notes == null ? const [] : (notes as List).cast<String>(),
    );
  }
}

/// The line an attached chat or Draw session starts with, so the helper
/// knows what it is reading: its kind and [title] (an untitled one by its
/// kind alone, as its chip names it: "A chat with…", never a made-up
/// title), the agent a chat used, and how many of its [total] turns the user
/// chose.
String attachedSessionHeading({
  required bool draw,
  required String title,
  String? agent,
  required int chosen,
  required int total,
}) {
  final kind = draw ? 'A Draw session' : 'A chat';
  final titled = title.isEmpty ? '' : ' titled "$title"';
  final withAgent = agent == null ? '' : ' with the agent "$agent"';
  final turns = chosen == total
      ? (total == 1 ? 'its only turn' : 'all $total turns')
      : '$chosen of its $total turns';
  return '$kind$titled$withAgent: $turns.';
}

/// What the attached chat or Draw session's chip says, kept as its parts so
/// it reads in the app's language whenever it is shown: Improve from this
/// chat's time, or a chat's or Draw session's title and how many turns were
/// chosen. Saved with the request, and kept in the box's draft, as
/// [encoded].
class AttachedLabel {
  const AttachedLabel.time(String this.time, {this.minutes, this.spans})
    : kind = _time,
      title = null,
      turns = 0,
      draws = null;
  const AttachedLabel.chat(String this.title, this.turns, {this.spans})
    : kind = _chat,
      time = null,
      minutes = null,
      draws = null;
  const AttachedLabel.draw(
    String this.title,
    this.turns, {
    this.spans,
    this.draws,
  }) : kind = _draw,
       time = null,
       minutes = null;

  static const _time = 'time', _chat = 'chat', _draw = 'draw';

  final String kind;
  final String? time;
  final String? title;
  final int turns;

  /// Improve from this chat's time of day, in minutes after midnight, so
  /// its chip writes it in the app's language whenever it is shown (AGT-45
  /// line 3); null in a label saved before, whose [time] stays as written.
  final int? minutes;

  /// How many paragraphs each attached turn takes, at the transcript's end
  /// ([chatEvidenceSpans]), for the preview ([attachedTurns]); null in a
  /// label saved before.
  final List<int>? spans;

  /// A Draw session's "Draw:" lines as their parts, in order
  /// ([drawEvidenceLines]), so the preview words them in the app's language
  /// (owner, 2026-11-18, REG-276.21 A); null in a label saved before, whose
  /// preview shows the lines as the helper reads them.
  final List<AttachedDrawLine>? draws;

  String get encoded => jsonEncode(switch (kind) {
    _time => {'kind': kind, 'time': time, 'minutes': ?minutes, 'spans': ?spans},
    _ => {
      'kind': kind,
      'title': title,
      'turns': turns,
      'spans': ?spans,
      if (draws case final lines?)
        'draws': [for (final line in lines) line.toJson()],
    },
  });

  /// [stored] read back. Anything but this build's JSON reads as a time:
  /// requests saved before 2026-11-16 kept the chat's time alone.
  static AttachedLabel decode(String stored) {
    final Object? m;
    try {
      m = stored.startsWith('{') ? jsonDecode(stored) : null;
    } on FormatException {
      return AttachedLabel.time(stored);
    }
    final spans = switch (m) {
      {'spans': final List<Object?> list} when list.every((n) => n is int) =>
        list.cast<int>(),
      _ => null,
    };
    if (m case {
      'kind': final String kind,
      'title': final String title,
      'turns': final int turns,
    } when kind == _chat || kind == _draw) {
      final draws = switch (m) {
        {'draws': final List<Object?> list} => [
          for (final line in list) AttachedDrawLine.fromJson(line),
        ],
        _ => null,
      };
      return kind == _chat
          ? AttachedLabel.chat(title, turns, spans: spans)
          : AttachedLabel.draw(
              title,
              turns,
              spans: spans,
              draws: draws == null || draws.contains(null)
                  ? null
                  : draws.cast<AttachedDrawLine>(),
            );
    }
    if (m case {'kind': _time, 'time': final String time}) {
      return AttachedLabel.time(
        time,
        minutes: switch (m['minutes']) {
          final int n when n >= 0 && n < 24 * 60 => n,
          _ => null,
        },
        spans: spans,
      );
    }
    return AttachedLabel.time(stored);
  }

  /// Whether it is a Draw session.
  bool get draw => kind == _draw;

  /// Chat's or Draw's name in [l10n]'s language, the kind it is.
  String kindName(AppLocalizations l10n) => draw ? l10n.navDraw : l10n.navChat;

  /// Whether a chat or Draw session has no title, so goes by its kind.
  bool get _untitled => kind != _time && (title?.isEmpty ?? true);

  /// The chip's name, in [l10n]'s language: the title (an untitled one by
  /// its kind, "Chat" or "Draw"), or Improve from this chat's "Chat from
  /// 9:00".
  String name(AppLocalizations l10n) => switch (kind) {
    _time => l10n.workshopAttachedChatFrom(time!),
    _ => _untitled ? kindName(l10n) : title!,
  };

  /// The chip's detail after its name: how many turns were chosen, or null
  /// for Improve from this chat (every turn). A Draw session's prompts are
  /// counted as such, in Chinese "{count} 轮" rather than a chat's "轮对话"
  /// (owner, 2026-11-18, REG-276.17 A).
  String? detail(AppLocalizations l10n) => switch (kind) {
    _time => null,
    _draw => l10n.workshopAttachedDrawTurns(turns),
    _ => l10n.shareTurnCount(turns),
  };

  /// Under the preview's title: the kind and how many turns ("Chat · 3
  /// turns"), the turns alone when the name is already the kind ("Chat"
  /// over "3 turns"; owner, AGT-44 line 6 A), or null for Improve from this
  /// chat.
  String? subtitle(AppLocalizations l10n) => switch (detail(l10n)) {
    final d? when _untitled => d,
    final d? => '${kindName(l10n)} · $d',
    null => null,
  };

  /// The chip's tooltip and what a screen reader says: the whole title, the
  /// kind and how many turns ("Trip, Chat · 3 turns"; an untitled one's
  /// "Chat, 3 turns").
  String spoken(AppLocalizations l10n) => switch (subtitle(l10n)) {
    final s? => l10n.workshopAttachedSpoken(name(l10n), s),
    null => name(l10n),
  };
}

/// Who said a part of an attached transcript.
enum AttachedTurnRole { user, agent, draw }

/// An attached transcript ([chatEvidenceTranscript], [drawEvidenceTranscript])
/// back as its turns, for the chip's preview: by [spans], the paragraphs
/// each turn takes, kept with it (REG-276 line 19); else, as a label saved
/// before has none, each "User:", "Agent:" or "Draw:" paragraph with the
/// paragraphs after it that start with none of them (a reply's own blank
/// lines). The line the + panel's attachment starts with
/// ([attachedSessionHeading]) is left out: the chip already names it.
List<({AttachedTurnRole role, String text})> attachedTurns(
  String transcript, {
  List<int>? spans,
}) {
  const prefixes = {
    'User: ': AttachedTurnRole.user,
    'Agent: ': AttachedTurnRole.agent,
    'Draw: ': AttachedTurnRole.draw,
  };
  final blocks = transcript.split('\n\n');
  final turns = <({AttachedTurnRole role, String text})>[];
  final total = spans?.fold(0, (sum, n) => sum + n) ?? 0;
  if (spans != null && total <= blocks.length && spans.every((n) => n > 0)) {
    var at = blocks.length - total;
    for (final n in spans) {
      final turn = blocks.sublist(at, at + n).join('\n\n');
      at += n;
      final prefix = prefixes.keys.where(turn.startsWith).firstOrNull;
      if (prefix == null) break;
      turns.add((role: prefixes[prefix]!, text: turn.substring(prefix.length)));
    }
    if (turns.length == spans.length) return turns;
    turns.clear();
  }
  for (final block in blocks) {
    final prefix = prefixes.keys.where(block.startsWith).firstOrNull;
    if (prefix != null) {
      turns.add((
        role: prefixes[prefix]!,
        text: block.substring(prefix.length),
      ));
    } else if (turns.isNotEmpty) {
      final last = turns.removeLast();
      turns.add((role: last.role, text: '${last.text}\n\n$block'));
    }
  }
  return turns;
}

/// What a chat's replies took in from outside it, so a turn that sends them
/// starts as Chat's next turn in that chat would (MCP_PLAN §6.3): an attached
/// chat in the Workshop (REG-259), saved with the request it was attached to,
/// and a summary that continues a chat in a new one, saved with the summary
/// (UNC-326).
enum ChatEvidenceOutside {
  /// No web search, source or MCP output.
  none,

  /// A web search or a source, or a file the user attached that a summary
  /// was written from (SET-48 A): the turn starts untrusted.
  outsideTools,

  /// MCP output: web_fetch asks from the start too.
  toolOutput;

  /// Read back from [stored]; an absent or unknown value is [none].
  static ChatEvidenceOutside fromStored(String? stored) =>
      values.asNameMap()[stored] ?? none;

  /// As saved (`StoredMessageVersion.outside`): null for [none].
  String? get stored => this == none ? null : name;

  /// `ChatTurnRequest.startsUntrusted`.
  bool get startsUntrusted => this != none;

  /// `ChatTurnRequest.startsWithThirdPartyOutput`.
  bool get startsWithThirdPartyOutput => this == toolOutput;
}

/// [ChatEvidenceOutside] of a chat's [replies], as Chat counts its kept
/// replies: a hidden one is left out, as it is from the transcript. A reply
/// that is a summary counts what its own source took in ([carried]).
ChatEvidenceOutside chatEvidenceOutside(
  Iterable<
    ({
      List<SearchEntry> searches,
      Map<int, Citation> citations,
      List<ToolStep> toolSteps,
      bool hidden,
      ChatEvidenceOutside carried,
    })
  >
  replies,
) {
  var outside = ChatEvidenceOutside.none;
  for (final r in replies) {
    if (r.hidden) continue;
    if (r.carried == ChatEvidenceOutside.toolOutput ||
        mcpReplyHadToolOutput(r.toolSteps)) {
      return ChatEvidenceOutside.toolOutput;
    }
    if (r.carried == ChatEvidenceOutside.outsideTools ||
        mcpReplyUsedOutsideTools(
          searches: r.searches,
          citations: r.citations,
          toolSteps: r.toolSteps,
        )) {
      outside = ChatEvidenceOutside.outsideTools;
    }
  }
  return outside;
}

/// [chatEvidenceOutside] of a saved chat (the Workshop's attached chat): each
/// reply as the version the user left shown.
ChatEvidenceOutside storedChatEvidenceOutside(List<StoredMessage> stored) =>
    chatEvidenceOutside([
      for (final s in stored)
        switch (shownStoredVersion(s)) {
          final v? => (
            searches: v.searches,
            citations: v.citations,
            toolSteps: v.toolSteps,
            hidden: s.hidden,
            carried: ChatEvidenceOutside.fromStored(v.outside),
          ),
          null => (
            searches: s.searches,
            citations: s.citations,
            toolSteps: const <ToolStep>[],
            hidden: s.hidden,
            carried: ChatEvidenceOutside.none,
          ),
        },
    ]);

/// The version of [s] the user left shown, if it has versions.
StoredMessageVersion? shownStoredVersion(StoredMessage s) =>
    switch (s.versions) {
      final v? when s.selectedVersion >= 0 && s.selectedVersion < v.length =>
        v[s.selectedVersion],
      _ => null,
    };
