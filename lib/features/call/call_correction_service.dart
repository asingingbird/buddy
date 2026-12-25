import 'dart:convert';

import 'package:characters/characters.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../domain/llm/llm.dart';
import '../../services/llm/llm_service.dart';
import 'call_settings.dart';

/// One line of the conversation before a judged utterance: who said it
/// ([Role.user] is the learner, anything else the tutor) and what.
typedef CorrectionContextLine = ({Role role, String text});

/// The grammar-feedback result for one user utterance (TURN-LEVEL only — no
/// session aggregation).
///
/// [ok] true means the utterance was already correct/natural — no correction to
/// show. Otherwise [correction] is the improved version and [explanation] is a
/// short, friendly note in the UI language. Corrected and alternative phrases
/// stay in the practice language; alternative usage notes use the UI language.
///
/// [grammarScore] is a 0–100 grade for this turn (null if the model didn't
/// return one). Following the industrial pattern (Azure/ELSA), the model is
/// asked to punctuate + strip speech disfluencies BEFORE grading, so raw STT
/// artifacts don't count as errors.
class CorrectionResult {
  const CorrectionResult.ok({this.grammarScore, this.alternatives = const []})
    : ok = true,
      failed = false,
      error = null,
      correction = null,
      explanation = null;

  const CorrectionResult.fix({
    required this.correction,
    required this.explanation,
    this.grammarScore,
    this.alternatives = const [],
  }) : ok = false,
       failed = false,
       error = null;

  const CorrectionResult.failure({this.error})
    : ok = false,
      failed = true,
      correction = null,
      explanation = null,
      grammarScore = null,
      alternatives = const [];

  final bool ok;
  final bool failed;
  final Object? error;
  final String? correction;
  final String? explanation;
  final int? grammarScore;

  /// Other natural ways to say the same thing — present even when the utterance
  /// was already correct.
  ///
  /// A learner who is told "100, correct" learns nothing from the turn. What
  /// they can still learn is what a fluent speaker would more likely have said,
  /// and in which situation, which is what makes a perfect score worth reading.
  final List<GrammarAlternative> alternatives;
}

/// One alternative phrasing, plus when a speaker would reach for it.
class GrammarAlternative {
  const GrammarAlternative({required this.text, required this.note});

  /// The alternative sentence itself, spoken aloud by the Read button.
  final String text;

  /// When this version fits — register, audience, what it implies. Without it
  /// the learner gets a list of sentences and no idea which to use.
  final String note;

  Map<String, dynamic> toJson() => {'text': text, 'note': note};

  static GrammarAlternative? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final t = raw['text'];
    final n = raw['note'];
    if (t is! String || t.isEmpty) return null;
    return GrammarAlternative(text: t, note: n is String ? n : '');
  }
}

/// Computes grammar corrections for call utterances.
///
/// A SEPARATE request from the reply: the tutor never corrects in its reply —
/// it just converses — and each turn's check runs alongside it, its result
/// shown under the learner's turn. It uses the call's grammar model (else
/// Chat's), with a strict, low-temperature prompt and a compact parseable
/// output, one request per user turn.
class CallCorrectionService {
  const CallCorrectionService(this._llm);

  final LlmService _llm;

