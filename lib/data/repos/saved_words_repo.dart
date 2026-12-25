import 'dart:convert';

import 'package:drift/drift.dart';

import '../db/database.dart' as db;

/// A saved dictionary word (word + lookup direction + when it was saved).
class SavedWord {
  const SavedWord(this.word, this.direction, this.savedAt, {this.enrichment});
  final String word;
  final String direction; // 'en2zh' | 'zh2en'
  final DateTime savedAt;

  /// The word's Forms & Synonyms block as JSON, or its Lookup AI answer
  /// ([SavedAiAnswer]); null if neither was fetched.
  final String? enrichment;

  /// The Lookup AI answer saved with the word, or null.
  SavedAiAnswer? get aiAnswer => SavedAiAnswer.parse(enrichment);
}

/// Lookup's AI answer saved with its word, kept in [SavedWord.enrichment] as
/// `{"aiMarkdown": …, "modelRef": …, "hidden": true}`.
class SavedAiAnswer {
  const SavedAiAnswer({
    required this.markdown,
    this.modelRef,
    this.hidden = false,
    this.citationNumbers,
  });

  final String markdown;

  /// The model that wrote it, named by Report; null for an answer saved
  /// before it was recorded.
  final String? modelRef;

  /// The user hid it on this device (Report → Hide).
  final bool hidden;

  /// The source numbers the answer had when it was saved, so Saved words
  /// reads its markers as the live answer did: "values[1]" stays where it
  /// had no source 1, and a real marker ("October 2025[4]") still goes
  /// (owner, 2026-11-30, REG-321.1 B). Null for an answer saved before they
  /// were kept, which reads as it did: every marker from 1 goes.
  final Set<int>? citationNumbers;

  /// The answer in [enrichment], or null when it holds none (a Forms &
  /// Synonyms block, nothing, or something unreadable).
  static SavedAiAnswer? parse(String? enrichment) {
    if (enrichment == null) return null;
    try {
      final json = jsonDecode(enrichment);
      if (json is! Map || json['aiMarkdown'] is! String) return null;
      return SavedAiAnswer(
        markdown: json['aiMarkdown'] as String,
        modelRef: json['modelRef'] is String
            ? json['modelRef'] as String
            : null,
        hidden: json['hidden'] == true,
        citationNumbers: switch (json['sources']) {
          final List<Object?> numbers => {
            for (final number in numbers)
              if (number is int) number,
          },
          _ => null,
        },
      );
    } on FormatException {
      return null;
    }
  }

  SavedAiAnswer copyWith({bool? hidden}) => SavedAiAnswer(
    markdown: markdown,
    modelRef: modelRef,
    hidden: hidden ?? this.hidden,
    citationNumbers: citationNumbers,
  );

  String encode() => jsonEncode({
    'aiMarkdown': markdown,
    if (modelRef != null) 'modelRef': modelRef,
    if (hidden) 'hidden': true,
    if (citationNumbers case final numbers?)
      'sources': numbers.toList()..sort(),
  });
}

/// Persists starred dictionary words in the [SavedWords] table so the user can
/// revisit them. A word is unique per (word, direction).
class SavedWordsRepo {
  SavedWordsRepo(this._db);
  final db.AppDatabase _db;

  Future<List<SavedWord>> all() async {
    final rows = await (_db.select(
      _db.savedWords,
    )..orderBy([(t) => OrderingTerm.desc(t.savedAt)])).get();
    return [
      for (final r in rows)
        SavedWord(
          r.word,
          r.direction,
          DateTime.fromMillisecondsSinceEpoch(r.savedAt),
          enrichment: r.enrichment,
        ),
    ];
  }

  Future<bool> isSaved(String word, String direction) async {
    final row =
        await (_db.select(_db.savedWords)..where(
              (t) => t.word.equals(word) & t.direction.equals(direction),
            ))
            .getSingleOrNull();
    return row != null;
  }

