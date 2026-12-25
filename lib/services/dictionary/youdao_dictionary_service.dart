import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/log.dart';
import '../../features/dictionary/dictionary_entry.dart';
import '../../ui/source_attribution.dart';
import '../llm/llm_service.dart' show LlmCancelToken;
import '../weather/tool_service_failure.dart';
import 'word_audio_cache.dart';

/// Fast, free, structured dictionary lookups from Youdao's public JSON API
/// (bilingual EN<->ZH, IPA/pinyin, Collins senses, phrases, example sentences),
/// with the Free Dictionary API (dictionaryapi.dev) as an English supplement
/// when Youdao returns no structured senses. Returns null when nothing usable
/// is found, so the caller can fall back to the LLM path.
///
/// NOTE: dict.youdao.com/jsonapi is an unofficial/undocumented endpoint.
/// Failures are typed separately from no result; the LLM can still cover gaps.
class YoudaoDictionaryService {
  YoudaoDictionaryService(this._dio);
  final Dio _dio;

  static final _cjk = RegExp(r'[\u4e00-\u9fff]');

  /// zh2en when the input contains any CJK character, else en2zh.
  static DictDirection detectDirection(String input) =>
      _cjk.hasMatch(input) ? DictDirection.zh2en : DictDirection.en2zh;

  /// A phrase (skip pronunciation audio + the phrases chip section) when it has
  /// whitespace or is unusually long.
  static bool isPhrase(String input) =>
      input.trim().contains(' ') || input.trim().length > 30;

  /// Youdao dictvoice audio URL for a single English word (type 1=UK, 2=US).
  static String audioUrl(String word, {required bool us}) =>
      'https://dict.youdao.com/dictvoice?audio=${Uri.encodeQueryComponent(word)}'
      '&type=${us ? 2 : 1}';

  Options get _opts => Options(
    responseType: ResponseType.json,
    receiveTimeout: const Duration(seconds: 8),
    sendTimeout: const Duration(seconds: 8),
  );

  /// The recordings fetched this run.
  late final WordAudioCache _audio = WordAudioCache(fetch: _fetchAudio);

  /// The dictvoice recording at [url] ([audioUrl]) as a file in Buddy's temp
  /// folder, which the caller plays and never deletes: it is kept for the run
  /// ([WordAudioCache]), so a repeat tap plays it with no request.
  ///
  /// The lookups' own client fetches it, with their headers and timeouts, no
  /// cookies, the proxy they use and the certificate checked. Handed the URL,
  /// the platform's media player fetched it itself, sending a User-Agent
  /// that names the OS, its media stack and on Apple devices the locale, and
  /// on Linux without checking the certificate (PA-api-1).
  Future<File> downloadAudio(String url) => _audio.file(url);

  Future<List<int>> _fetchAudio(String url) async {
    final response = await _dio.get<List<int>>(
      url,
      options: Options(
        responseType: ResponseType.bytes,
        receiveTimeout: const Duration(seconds: 8),
        sendTimeout: const Duration(seconds: 8),
      ),
    );
    // A web page or an error body answered with 200 (a captive portal, a
    // rate limit) is not a recording: kept, every repeat tap would fail.
    final type = response.headers.value(Headers.contentTypeHeader) ?? '';
    if (RegExp(r'^text/|json|html|xml', caseSensitive: false).hasMatch(type)) {
      throw FormatException('not a pronunciation recording: $type');
    }
    return response.data ?? const [];
  }

  /// Looks [word] up. Returns a structured [YoudaoEntry] or null on
  /// no result. Request failures throw [ToolServiceFailure].
  Future<YoudaoEntry?> lookup(String word, {LlmCancelToken? cancel}) async {
    final term = word.trim();
    if (term.isEmpty || cancel?.isCancelled == true) return null;
    final direction = detectDirection(term);
    try {
      final entry = direction == DictDirection.en2zh
          ? await _lookupEnZh(term, cancel?.dioToken)
          : await _lookupZhEn(term, cancel?.dioToken);
      return (entry == null || entry.isEmpty) ? null : entry;
    } catch (e, s) {
      if (cancel?.isCancelled == true) return null;
      AppLog.error('dictionary', 'youdao lookup failed for "$term"', e, s);
      throw ToolServiceFailure(e);
    }
  }

