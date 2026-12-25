import '../../core/pinned_recents.dart';

/// How many recent words Lookup keeps besides those pinned past it.
const recentLookupsCap = 12;

/// A recent word's identity: one word however it was typed.
String recentLookupKey(String word) => word.toLowerCase();

/// Lookup's recent [words] kept as [retainPinnedRecents] keeps them, with the
/// [pins] (word keys, in pin order) that still name one.
(List<String>, List<String>) retainRecentLookups(
  List<String> words,
  List<String> pins,
) => retainPinnedRecents(words, pins, recentLookupKey, cap: recentLookupsCap);