  Future<void> add(String word, String direction) => _db
      .into(_db.savedWords)
      .insertOnConflictUpdate(
        db.SavedWordsCompanion.insert(
          word: word,
          direction: direction,
          savedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );

  /// Inserts a word with an EXPLICIT [SavedWord.savedAt] (used by backup
  /// import, which must preserve when the word was originally starred rather
  /// than stamping "now"). The primary key is (word, direction), so importing
  /// the same backup twice updates in place instead of duplicating; when the
  /// row already exists the NEWER savedAt wins, so restoring an older backup
  /// never rewinds a word the user starred again more recently.
  ///
  /// A restore never shows a Lookup answer or a Forms & Synonyms block hidden
  /// in the file or on this device: whichever row is kept, its answer, or its
  /// block, stays hidden.
  ///
  /// Returns whether the row changed: a new word, a newer savedAt, or an
  /// answer or block the local row lacked.
  Future<bool> upsert(SavedWord w) async {
    final savedAt = w.savedAt.millisecondsSinceEpoch;
    final existing =
        await (_db.select(_db.savedWords)..where(
              (t) => t.word.equals(w.word) & t.direction.equals(w.direction),
            ))
            .getSingleOrNull();
    // Per kind: an answer hidden on either side hides the kept answer, and a
    // block the kept block.
    final hiddenKinds = {
      for (final enrichment in [existing?.enrichment, w.enrichment])
        if (_decode(enrichment) case final json? when json['hidden'] == true)
          json['aiMarkdown'] is String,
    };
    String? keepHidden(String? enrichment) => switch (_decode(enrichment)) {
      final json?
          when json['hidden'] != true &&
              hiddenKinds.contains(json['aiMarkdown'] is String) =>
        jsonEncode({...json, 'hidden': true}),
      _ => enrichment,
    };
    if (existing != null && existing.savedAt >= savedAt) {
      // The local row wins on recency, but it may not have the Forms &
      // Synonyms block yet — backfill it from the import rather than dropping a
      // block the user already paid a model call for.
      final enrichment = keepHidden(existing.enrichment ?? w.enrichment);
      if (enrichment == existing.enrichment) return false;
      await setEnrichment(w.word, w.direction, enrichment);
      return true;
    }
    await _db
        .into(_db.savedWords)
        .insertOnConflictUpdate(
          db.SavedWordsCompanion.insert(
            word: w.word,
            direction: w.direction,
            savedAt: savedAt,
            enrichment: Value(keepHidden(w.enrichment)),
          ),
        );
    return true;
  }

  Future<void> remove(String word, String direction) => (_db.delete(
    _db.savedWords,
  )..where((t) => t.word.equals(word) & t.direction.equals(direction))).go();

  /// Deletes a word and returns the row it had, or null if it wasn't saved,
  /// so a removal that is cancelled while it is written can put it back.
  Future<SavedWord?> take(String word, String direction) =>
      _db.transaction(() async {
        final row =
            await (_db.select(_db.savedWords)..where(
                  (t) => t.word.equals(word) & t.direction.equals(direction),
                ))
                .getSingleOrNull();
        if (row == null) return null;
        await remove(word, direction);
        return SavedWord(
          row.word,
          row.direction,
          DateTime.fromMillisecondsSinceEpoch(row.savedAt),
          enrichment: row.enrichment,
        );
      });

  /// The stored Forms & Synonyms JSON for a saved word, or null if none yet.
  Future<String?> enrichmentOf(String word, String direction) async {
    final row =
        await (_db.select(_db.savedWords)..where(
              (t) => t.word.equals(word) & t.direction.equals(direction),
            ))
            .getSingleOrNull();
    return row?.enrichment;
  }

  /// Stores (or replaces, after a retry) the Forms & Synonyms JSON for a word
  /// that is currently starred. A no-op when the word isn't saved, so an
  /// ordinary lookup doesn't create rows.
  Future<void> setEnrichment(
    String word,
    String direction,
    String? json,
  ) async {
    await (_db.update(_db.savedWords)
          ..where((t) => t.word.equals(word) & t.direction.equals(direction)))
        .write(db.SavedWordsCompanion(enrichment: Value(json)));
  }

  /// Stores the Forms & Synonyms [json] fetched for a starred word, as
  /// [setEnrichment] does, unless its row holds the Lookup AI answer the
  /// word was starred with: a later dictionary hit of the word fetches its
  /// block, which never replaces that answer or its Hide (TOOLS-52).
  Future<void> setBlock(String word, String direction, String json) =>
      _db.transaction(() async {
        if (SavedAiAnswer.parse(await enrichmentOf(word, direction)) != null) {
          return;
        }
        await setEnrichment(word, direction, json);
      });

  /// Hides or shows the Lookup answer saved with [word] (Report → Hide); when
  /// [markdown] is given, only if the saved answer is that one. A no-op for a
  /// word saved without an answer.
  Future<void> setAnswerHidden(
    String word,
    String direction,
    bool hidden, {
    String? markdown,
  }) => _db.transaction(() async {
    final answer = SavedAiAnswer.parse(await enrichmentOf(word, direction));
    if (answer == null || answer.hidden == hidden) return;
    if (markdown != null && answer.markdown != markdown) return;
    await setEnrichment(
      word,
      direction,
      answer.copyWith(hidden: hidden).encode(),
    );
  });

  /// Hides or shows the Forms & Synonyms block saved with [word], when the
  /// saved block [matches] (Lookup's Hide, or Show in either place). A no-op
  /// for a word saved without a block.
  Future<void> setBlockHidden(
    String word,
    String direction,
    bool hidden, {
    required bool Function(Map<String, dynamic> block) matches,
  }) => _db.transaction(() async {
    final json = _decode(await enrichmentOf(word, direction));
    if (json == null ||
        json['aiMarkdown'] is String ||
        (json['hidden'] == true) == hidden ||
        !matches(json)) {
      return;
    }
    await setEnrichment(
      word,
      direction,
      jsonEncode({...json..remove('hidden'), if (hidden) 'hidden': true}),
    );
  });

  /// [enrichment] as a JSON object, or null when it is none or unreadable.
  static Map<String, dynamic>? _decode(String? enrichment) {
    if (enrichment == null) return null;
    try {
      final json = jsonDecode(enrichment);
      return json is Map<String, dynamic> ? json : null;
    } on FormatException {
      return null;
    }
  }

  Future<void> clear() => _db.delete(_db.savedWords).go();
}