  Future<Map<String, dynamic>?> _jsonapi(
    String word, {
    String? le,
    CancelToken? cancel,
  }) async {
    final params = <String, String>{
      'q': word,
      'doctype': 'json',
      'jsonversion': '2',
    };
    if (le != null) params['le'] = le;
    final resp = await _dio.get<Map<String, dynamic>>(
      'https://dict.youdao.com/jsonapi',
      queryParameters: params,
      options: _opts,
      cancelToken: cancel,
    );
    return resp.data;
  }
  // ---- EN -> ZH ------------------------------------------------------------

  Future<YoudaoEntry?> _lookupEnZh(String word, CancelToken? cancel) async {
    final json = await _jsonapi(word, cancel: cancel);
    if (json == null) return null;
    var entry = parseEnZh(json, word);
    // Free Dictionary supplement when Collins gave no senses (network — kept
    // out of the pure parser).
    if (entry.entries.isEmpty && !entry.isPhrase) {
      final fd = await _freeDictionary(word, cancel);
      if (fd != null && fd.isNotEmpty) {
        entry = entry.copyWith(entries: fd);
      }
    }
    return entry;
  }

  /// Pure parser for the en2zh Youdao `jsonapi` response — no network, so it's
  /// unit-testable with fixtures. [word] is the fallback headword.
  static YoudaoEntry parseEnZh(Map<String, dynamic> json, String word) {
    final phrase = isPhrase(word);

    final ec = json['ec'] as Map<String, dynamic>?;
    final w = _firstWord(ec?['word']);
    // `return-phrase` is sometimes a plain String, sometimes a {l:{i:...}} node.
    final headword =
        (w?['return-phrase'] is String
            ? (w!['return-phrase'] as String).trim()
            : _liText(w?['return-phrase'])) ??
        word;

    final definitions = <String>[];
    for (final tr in (w?['trs'] as List? ?? const [])) {
      final line = _ecTrText(tr);
      if (line != null && line.isNotEmpty) definitions.add(line);
    }

    // Collins primary senses. Collins is an English learner's dictionary, so
    // its `definition` is ENGLISH (an English gloss of the English headword) —
    // store it as definitionEn. The Chinese meanings come from ec.trs
    // (entry.definitions). Mislabeling this as definitionZh put English text in
    // the Chinese section.
    final entries = <SenseEntry>[];
    final collins = json['collins_primary'] as Map<String, dynamic>?;
    for (final gram in (collins?['gramcat'] as List? ?? const [])) {
      if (gram is! Map) continue;
      final rawPos = (gram['partofspeech'] as String?)?.trim() ?? '';
      final pos = rawPos.isEmpty ? null : abbrevPos(rawPos);
      for (final sense in (gram['senses'] as List? ?? const [])) {
        if (sense is! Map) continue;
        final defEn = (sense['definition'] as String?)?.trim();
        final examples = <ExamplePair>[];
        for (final ex in (sense['examples'] as List? ?? const [])) {
          if (ex is! Map) continue;
          final en = _stripTags((ex['example'] as String?) ?? '');
          final tzh = (ex['translation'] as String?)?.trim() ?? '';
          if (en.isNotEmpty) examples.add(ExamplePair(en: en, zh: tzh));
        }
        if ((defEn != null && defEn.isNotEmpty) || examples.isNotEmpty) {
          entries.add(
            SenseEntry(
              pos: pos,
              definitionEn: defEn,
              examples: examples,
              sources: const [
                SourceAttribution(
                  title: 'Collins (via Youdao)',
                  url: 'https://www.collinsdictionary.com',
                  contribution: SourceContribution.learnerSenses,
                ),
              ],
            ),
          );
        }
      }
    }

    // Related phrases.
    final phrases = <PhraseRef>[];
    if (!phrase) {
      final phrs = json['phrs'] as Map<String, dynamic>?;
      for (final p in (phrs?['phrs'] as List? ?? const [])) {
        final pr = (p is Map) ? p['phr'] : null;
        if (pr is! Map) continue;
        final head = _liText(pr['headword']);
        String gloss = '';
        final trs = pr['trs'];
        if (trs is List && trs.isNotEmpty && trs.first is Map) {
          gloss = _liText((trs.first as Map)['tr']) ?? '';
        }
        if (head != null && head.isNotEmpty) {
          phrases.add(PhraseRef(head: head, gloss: gloss));
        }
      }
    }

    final examples = _blngExamples(json);

    final us = (w?['usphone'] as String?)?.trim();
    final uk = (w?['ukphone'] as String?)?.trim();

    return YoudaoEntry(
      word: headword,
      direction: DictDirection.en2zh,
      isPhrase: phrase,
      definitions: definitions,
      entries: entries,
      phrases: phrases,
      examples: examples,
      ipaUs: (us != null && us.isNotEmpty) ? '/$us/' : null,
      ipaUk: (uk != null && uk.isNotEmpty) ? '/$uk/' : null,
      audioUs: phrase ? null : audioUrl(headword, us: true),
      audioUk: phrase ? null : audioUrl(headword, us: false),
    );
  }

