import 'fuzzy.dart';

/// The search of a list's Search field: Draw's and Call's History,
/// Translate's, Scribe's and OCR's cards, Saved words, the Agents and Skills
/// pages, the backup history picker and the other lists filtered as the
/// user types, and the Workshop helper's agents_list and skills_list
/// (owner, 2026-12-01, HELPER-LISTS A). An item is found when every word
/// typed is in it, in any order, whatever their case or Latin accents:
/// "red apple" finds "the apple is red", "cafe" finds "Café" (owner,
/// 2026-11-30, XC-73.6 A).
///
/// Words are what spaces separate, so text typed without them, as Chinese
/// is, is one word, found where it stands as typed. Each word may be in
/// another of the item's fields: a call's title or any of its turns, a
/// drawing's title or any of its prompts.
///
/// Chat's and the Workshop's History search their own index instead
/// (`SessionRepo.searchSessions`, which takes the words in any order too
/// but matches accents exactly), and the pickers and Settings › MCP
/// servers rank with [fuzzyScore].
class ListSearch {
  /// The search for [query], folded once for every item it is asked about.
  ListSearch(String query)
    : _words = [
        for (final word in foldForSearch(query).split(_spaces))
          if (word.isNotEmpty) word,
      ];

  static final _spaces = RegExp(r'\s+');

  final List<String> _words;

  /// Whether nothing but spaces was typed: every item is found.
  bool get isEmpty => _words.isEmpty;

  /// Whether every word is in one of [fields]. The fields are read in turn
  /// and only until every word is found, so a costly last one (Scribe's
  /// shown result) can come from a lazy iterable.
  bool matches(Iterable<String> fields) {
    if (_words.isEmpty) return true;
    final left = [..._words];
    for (final field in fields) {
      final text = foldForSearch(field);
      left.removeWhere(text.contains);
      if (left.isEmpty) return true;
    }
    return false;
  }
}
