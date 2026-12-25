/// [items] sorted by [compare], those it calls equal kept in their order in
/// [items].
///
/// Dart's `List.sort` is not stable: up to 33 items it is an insertion
/// sort, which keeps ties in place, and past that a quicksort, which moves
/// some of them. The model picker sorted by last use that way, so with more
/// than 33 models a few never used came out of the order Providers & models
/// lists them in (owner, 2026-11-30, XC-73.9 A).
List<T> stableSorted<T>(Iterable<T> items, int Function(T a, T b) compare) {
  final indexed = [...items.indexed]
    ..sort((a, b) {
      final order = compare(a.$2, b.$2);
      return order != 0 ? order : a.$1.compareTo(b.$1);
    });
  return [for (final (_, item) in indexed) item];
}