  /// The Chinese gloss text for one `ec.word.trs` entry.
  static String? _ecTrText(Object? tr) {
    if (tr is! Map) return null;
    final t = tr['tr'];
    if (t is List && t.isNotEmpty && t.first is Map) {
      final i = (t.first as Map)['l']?['i'];
      if (i is List) return i.whereType<String>().join().trim();
      if (i is String) return i.trim();
    }
    return null;
  }

  // ---- ZH -> EN ------------------------------------------------------------

  Future<YoudaoEntry?> _lookupZhEn(String word, CancelToken? cancel) async {
    final results = await Future.wait([
      _jsonapi(word, le: 'eng', cancel: cancel),
      _suggest(word, cancel).catchError((_) => null),
    ]);
    final json = results[0];
    final suggest = results[1];
    if (json == null) return null;
    return parseZhEn(json, word, suggest: suggest);
  }

  /// Pure parser for the zh2en `jsonapi` response — no network, so it's directly
  /// testable against a captured payload. The en2zh side has had [parseEnZh] for
  /// this reason; the zh side used to parse inline inside the network call, which
  /// left the Chinese meanings/pinyin with no test coverage at all.
  static YoudaoEntry parseZhEn(
    Map<String, dynamic> json,
    String word, {
    Map<String, dynamic>? suggest,
  }) {
    final phrase = isPhrase(word);

    final ceNew = json['ce_new'] as Map<String, dynamic>?;
    final ce = json['ce'] as Map<String, dynamic>?;
    final w = _firstWord(ceNew?['word']) ?? _firstWord(ce?['word']);
    final pinyin = (w?['phone'] as String?)?.trim();

    final definitions = <String>[];
    for (final tr in (w?['trs'] as List? ?? const [])) {
      final line = _ceTrText(tr);
      if (line != null && line.isNotEmpty) definitions.add(line);
    }

    final phrases = <PhraseRef>[];
    if (!phrase && suggest != null) {
      final data = suggest['data'] as Map<String, dynamic>?;
      for (final e in (data?['entries'] as List? ?? const [])) {
        if (e is! Map) continue;
        final head = (e['entry'] as String?)?.trim();
        final gloss = (e['explain'] as String?)?.trim();
        if (head != null && head.isNotEmpty) {
          phrases.add(PhraseRef(head: head, gloss: gloss ?? ''));
        }
      }
    }

    final examples = _blngExamples(json);

    return YoudaoEntry(
      word: word,
      direction: DictDirection.zh2en,
      isPhrase: phrase,
      definitions: definitions,
      phrases: phrases,
      examples: examples,
      pinyin: (pinyin != null && pinyin.isNotEmpty) ? pinyin : null,
    );
  }

