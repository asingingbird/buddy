import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../domain/llm/llm.dart';
import '../../services/llm/llm_service.dart';
import 'call_settings.dart';
import 'pronunciation_scorer.dart';

/// What was wrong with one word.
enum PronIssue {
  /// A phone came out as a different phone — /v/ said as /w/.
  mispronounced,

  /// Recognisable but slurred, swallowed or too quiet to be clear.
  unclear,

  /// The right sounds, stressed on the wrong syllable.
  stress,
}

/// One word's critique: what was wrong, and how to say it.
class PronWordNote {
  const PronWordNote({
    required this.word,
    required this.issue,
    required this.detail,
    required this.how,
    this.ipa,
    this.soundHint,
    this.repeat,
  });

  final String word;
  final PronIssue issue;

  /// The word's IPA, e.g. `/ˈvɪz.ɪt/`. Null when unknown.
  ///
  /// A learner who is told a word was wrong needs to know what RIGHT sounds
  /// like; a score cannot tell them that. Rendered alongside a play button so
  /// they can hear it too — the same pairing the Lookup tool uses.
  final String? ipa;

  /// A plain-language cue for the specific sound that failed, e.g.
  /// "V as in 'very' — top teeth on your lower lip".
  ///
  /// Phone labels like "V" or "AH" mean nothing on their own. An example word
  /// plus an articulation cue is what makes the note actionable.
  final String? soundHint;

  /// A short model phrase to repeat in the language being practised.
  final String? repeat;

  /// What went wrong, in one sentence, for the learner to read.
  final String detail;

  /// How to produce it correctly — articulation and/or IPA.
  final String how;

  Map<String, dynamic> toJson() => {
    'word': word,
    'issue': issue.name,
    'detail': detail,
    'how': how,
    if (ipa != null) 'ipa': ipa,
    if (soundHint != null) 'soundHint': soundHint,
    if (repeat != null) 'repeat': repeat,
  };

  /// Returns null for any row that is not usable, so one malformed note cannot
  /// take the rest of a saved critique down with it.
  static PronWordNote? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final word = raw['word'];
    if (word is! String || word.isEmpty) return null;
    return PronWordNote(
      word: word,
      // An unrecognised issue falls back to `unclear` rather than dropping the
      // note: the word and its advice are still worth showing.
      issue: PronIssue.values.firstWhere(
        (i) => i.name == raw['issue'],
        orElse: () => PronIssue.unclear,
      ),
      detail: raw['detail'] is String ? raw['detail'] as String : '',
      how: raw['how'] is String ? raw['how'] as String : '',
      ipa: raw['ipa'] is String ? raw['ipa'] as String : null,
      soundHint: raw['soundHint'] is String ? raw['soundHint'] as String : null,
      repeat: raw['repeat'] is String ? raw['repeat'] as String : null,
    );
  }
}

/// A turn's pronunciation critique.
class PronCritique {
  const PronCritique({
    required this.words,
    required this.overall,
    this.score,
    this.level,
    this.modelRef,
    this.hidden = false,
  });

  /// Only the words with a real problem, worst first. Empty means it sounded
  /// fine — which must be sayable, or the feature nitpicks every turn.
  final List<PronWordNote> words;

  /// One encouraging sentence about the whole utterance.
  final String overall;

  /// An audio-based estimate against [level], not an exam or native-accent grade.
  /// Null when the listener returned no valid score.
  final int? score;
  final CallLevel? level;

  /// `providerId/modelId` of the model that heard the recording and wrote
  /// this, named by Report; null for a critique saved before it was recorded.
  final String? modelRef;

  /// The user hid it on this device (Report → Hide): the open Pronunciation
  /// chip shows a line with Show in place of the panel.
  final bool hidden;

  bool get isClean => words.isEmpty;

  PronCritique copyWith({String? modelRef, bool? hidden}) => PronCritique(
    words: words,
    overall: overall,
    score: score,
    level: level,
    modelRef: modelRef ?? this.modelRef,
    hidden: hidden ?? this.hidden,
  );

  Map<String, dynamic> toJson() => {
    'words': [for (final w in words) w.toJson()],
    'overall': overall,
    if (score != null && level != null) 'score': score,
    if (level != null) 'level': level!.name,
    if (modelRef != null) 'modelRef': modelRef,
    if (hidden) 'hidden': true,
  };

