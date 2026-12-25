/// A recent list with pins, as Weather's Recently used and Lookup's recent
/// words keep it: the pinned items first, in [pins]' order, never lost to
/// [cap]; the others fill the slots left, in [items]' (newest first) order,
/// and at least one of them is kept, so the item just used still shows when
/// every slot is pinned. Returns the kept items and the pins that still name
/// one of them.
(List<T>, List<String>) retainPinnedRecents<T>(
  List<T> items,
  List<String> pins,
  String Function(T) key, {
  required int cap,
}) {
  final byKey = <String, T>{};
  for (final item in items) {
    byKey.putIfAbsent(key(item), () => item);
  }
  final kept = <String>[
    for (final k in pins)
      if (byKey.containsKey(k)) k,
  ];
  // Each item once, the first of its key: a merged list may name one twice.
  final seen = kept.toSet();
  final room = (cap - kept.length).clamp(1, cap);
  return (
    [
      for (final k in kept) byKey[k] as T,
      ...items.where((item) => seen.add(key(item))).take(room),
    ],
    kept,
  );
}
