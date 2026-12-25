/// A semantic version (Semantic Versioning 2.0.0, semver.org):
/// `MAJOR.MINOR.PATCH`, an optional pre-release after `-` and optional build
/// metadata after `+`.
///
/// Check for updates compares the running version (`appVersionName`) with the
/// latest release by these rules, not as text: as text, `1.10.0` sorts before
/// `1.9.0` and `1.0.0-beta` after `1.0.0`.
library;

import 'package:flutter/foundation.dart' show immutable;

@immutable
class SemVer implements Comparable<SemVer> {
  const SemVer(
    this.major,
    this.minor,
    this.patch, [
    this.preRelease = const [],
  ]);

  final int major;
  final int minor;
  final int patch;

  /// The dot-separated pre-release identifiers (`beta.2` → `beta`, `2`);
  /// empty for a release.
  final List<String> preRelease;

  /// Parses [raw], or returns null when it is not a semantic version: a
  /// leading `v` (a tag's), a missing part, a leading zero or a number too
  /// large to hold is refused, as the specification refuses them. Build
  /// metadata is accepted and dropped, as it takes no part in ordering.
  static SemVer? tryParse(String raw) {
    final match = _shape.firstMatch(raw.trim());
    if (match == null) return null;
    final major = int.tryParse(match.group(1)!);
    final minor = int.tryParse(match.group(2)!);
    final patch = int.tryParse(match.group(3)!);
    if (major == null || minor == null || patch == null) return null;
    final pre = match.group(4);
    return SemVer(
      major,
      minor,
      patch,
      pre == null ? const [] : List.unmodifiable(pre.split('.')),
    );
  }

  /// semver.org's own expression for a version.
  static final RegExp _shape = RegExp(
    r'^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)'
    r'(?:-((?:0|[1-9]\d*|\d*[a-zA-Z-][0-9a-zA-Z-]*)'
    r'(?:\.(?:0|[1-9]\d*|\d*[a-zA-Z-][0-9a-zA-Z-]*))*))?'
    r'(?:\+([0-9a-zA-Z-]+(?:\.[0-9a-zA-Z-]+)*))?$',
  );

  /// Precedence (semver.org §11): major, minor and patch numerically; then a
  /// pre-release comes before its release; then pre-release identifiers one
  /// by one, numbers numerically and below words, words in ASCII order, and
  /// a longer list after a shorter one it starts with.
  @override
  int compareTo(SemVer other) {
    for (final (a, b) in [
      (major, other.major),
      (minor, other.minor),
      (patch, other.patch),
    ]) {
      if (a != b) return a.compareTo(b);
    }
    if (preRelease.isEmpty || other.preRelease.isEmpty) {
      // A release (no identifiers) after any pre-release of it.
      return other.preRelease.length.sign - preRelease.length.sign;
    }
    for (var i = 0; i < preRelease.length && i < other.preRelease.length; i++) {
      final order = _compareIdentifier(preRelease[i], other.preRelease[i]);
      if (order != 0) return order;
    }
    return preRelease.length.compareTo(other.preRelease.length);
  }

  static final RegExp _digits = RegExp(r'^\d+$');

  static int _compareIdentifier(String a, String b) {
    final aNumber = _digits.hasMatch(a);
    final bNumber = _digits.hasMatch(b);
    if (aNumber && bNumber) {
      // No leading zeros, so the longer number is the larger, and numbers
      // of one length compare as text: no number is too large to compare.
      if (a.length != b.length) return a.length.compareTo(b.length);
      return a.compareTo(b);
    }
    if (aNumber) return -1;
    if (bNumber) return 1;
    return a.compareTo(b);
  }

  bool operator >(SemVer other) => compareTo(other) > 0;

  @override
  bool operator ==(Object other) => other is SemVer && compareTo(other) == 0;

  @override
  int get hashCode =>
      Object.hash(major, minor, patch, Object.hashAll(preRelease));

  /// `1.2.0`, or `1.2.0-beta.2`: the version as the user reads it, without
  /// build metadata.
  @override
  String toString() =>
      '$major.$minor.$patch${preRelease.isEmpty ? '' : '-${preRelease.join('.')}'}';
}
