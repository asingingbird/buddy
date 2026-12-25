import 'package:flutter/foundation.dart';
import '../../ui/source_attribution.dart';

String? _str(Object? v) {
  if (v is String) return v.trim().isEmpty ? null : v.trim();
  return null;
}

List<String> _strList(Object? v) => v is List
    ? v
          .whereType<String>()
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList()
    : const [];

/// Lookup direction: English headword (glossed to Chinese) vs Chinese headword.
enum DictDirection { en2zh, zh2en }

/// A bilingual example sentence pair (either side may be empty).
@immutable
class ExamplePair {
  const ExamplePair({this.en = '', this.zh = ''});
  final String en;
  final String zh;

  Map<String, dynamic> toJson() => {'en': en, 'zh': zh};
  static ExamplePair fromJson(Object? raw) => raw is Map
      ? ExamplePair(en: _str(raw['en']) ?? '', zh: _str(raw['zh']) ?? '')
      : const ExamplePair();
}

/// A related phrase / idiom with a short gloss.
@immutable
class PhraseRef {
  const PhraseRef({required this.head, this.gloss = ''});
  final String head;
  final String gloss;

  Map<String, dynamic> toJson() => {'head': head, 'gloss': gloss};
  static PhraseRef? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final head = _str(raw['head']);
    if (head == null) return null;
    return PhraseRef(head: head, gloss: _str(raw['gloss']) ?? '');
  }
}

/// Wraps [word] in the clickable-word marker the enrichment Markdown uses, so
/// [AppMarkdown] renders it as a tappable span that looks the word up.
String markClickableWord(String word) => '[[$word]]';

/// One structured sense from the fast dictionary API (Collins / Free Dictionary):
/// part of speech + English and/or Chinese definition + examples.
@immutable
class SenseEntry {
  const SenseEntry({
    this.pos,
    this.definitionEn,
    this.definitionZh,
    this.examples = const [],
    this.synonyms = const [],
    this.antonyms = const [],
    this.sources = const [],
  });
  final String? pos;
  final String? definitionEn;
  final String? definitionZh;
  final List<ExamplePair> examples;
  final List<String> synonyms;
  final List<String> antonyms;
  final List<SourceAttribution> sources;

  Map<String, dynamic> toJson() => {
    if (pos != null) 'pos': pos,
    if (definitionEn != null) 'definitionEn': definitionEn,
    if (definitionZh != null) 'definitionZh': definitionZh,
    'examples': [for (final e in examples) e.toJson()],
    'synonyms': synonyms,
    'antonyms': antonyms,
    'sources': [for (final source in sources) source.toJson()],
  };

  static SenseEntry fromJson(Object? raw) {
    if (raw is! Map) return const SenseEntry();
    return SenseEntry(
      pos: _str(raw['pos']),
      definitionEn: _str(raw['definitionEn']),
      definitionZh: _str(raw['definitionZh']),
      examples: raw['examples'] is List
          ? [for (final e in raw['examples'] as List) ExamplePair.fromJson(e)]
          : const [],
      synonyms: _strList(raw['synonyms']),
      antonyms: _strList(raw['antonyms']),
      sources: raw['sources'] is List
          ? (raw['sources'] as List)
                .map(SourceAttribution.fromJson)
                .whereType<SourceAttribution>()
                .toList()
          : const [],
    );
  }
}

/// A single row in the structured enrichment data (forms or synonyms).
@immutable
class EnrichmentRow {
  const EnrichmentRow({
    required this.word,
    required this.labelEn,
    required this.labelZh,
    required this.noteEn,
    required this.noteZh,
  });

  final String word;
  final String labelEn;
  final String labelZh;
  final String noteEn;
  final String noteZh;

  Map<String, dynamic> toJson() => {
    'word': word,
    'labelEn': labelEn,
    'labelZh': labelZh,
    'noteEn': noteEn,
    'noteZh': noteZh,
  };

  static EnrichmentRow? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final w = _str(raw['word']);
    final len = _str(raw['labelEn']);
    final lzh = _str(raw['labelZh']);
    final nen = _str(raw['noteEn']);
    final nzh = _str(raw['noteZh']);
    if (w == null || len == null || lzh == null || nen == null || nzh == null) {
      return null;
    }
    return EnrichmentRow(
      word: w,
      labelEn: len,
      labelZh: lzh,
      noteEn: nen,
      noteZh: nzh,
    );
  }
}

/// Structured AI enrichment data containing word forms/derivations and synonyms.
@immutable
class WordEnrichment {
  const WordEnrichment({
    this.forms = const [],
    this.synonyms = const [],
    this.modelRef,
    this.hidden = false,
  });

  final List<EnrichmentRow> forms;
  final List<EnrichmentRow> synonyms;

  /// `providerId/modelId` of the model that wrote the block, named by Report;
  /// null for a block stored before it was recorded.
  final String? modelRef;

  /// The user hid the block on this device (Report → Hide): Forms & Synonyms
  /// shows a line with Show in its place, in Lookup and in Saved words. A new
  /// block (Ask the model again) shows.
  final bool hidden;

  bool get isEmpty => forms.isEmpty && synonyms.isEmpty;

  WordEnrichment copyWith({String? modelRef, bool? hidden}) => WordEnrichment(
    forms: forms,
    synonyms: synonyms,
    modelRef: modelRef ?? this.modelRef,
    hidden: hidden ?? this.hidden,
  );

  Map<String, dynamic> toJson() => {
    'forms': [for (final f in forms) f.toJson()],
    'synonyms': [for (final s in synonyms) s.toJson()],
    if (modelRef != null) 'modelRef': modelRef,
    if (hidden) 'hidden': true,
  };

