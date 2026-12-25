import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The Public Suffix List (https://publicsuffix.org, Mozilla Public License
/// 2.0): the names under which anyone can register a domain of their own, a
/// registry's (`com`, `co.uk`, `gov.au`), or get an address of their own, a
/// platform's (`github.io`, `ts.net`, `webflow.io`). What is left of a host
/// above its public suffix, plus one label, is its registrable domain: the
/// part one owner holds. Buddy bundles the list unmodified at [asset] and
/// refreshes it each release (docs/RELEASE.md §3, `make psl`; owner,
/// 2026-11-18, REG-272.psl A).
///
/// Read on first use, never at start-up ([load]); a lookup is a few map
/// reads. Each rule is a name (`co.uk`), a wildcard (`*.ck`: every name one
/// label under `ck`) or an exception to one (`!www.ck`: `www.ck` is a domain
/// after all), from the registries' (ICANN) section or the platforms'
/// (private) one.
class PublicSuffixList {
  PublicSuffixList._(this._rules);

  /// The list's text: one rule per line, read up to its first whitespace;
  /// lines starting `//` (comments and the section markers) and blank lines
  /// hold no rule.
  factory PublicSuffixList.parse(String text) {
    final rules = HashMap<String, bool>();
    var platforms = false;
    var start = 0;
    while (start < text.length) {
      var end = text.indexOf('\n', start);
      if (end < 0) end = text.length;
      if (text.startsWith('//', start)) {
        if (text.startsWith(_beginPrivate, start)) {
          platforms = true;
        } else if (text.startsWith(_endPrivate, start)) {
          platforms = false;
        }
      } else {
        var stop = start;
        while (stop < end && !_space(text.codeUnitAt(stop))) {
          stop++;
        }
        if (stop > start) {
          rules[text.substring(start, stop).toLowerCase()] = platforms;
        }
      }
      start = end + 1;
    }
    return PublicSuffixList._(rules);
  }

  /// Rules of Buddy's own, written as the list's are: [registries] as its
  /// ICANN section's, [platforms] as its private section's.
  factory PublicSuffixList.of({
    Iterable<String> registries = const [],
    Iterable<String> platforms = const [],
  }) => PublicSuffixList._(
    HashMap.of({
      for (final rule in registries) rule: false,
      for (final rule in platforms) rule: true,
    }),
  );

  /// Where the bundled copy is; its `// VERSION:` line names it.
  static const asset = 'assets/security/public_suffix_list.dat';

  static const _beginPrivate = '// ===BEGIN PRIVATE DOMAINS===';
  static const _endPrivate = '// ===END PRIVATE DOMAINS===';

  /// Each rule as written (`co.uk`, `*.ck`, `!www.ck`), lowercase, and
  /// whether it is from the private section.
  final Map<String, bool> _rules;

  static PublicSuffixList? _instance;
  static Future<PublicSuffixList>? _loading;

  /// The bundled list, read and parsed on the first call; callers at the
  /// same time share one read. A read that fails is tried again on the next
  /// call.
  static Future<PublicSuffixList> load({AssetBundle? bundle}) {
    final ready = _instance;
    if (ready != null) return Future.value(ready);
    // Cleared once the read ends, after this assignment even when the
    // bundle answers at once, so a failed read is never kept.
    return _loading ??= _read(
      bundle ?? rootBundle,
    ).whenComplete(() => _loading = null);
  }

  static Future<PublicSuffixList> _read(AssetBundle bundle) async {
    // The bytes, decoded here: AssetBundle.loadString would decode a text
    // this size on another isolate.
    final data = await bundle.load(asset);
    return _instance = PublicSuffixList.parse(
      utf8.decode(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      ),
    );
  }

  /// The bundled list once [load] has read it, else null.
  static PublicSuffixList? get loadedOrNull => _instance;

  /// How many rules the list holds.
  int get length => _rules.length;

  /// The public suffix of [host] (lowercase, no trailing dot): how many of
  /// its last labels it is, and whether the rule that decided it is a
  /// platform's (the private section's). An exception rule that matches
  /// prevails, else the matching rule with the most labels; with none, the
  /// last label is the suffix (the list's implied `*` rule).
  ({int labels, bool private}) suffixOf(String host) {
    final starts = <int>[0];
    for (var i = 0; i < host.length; i++) {
      if (host.codeUnitAt(i) == 0x2E) starts.add(i + 1);
    }
    final count = starts.length;
    ({int labels, bool private})? exception;
    ({int labels, bool private})? longest;
    for (var k = 0; k < count; k++) {
      // The last count - k labels.
      final name = host.substring(starts[k]);
      final labels = count - k;
      if (exception == null) {
        if (_rules['!$name'] case final private?) {
          exception = (labels: labels - 1, private: private);
        }
      }
      if (longest == null) {
        final private =
            _rules[name] ??
            (k + 1 < count
                ? _rules['*.${host.substring(starts[k + 1])}']
                : null);
        if (private != null) longest = (labels: labels, private: private);
      }
    }
    return exception ?? longest ?? (labels: 1, private: false);
  }

  /// Replaces the bundled list, for tests that read it without an asset
  /// bundle.
  @visibleForTesting
  static void debugSetForTesting(PublicSuffixList? list) {
    _instance = list;
    _loading = null;
  }

  static bool _space(int unit) =>
      unit == 0x20 || (unit >= 0x09 && unit <= 0x0D);
}