  /// Null when there is nothing usable to show, so a corrupt or empty stored
  /// value renders as "no critique" rather than an empty panel.
  static PronCritique? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final words = raw['words'] is List
        ? (raw['words'] as List)
              .map(PronWordNote.fromJson)
              .whereType<PronWordNote>()
              .toList()
        : const <PronWordNote>[];
    final overall = raw['overall'] is String ? raw['overall'] as String : '';
    final level = CallLevel.values
        .where((level) => level.name == raw['level'])
        .firstOrNull;
    final score = level == null
        ? null
        : PronunciationScorer.parseScore(raw['score']);
    if (words.isEmpty && overall.isEmpty && score == null) return null;
    final modelRef = raw['modelRef'];
    return PronCritique(
      words: words.take(3).toList(),
      overall: overall,
      score: score,
      level: level,
      modelRef: modelRef is String ? modelRef : null,
      hidden: raw['hidden'] == true,
    );
  }
}

/// Critiques pronunciation by sending the RECORDING to a model that can hear it.
///
/// Why a model and not only local scoring: GOP produces a number per phone. It
/// cannot say "put your top teeth on your lower lip for /v/". Verified against
/// gemini-3.6-flash — given a recording with /v/ replaced by /w/ it returned
/// exactly that, with IPA, unprompted about which word to look at.
///
/// Review-time, never live: the call itself must not stall on a 7–9s round trip.
/// Mirrors [CallCorrectionService] — same one-call-per-turn shape, same
/// low-temperature strictness, same "any unexpected output is treated as no
/// feedback" tolerance, because a garbled critique is worse than none.
///
class PronunciationCritic {
  const PronunciationCritic(this._llm);

  final LlmService _llm;

  /// A JSON contract rather than the line format used for grammar corrections:
  /// this reply is a LIST of variable length, which lines cannot express
  /// robustly.
  ///
  /// "Only include words with a real problem" is load-bearing — without it the
  /// model reports something for every word, including correct ones.
  static const _system =
      'You are an honest, encouraging pronunciation coach listening to a learner. '
      'Judge the RECORDING, never infer pronunciation from the transcript alone. '
      'The transcript is an ASR hypothesis, not a script they were asked to read. '
      'Do not penalize transcript mistakes, grammar, pace, noise or recording '
      'quality. If the audio cannot be assessed reliably, use score:null and '
      'explain the limitation briefly; do not invent a score or audible errors.\n'
      'Reward intelligibility first. Never penalize accent alone, regional '
      'pronunciation or identity. Be supportive without inflating the score: '
      'minor slips do not make clear speech a failure. Score relative to the '
      'specified learner level, not against native speakers.\n'
      'Return ONLY one JSON object. Strict schema (no extra properties): '
      '{"score":integer 0-100 or null,"overall":string,"words":array of '
      '{"word":string,"issue":"mispronounced"|"unclear"|"stress",'
      '"detail":string,"how":string,"repeat":string}}. '
      'Each word may also include ipa:string and soundHint:string when useful '
      'and known; do not guess IPA.\n'
      'overall: one brief, specific sentence praising something audible that '
      'was good; mention the main next step if needed. words: zero to three '
      'genuine, confidently audible improvement points, most useful first. '
      'Do not invent problems to fill the list. Each word names the sound or '
      'word, detail describes what you heard, how gives an actionable mouth, '
      'stress or tone cue, and repeat gives a short model phrase to practise. '
      'Keep every field concise. Use the requested feedback language for '
      'overall, detail, how and soundHint; keep word and repeat in the practice '
      'language, and IPA in phonetic notation. '
      'An understandable utterance may have an empty words list.\n';