  /// A strict corrector. We ask for a tiny line-based format instead of JSON:
  /// the app's LLM path is plain text streaming, and a line contract is far
  /// more robust to parse than hand-rolled JSON extraction.
  ///
  /// The grade instruction follows the industry pattern (Azure's documented
  /// replacement for its retired content-assessment; ELSA): FIRST mentally
  /// punctuate the utterance and strip speech disfluencies ("um", "uh",
  /// repeated words, false starts) that are STT/speech artifacts, THEN judge
  /// grammar + word choice on the cleaned sentence. This keeps raw spoken
  /// artifacts from being scored as errors.
  static const _system =
      'You are a meticulous but encouraging language tutor. The user gives ONE '
      'utterance a learner said aloud while practicing. The user may also give '
      'the last lines of the conversation before it. Use those ONLY to '
      'understand the utterance: what it answers (a short reply to a question '
      'can be complete and natural), and whether its tense, agreement and '
      'references fit. Never judge, correct or score those lines; everything '
      'below is about the utterance alone. BEFORE judging: mentally '
      'add punctuation and remove speech disfluencies (um, uh, repeated words, '
      'false starts) — these are speech-to-text artifacts, NOT errors. Also '
      'IGNORE capitalization and punctuation. THEN judge ONLY grammar, word '
      'choice, and naturalness of the cleaned sentence.\n'
      'Reply in EXACTLY this line format and NOTHING else.\n'
      'First line, always: GRAMMAR: <an integer 0-100 for this turn — 100 = '
      'flawless and natural, 70s = minor slips, below 50 = hard to understand>\n'
      'Then, if it is already correct and natural, a second line:\n'
      'OK\n'
      'Otherwise, two more lines:\n'
      'FIX: <the corrected, natural version of their utterance>\n'
      'WHY: <one short, friendly sentence in the requested UI feedback language '
      'explaining the main change>\n'
      'THEN, ALWAYS — including when you replied OK and including when you gave '
      '100 — add 2 or 3 lines:\n'
      'ALT: <another natural way a fluent speaker could express the SAME '
      'meaning, in the practice language> | <a few words in the requested UI '
      'feedback language on when this version fits: how formal it is, who '
      'would say it, what it implies>\n'
      'A correct sentence is not the end of learning. Someone who only ever '
      'hears "that was right" never finds out that a native speaker would more '
      'likely have said it another way, so ALT is what the learner actually '
      'grows on. Vary the register across the alternatives — one more casual, '
      'one more formal or more idiomatic — and make each a real, natural '
      'sentence, not a mechanical synonym swap. Never repeat their exact '
      'sentence back as an ALT.';

  /// The longest context line sent, in characters: enough for a question or
  /// a reply, while a long tutor turn cannot make each check expensive.
  static const _contextMaxChars = 400;

  /// Corrects a single [utterance]. [language] is the practice language, a
  /// code from `kCallLanguages` (`kCallLanguageAuto`: whatever the learner
  /// speaks); [feedbackLanguage] is the UI language for teaching notes.
  /// [context] is the
  /// conversation just before the utterance, oldest first: normally the
  /// tutor's line it answers and the learner's turn before that. It lets a
  /// short answer ("Yes, twice.") read as the complete reply it is, and tense
  /// and references be checked against the question; only [utterance] is
  /// judged. Failures remain unreviewed so the next review pass can retry
  /// rather than certify missing feedback.
  Future<CorrectionResult> correct({
    required String modelRef,
    required String utterance,
    required String language,
    required String feedbackLanguage,
    List<CorrectionContextLine> context = const [],
    LlmCancelToken? cancel,
  }) async {
    final text = utterance.trim();
    if (text.isEmpty) return const CorrectionResult.failure();

    final langName = callLanguagePromptName(language);
    final prompt = StringBuffer(
      'Practiced language: $langName\n'
      'UI feedback language: $feedbackLanguage\n'
      'Keep FIX and ALT phrases in $langName; write WHY and ALT notes in '
      '$feedbackLanguage. Keep the labels GRAMMAR, OK, FIX, WHY and ALT unchanged.\n',
    );
    final lines = [
      for (final line in context)
        if (line.text.trim().isNotEmpty) line,
    ];
    if (lines.isNotEmpty) {
      prompt.writeln(
        'Conversation just before it, for context only (do not judge or '
        'correct these lines):',
      );
      for (final line in lines) {
        final speaker = line.role == Role.user ? 'Learner' : 'Tutor';
        prompt.writeln('$speaker: "${_clip(line.text.trim())}"');
      }
    }
    prompt.write('Utterance to judge: "$text"');
    final messages = [
      Message(role: Role.system, parts: [TextPart(_system)]),
      Message(role: Role.user, parts: [TextPart(prompt.toString())]),
    ];

    final buf = StringBuffer();
    try {
      await for (final event in _llm.chat(
        ChatTurnRequest(
          modelRef: modelRef,
          messages: messages,
          temperature: 0, // deterministic, no creative rewriting
        ),
        cancel: cancel,
      )) {
        switch (event) {
          case TextDelta(:final text):
            buf.write(text);
          case StreamError(:final error):
            return CorrectionResult.failure(error: error);
          default:
            break;
        }
      }
    } catch (error) {
      return CorrectionResult.failure(error: error);
    }

    return parseCorrection(buf.toString(), original: text);
  }

