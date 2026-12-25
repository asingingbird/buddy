/// How precisely a size is written: each place keeps the precision it had
/// when the names became one (owner, 2026-11-25, XC-70.7 A).
enum ByteSizeStyle {
  /// Backup's: bytes below 1 KB, one decimal from there ("12.0 MB").
  backup,

  /// The model pages': whole MB below 1 GB ("840 MB"), "<1 MB" above 0 and
  /// under 1 MB, one decimal from 1 GB ("2.2 GB"), on a model's card, its
  /// download's progress and an unused folder alike.
  model,

  /// Share's: whole KB, rounded up, below 1 MB ("300 KB"), one decimal from
  /// it ("12.0 MB").
  share,
}

const _kb = 1024;
const _mb = 1024 * _kb;
const _gb = 1024 * _mb;
const _tb = 1024 * _gb;

/// [bytes] in KB, MB or GB (TB past 1024 GB), counted in 1024s: every size
/// Buddy writes, Backup's, Share's and the models', in one way, the same in
/// every language (owner, 2026-11-25, XC-70.7 A). Backup wrote KiB, MiB and
/// GiB for the same amounts, and the models' progress and unused folders
/// wrote 2293 MB for a model their card calls 2.2 GB.
///
/// A figure is rounded before its unit is chosen, so a size just under a
/// unit reads 1.0 of it ("1.0 MB", "1.0 GB"), never 1024 of the one below
/// ("1024.0 KB", "1024 MB"; XC-73 line 7). A model size above 0 and under
/// 1 MB reads "<1 MB", so a small leftover folder beside its Delete never
/// reads as empty; an empty one reads "0 MB" (owner, 2026-11-30, XC-73.7 A).
String formatByteSize(int bytes, {required ByteSizeStyle style}) {
  String fixed(int unit, String name, int decimals) =>
      '${(bytes / unit).toStringAsFixed(decimals)} $name';
  // Whether [bytes] in [unit], rounded to [decimals], still reads under 1024.
  bool under(int unit, int decimals) =>
      double.parse((bytes / unit).toStringAsFixed(decimals)) < 1024;
  switch (style) {
    case ByteSizeStyle.backup:
      if (bytes < _kb) return '$bytes B';
      if (under(_kb, 1)) return fixed(_kb, 'KB', 1);
      if (under(_mb, 1)) return fixed(_mb, 'MB', 1);
      if (under(_gb, 1)) return fixed(_gb, 'GB', 1);
      return fixed(_tb, 'TB', 1);
    case ByteSizeStyle.model:
      if (bytes > 0 && bytes < _mb) return '<1 MB';
      if (under(_mb, 0)) return fixed(_mb, 'MB', 0);
      return fixed(_gb, 'GB', 1);
    case ByteSizeStyle.share:
      final kb = (bytes / _kb).ceil();
      if (kb < 1024) return '$kb KB';
      if (under(_mb, 1)) return fixed(_mb, 'MB', 1);
      return fixed(_gb, 'GB', 1);
  }
}