  /// One `ce`/`ce_new` translation line, e.g. "（假使; 假定） suppose; assume; …".
  ///
  /// `l.i` comes in two shapes. Sometimes it is plain strings, but often the
  /// words are LINK OBJECTS — `{"#text": "enlarge", "@action": "link", …}` —
  /// interleaved with empty strings, and the Chinese gloss hangs off the
  /// sibling `#tran` instead. Keeping only `whereType<String>()` dropped every
  /// link object, so a word whose senses are all links (变大, 我的, 自然的 …)
  /// parsed to an EMPTY definition list and the meaning vanished from the card.
  static String? _ceTrText(Object? tr) {
    if (tr is! Map) return null;
    final t = tr['tr'];
    if (t is! List || t.isEmpty || t.first is! Map) return null;
    final l = (t.first as Map)['l'];
    final i = (l is Map) ? l['i'] : null;

    final sb = StringBuffer();
    if (i is String) {
      sb.write(i);
    } else if (i is List) {
      for (final part in i) {
        if (part is String) {
          sb.write(part);
        } else if (part is Map && part['#text'] is String) {
          // The actual word, when Youdao wraps it as a dictionary link.
          sb.write(part['#text'] as String);
        }
      }
    }
    var text = _stripTags(sb.toString());

    // The Chinese gloss for a link-shaped line lives on `#tran`; without it the
    // row would read as bare English with no meaning attached.
    final tran = (l is Map) ? l['#tran'] : null;
    if (tran is String && tran.trim().isNotEmpty) {
      final g = _stripTags(tran);
      if (g.isNotEmpty) text = text.isEmpty ? g : '$text $g';
    }
    return text.isEmpty ? null : text;
  }

  Future<Map<String, dynamic>?> _suggest(
    String word,
    CancelToken? cancel,
  ) async {
    final resp = await _dio.get<Map<String, dynamic>>(
      'https://dict.youdao.com/suggest',
      queryParameters: {'num': '10', 'doctype': 'json', 'q': word, 'le': 'zh'},
      options: _opts,
      cancelToken: cancel,
    );
    return resp.data;
  }

  // ---- shared --------------------------------------------------------------

  /// Bilingual example sentences from `blng_sents_part`.
  static List<ExamplePair> _blngExamples(Map<String, dynamic> json) {
    final part = json['blng_sents_part'] as Map<String, dynamic>?;
    final pairs = part?['sentence-pair'] as List? ?? const [];
    final out = <ExamplePair>[];
    for (final p in pairs) {
      if (p is! Map) continue;
      final en = _stripTags((p['sentence'] as String?) ?? '');
      final zh = _stripTags((p['sentence-translation'] as String?) ?? '');
      if (en.isNotEmpty || zh.isNotEmpty) out.add(ExamplePair(en: en, zh: zh));
    }
    return out;
  }

  /// The first word-object from a Youdao `word` field, which may be a List of
  /// maps or a single map.
  static Map<String, dynamic>? _firstWord(Object? wl) {
    if (wl is List && wl.isNotEmpty && wl.first is Map) {
      return (wl.first as Map).cast<String, dynamic>();
    }
    if (wl is Map) return wl.cast<String, dynamic>();
    return null;
  }

  static final _tag = RegExp(r'<[^>]+>');
  static String _stripTags(String s) => s.replaceAll(_tag, '').trim();

  /// Extracts display text from Youdao's `{l: {i: ...}}` shape (used for
  /// phrase heads/glosses), where `i` may be a String, a List of Strings, or a
  /// List of `{...}` fragments. Tolerant: returns null when nothing textual.
  static String? _liText(Object? node) {
    if (node is String) return node.trim().isEmpty ? null : node.trim();
    if (node is! Map) return null;
    final l = node['l'];
    final i = (l is Map) ? l['i'] : null;
    if (i is String) return i.trim().isEmpty ? null : i.trim();
    if (i is List) {
      final sb = StringBuffer();
      for (final part in i) {
        if (part is String) {
          sb.write(part);
        } else if (part is Map && part['#text'] is String) {
          sb.write(part['#text'] as String);
        }
      }
      final s = sb.toString().trim();
      return s.isEmpty ? null : s;
    }
    return null;
  }