  static String _clip(String text) => text.characters.length > _contextMaxChars
      ? '${text.characters.take(_contextMaxChars)} …'
      : text;

  /// Parses the line contract: GRAMMAR, then OK or FIX and WHY, then 2-3 ALT
  /// lines. Tolerant of stray whitespace/markdown; any
  /// unexpected shape is a failed review. Exposed for
  /// tests: this is the error-prone model-output parsing, worth locking down
  /// without needing a live LLM.
  @visibleForTesting
  static CorrectionResult parseCorrection(
    String raw, {
    required String original,
  }) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const CorrectionResult.failure();

    String? fix;
    String? why;
    int? grammar;
    var sawOk = false;
    final alternatives = <GrammarAlternative>[];
    for (final line in const LineSplitter().convert(trimmed)) {
      final l = line.trim();
      final upper = l.toUpperCase();
      if (upper.startsWith('GRAMMAR:')) {
        final m = RegExp(r'\d{1,3}').firstMatch(l.substring(8));
        if (m != null) {
          final v = int.tryParse(m.group(0)!);
          if (v != null) grammar = v.clamp(0, 100);
        }
      } else if (upper.startsWith('FIX:')) {
        fix = l.substring(4).trim();
      } else if (upper.startsWith('WHY:')) {
        why = l.substring(4).trim();
      } else if (upper.startsWith('ALT:')) {
        final alt = _parseAlternative(l.substring(4), original: original);
        if (alt != null) alternatives.add(alt);
      } else if (upper == 'OK') {
        sawOk = true;
      }
    }

    // A FIX identical to the original (or empty) means nothing actually changed
    // → treat as OK (but keep any grammar score).
    if (fix == null || fix.isEmpty || _sameIgnoringTrivia(fix, original)) {
      // If we saw neither OK nor a usable FIX and no grammar, it's a malformed
      // reply: leave it eligible for another review.
      if (!sawOk && grammar == null && (fix == null || fix.isEmpty)) {
        return const CorrectionResult.failure();
      }
      // Alternatives ride along even here: a turn that needed no correction is
      // exactly the one where "here's how else you could say it" is the only
      // thing left to learn.
      return CorrectionResult.ok(
        grammarScore: grammar,
        alternatives: alternatives,
      );
    }
    return CorrectionResult.fix(
      correction: fix,
      explanation: why ?? '',
      grammarScore: grammar,
      alternatives: alternatives,
    );
  }

  /// Parses one `ALT: sentence | when to use it` line.
  ///
  /// The note is optional — a model that omits the separator still gives a
  /// usable alternative, and dropping the line entirely would lose the more
  /// valuable half over a formatting slip.
  ///
  /// An alternative identical to what the learner already said is discarded:
  /// presenting someone's own sentence as the better way to say it is the kind
  /// of wrongness that makes the whole panel look untrustworthy.
  static GrammarAlternative? _parseAlternative(
    String body, {
    required String original,
  }) {
    final parts = body.split('|');
    final text = parts.first.trim().replaceAll(RegExp(r'^["“”]|["“”]$'), '');
    if (text.isEmpty) return null;
    if (_sameIgnoringTrivia(text, original)) return null;
    final note = parts.length > 1 ? parts.sublist(1).join('|').trim() : '';
    return GrammarAlternative(text: text, note: note);
  }

  /// True if two strings match ignoring case, surrounding quotes, and trailing
  /// sentence punctuation — so a "correction" that only adds a period doesn't
  /// get surfaced as feedback.
  static bool _sameIgnoringTrivia(String a, String b) {
    String norm(String s) => s
        .toLowerCase()
        .replaceAll(RegExp(r'^["“”\s]+|["“”\s]+$'), '')
        .replaceAll(RegExp(r'[.!?。！？，,\s]+$'), '')
        .trim();
    return norm(a) == norm(b);
  }
}