  static WordEnrichment fromJson(Object? raw) {
    if (raw is! Map) return const WordEnrichment();
    final modelRef = raw['modelRef'];
    return WordEnrichment(
      forms: raw['forms'] is List
          ? (raw['forms'] as List)
                .map(EnrichmentRow.fromJson)
                .whereType<EnrichmentRow>()
                .toList()
          : const [],
      synonyms: raw['synonyms'] is List
          ? (raw['synonyms'] as List)
                .map(EnrichmentRow.fromJson)
                .whereType<EnrichmentRow>()
                .toList()
          : const [],
      modelRef: modelRef is String ? modelRef : null,
      hidden: raw['hidden'] == true,
    );
  }
}

/// The structured result from the fast (Youdao / Free Dictionary) path. This is
/// the counterpart to the streamed-Markdown result the LLM fallback produces.
@immutable
class YoudaoEntry {
  const YoudaoEntry({
    required this.word,
    required this.direction,
    this.isPhrase = false,
    this.definitions = const [],
    this.entries = const [],
    this.phrases = const [],
    this.examples = const [],
    this.enrichment,
    this.ipaUs,
    this.ipaUk,
    this.audioUs,
    this.audioUk,
    this.pinyin,
  });

  final String word;
  final DictDirection direction;
  final bool isPhrase;

  /// Raw gloss lines: {pos, text} flattened to a labelled string.
  final List<String> definitions;
  final List<SenseEntry> entries;
  final List<PhraseRef> phrases;
  final List<ExamplePair> examples;

  /// The structured AI enrichment block: word forms and derivations, then synonyms
  /// with bilingual comparisons. Produced by ONE model call and shown in ONE
  /// foldable card. Null when enrichment hasn't run (or the reply was unusable),
  /// which simply hides the card.
  final WordEnrichment? enrichment;
  final String? ipaUs;
  final String? ipaUk;
  final String? audioUs;
  final String? audioUk;
  final String? pinyin;

  bool get isEmpty =>
      definitions.isEmpty && entries.isEmpty && examples.isEmpty;

  List<SourceAttribution> get sources => [
    if (definitions.isNotEmpty ||
        examples.isNotEmpty ||
        phrases.isNotEmpty ||
        ipaUs != null ||
        ipaUk != null ||
        pinyin != null)
      SourceAttribution(
        title: 'Youdao',
        url:
            'https://dict.youdao.com/result?word=${Uri.encodeQueryComponent(word)}',
        contribution: SourceContribution.dictionary,
      ),
    for (final entry in entries) ...entry.sources,
  ];

  YoudaoEntry copyWith({
    List<SenseEntry>? entries,
    WordEnrichment? enrichment,
  }) => YoudaoEntry(
    word: word,
    direction: direction,
    isPhrase: isPhrase,
    definitions: definitions,
    entries: entries ?? this.entries,
    phrases: phrases,
    examples: examples,
    enrichment: enrichment ?? this.enrichment,
    ipaUs: ipaUs,
    ipaUk: ipaUk,
    audioUs: audioUs,
    audioUk: audioUk,
    pinyin: pinyin,
  );

  /// The same entry with its enrichment block cleared. [copyWith] can't express
  /// this (a null argument means "keep"), and the refresh flow needs to discard
  /// a previous or failed result before re-asking the model.
  YoudaoEntry withoutEnrichment() => YoudaoEntry(
    word: word,
    direction: direction,
    isPhrase: isPhrase,
    definitions: definitions,
    entries: entries,
    phrases: phrases,
    examples: examples,
    ipaUs: ipaUs,
    ipaUk: ipaUk,
    audioUs: audioUs,
    audioUk: audioUk,
    pinyin: pinyin,
  );

  Map<String, dynamic> toJson() => {
    'word': word,
    'direction': direction.name,
    'isPhrase': isPhrase,
    'definitions': definitions,
    'entries': [for (final e in entries) e.toJson()],
    'phrases': [for (final p in phrases) p.toJson()],
    'examples': [for (final e in examples) e.toJson()],
    if (enrichment != null) 'enrichment': enrichment!.toJson(),
    if (ipaUs != null) 'ipaUs': ipaUs,
    if (ipaUk != null) 'ipaUk': ipaUk,
    if (audioUs != null) 'audioUs': audioUs,
    if (audioUk != null) 'audioUk': audioUk,
    if (pinyin != null) 'pinyin': pinyin,
  };

  static YoudaoEntry fromJson(Map<String, dynamic> j) => YoudaoEntry(
    word: _str(j['word']) ?? '',
    direction: j['direction'] == 'zh2en'
        ? DictDirection.zh2en
        : DictDirection.en2zh,
    isPhrase: j['isPhrase'] == true,
    definitions: _strList(j['definitions']),
    entries: j['entries'] is List
        ? [for (final e in j['entries'] as List) SenseEntry.fromJson(e)]
        : const [],
    phrases: j['phrases'] is List
        ? [
            for (final p in j['phrases'] as List)
              if (PhraseRef.fromJson(p) != null) PhraseRef.fromJson(p)!,
          ]
        : const [],
    examples: j['examples'] is List
        ? [for (final e in j['examples'] as List) ExamplePair.fromJson(e)]
        : const [],
    // Tolerate absent 'enrichment' and ignore the old 'enrichmentMd' key.
    enrichment: j['enrichment'] != null
        ? WordEnrichment.fromJson(j['enrichment'])
        : null,
    ipaUs: _str(j['ipaUs']),
    ipaUk: _str(j['ipaUk']),
    audioUs: _str(j['audioUs']),
    audioUk: _str(j['audioUk']),
    pinyin: _str(j['pinyin']),
  );

  /// True once the AI enrichment pass has contributed anything, so a cache hit
  /// isn't enriched twice.
  bool get isEnriched => enrichment != null;
}