  /// supplement Youdao when Collins had nothing.
  Future<List<SenseEntry>?> _freeDictionary(
    String word,
    CancelToken? cancel,
  ) async {
    try {
      final resp = await _dio.get<List<dynamic>>(
        'https://api.dictionaryapi.dev/api/v2/entries/en/'
        '${Uri.encodeComponent(word)}',
        options: _opts,
        cancelToken: cancel,
      );
      final data = resp.data;
      if (data == null || data.isEmpty) return null;
      final out = <SenseEntry>[];
      for (final entry in data) {
        if (entry is! Map) continue;
        final licence = entry['license'];
        final licenceName = licence is Map ? licence['name'] as String? : null;
        final licenceUrl = licence is Map ? licence['url'] as String? : null;
        final urls = (entry['sourceUrls'] as List? ?? const [])
            .whereType<String>()
            .toList();
        final sources = [
          SourceAttribution(
            title: 'Free Dictionary API',
            url: 'https://dictionaryapi.dev',
            contribution: SourceContribution.learnerSenses,
          ),
          for (final url in urls)
            SourceAttribution(
              title: Uri.tryParse(url)?.host ?? url,
              url: url,
              contribution: SourceContribution.learnerSenses,
              licence: licenceName,
              licenceUrl: licenceUrl,
            ),
          if (urls.isEmpty && licenceName != null)
            SourceAttribution(
              title: 'Free Dictionary API',
              url: 'https://dictionaryapi.dev',
              contribution: SourceContribution.learnerSenses,
              licence: licenceName,
              licenceUrl: licenceUrl,
            ),
        ];
        for (final meaning in (entry['meanings'] as List? ?? const [])) {
          if (meaning is! Map) continue;
          final pos = abbrevPos((meaning['partOfSpeech'] as String?) ?? '');
          for (final d in (meaning['definitions'] as List? ?? const [])) {
            if (d is! Map) continue;
            final def = (d['definition'] as String?)?.trim();
            if (def == null || def.isEmpty) continue;
            final ex = (d['example'] as String?)?.trim();
            out.add(
              SenseEntry(
                pos: pos,
                sources: sources,
                definitionEn: def,
                examples: (ex != null && ex.isNotEmpty)
                    ? [ExamplePair(en: ex)]
                    : const [],
              ),
            );
          }
        }
      }
      return out.isEmpty ? null : out;
    } catch (_) {
      return null; // supplement only — silent on failure
    }
  }

  /// 'verb' -> 'v.'. Shared with the Forms & Synonyms card, which shows the
  /// same abbreviations as the meaning rows.
  ///
  /// The card's labels come from a model, so they are often GRAMMATICAL rather
  /// than a bare part of speech — "plural noun", "past tense", "3rd person
  /// singular present". Those are matched too, and anything unrecognised is
  /// abbreviated word-by-word so it still reads as a short tag.
  static String abbrevPos(String pos) {
    final key = pos.toLowerCase().trim();
    const exact = {
      'noun': 'n.',
      'verb': 'v.',
      'adjective': 'adj.',
      'adverb': 'adv.',
      'pronoun': 'pron.',
      'preposition': 'prep.',
      'conjunction': 'conj.',
      'interjection': 'interj.',
      'determiner': 'det.',
      'article': 'art.',
      'exclamation': 'excl.',
      'plural': 'pl.',
      'plural noun': 'n. pl.',
      'past': 'pt.',
      'past tense': 'pt.',
      'past participle': 'pp.',
      'present participle': 'prp.',
      'present tense': 'pres.',
      '3rd person singular': '3sg.',
      '3rd person singular present': '3sg.',
      'third person singular': '3sg.',
      'comparative': 'comp.',
      'superlative': 'sup.',
      'gerund': 'ger.',
      'singular': 'sg.',
    };
    final hit = exact[key];
    if (hit != null) return hit;
    // Unknown multi-word label: abbreviate each recognised part ("plural verb"
    // -> "pl. v.") and leave the rest as-is.
    final parts = key.split(RegExp(r'\s+'));
    if (parts.length > 1) {
      return parts.map((w) => exact[w] ?? w).join(' ');
    }
    return pos;
  }
}

final youdaoDictionaryServiceProvider = Provider<YoudaoDictionaryService>(
  (ref) => YoudaoDictionaryService(Dio(toolBaseOptions())),
);