  /// Critiques [target] as spoken in [wav].
  ///
  /// [wav] must be a complete WAV (header included) — the app's call recordings
  /// already are. [language] is the practice language, a code from
  /// `kCallLanguages` (`kCallLanguageAuto`: whatever the learner speaks),
  /// named as the grammar check names it. A provider failure is distinct from
  /// an empty or unusable response, which has no feedback to display.
  Future<({PronCritique? critique, Object? error})> critique({
    required String modelRef,
    required Uint8List wav,
    required String target,
    required CallLevel level,
    required String language,
    required String feedbackLanguage,
    LlmCancelToken? cancel,
  }) async {
    if (target.trim().isEmpty || wav.isEmpty) {
      return (critique: null, error: null);
    }

    final buf = StringBuffer();
    try {
      await for (final event in _llm.chat(
        ChatTurnRequest(
          modelRef: modelRef,
          temperature: 0, // a judgement, not a creative task
          messages: [
            Message(
              role: Role.system,
              parts: [
                TextPart(
                  '$_system${PronunciationScorer.rubric(level)}\n'
                  'Practice language: ${callLanguagePromptName(language)}.\n'
                  'Feedback language: $feedbackLanguage.',
                ),
              ],
            ),
            Message(
              role: Role.user,
              parts: [
                TextPart('Transcript hypothesis: ${jsonEncode(target.trim())}'),
                InlineAudioPart(wav, 'audio/wav'),
              ],
            ),
          ],
        ),
        cancel: cancel,
      )) {
        switch (event) {
          case TextDelta(:final text):
            buf.write(text);
          case StreamError(:final error):
            return (critique: null, error: error);
          default:
            break;
        }
      }
    } catch (error) {
      return (critique: null, error: error);
    }
    return (
      critique: parseCritique(
        buf.toString(),
        level: level,
      )?.copyWith(modelRef: modelRef),
      error: null,
    );
  }

  /// Parses the strict field types without coercing model output into facts.
  /// Fences and surrounding prose are tolerated. Invalid notes are dropped;
  /// an invalid or missing score stays absent while useful advice survives.
  @visibleForTesting
  static PronCritique? parseCritique(
    String raw, {
    CallLevel level = CallLevel.intermediate,
  }) {
    final json = _extractObject(raw);
    if (json == null ||
        json.keys.any(
          (key) => !const {'score', 'words', 'overall'}.contains(key),
        )) {
      return null;
    }
    final notes = <PronWordNote>[];
    final wordsRaw = json['words'];
    if (wordsRaw is List) {
      for (final row in wordsRaw) {
        if (row is! Map ||
            row.keys.any(
              (key) => !const {
                'word',
                'issue',
                'detail',
                'how',
                'repeat',
                'ipa',
                'soundHint',
              }.contains(key),
            )) {
          continue;
        }
        final word = row['word'];
        final detail = row['detail'];
        final how = row['how'];
        final repeat = row['repeat'];
        final ipa = row['ipa'];
        final soundHint = row['soundHint'];
        final issue = PronIssue.values
            .where((issue) => issue.name == row['issue'])
            .firstOrNull;
        if (word is! String ||
            word.trim().isEmpty ||
            detail is! String ||
            detail.trim().isEmpty ||
            how is! String ||
            how.trim().isEmpty ||
            repeat is! String ||
            repeat.trim().isEmpty ||
            issue == null ||
            (row.containsKey('ipa') && ipa is! String) ||
            (row.containsKey('soundHint') && soundHint is! String)) {
          continue;
        }
        notes.add(
          PronWordNote(
            word: word.trim(),
            issue: issue,
            detail: detail.trim(),
            how: how.trim(),
            repeat: repeat.trim(),
            ipa: ipa is String && ipa.trim().isNotEmpty ? ipa.trim() : null,
            soundHint: soundHint is String && soundHint.trim().isNotEmpty
                ? soundHint.trim()
                : null,
          ),
        );
        // Clamp the suggestion count, never the listener's score.
        if (notes.length == 3) break;
      }
    }
    final overall = json['overall'] is String
        ? (json['overall'] as String).trim()
        : '';
    final score = PronunciationScorer.parseScore(json['score']);
    if (notes.isEmpty && overall.isEmpty && score == null) return null;
    return PronCritique(
      words: notes,
      overall: overall,
      score: score,
      level: level,
    );
  }

  /// Finds the JSON object in [raw], which may be fenced or wrapped in prose.
  static Map<String, dynamic>? _extractObject(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    // Widest span between the first `{` and last `}` — survives a ```json fence
    // and any preamble the model adds despite being told not to.
    final start = text.indexOf('{');
    final end = text.lastIndexOf('}');
    if (start < 0 || end <= start) return null;
    // A list containing an otherwise valid object is not the response schema.
    if (text.substring(0, start).trimRight().endsWith('[') ||
        text.substring(end + 1).trimLeft().startsWith(']')) {
      return null;
    }
    try {
      final decoded = jsonDecode(text.substring(start, end + 1));
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }
}
